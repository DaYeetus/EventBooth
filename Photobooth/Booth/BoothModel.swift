import SwiftUI
import UIKit

/// Het verloop van één photobooth-sessie:
/// startscherm → aftellen → flits + foto (× aantal) → strip maken → resultaat met knoppen Print en QR
/// Het resultaat blijft staan zolang er iemand het scherm aanraakt. Na een tijd zonder aanraking
/// verschijnt "Ben je er nog?"; zonder antwoord gaat de booth terug naar het startscherm.
@MainActor
final class BoothModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case countdown(shot: Int, total: Int, value: Int)
        case flash(shot: Int, total: Int)
        case shotPreview(shot: Int, total: Int)
        case chooseMode                       // gast kiest Foto / GIF / Boomerang / Video
        case chooseBackground                 // greenscreen: gast kiest een achtergrond
        case chooseFilter                     // gezichtsfilter kiezen
        case recording(label: String, detail: String?, seconds: Int?)
        case processing
        case result
        case message(String)
    }

    enum PrintState: Equatable {
        case ready
        case printing
        case done(Int)
        case failed
    }

    struct SessionResult {
        let kind: CaptureMode
        let token: String
        let design: UIImage          // print (foto) of stilstaand voorbeeld (GIF/boomerang/video)
        let sheet: UIImage?          // alleen bij foto's: wat er naar de printer gaat
        let mediaURL: URL?           // boomerang/video: mp4 om af te spelen
        let gifFrames: [UIImage]     // GIF: beelden om af te spelen
        let gifFrameDelay: Double
        let shareURL: URL?
        let qr: UIImage?
        let eventId: Int
        let eventName: String
        let takenAt: Date
        let printProfile: PrinterProfile
        let printAllowed: Bool
        let maxCopies: Int      // per sessie (en binnen het maximum van het event)
        let allowRetake: Bool
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var lastShot: UIImage?
    @Published private(set) var result: SessionResult?
    @Published var copies = 1
    @Published private(set) var printState: PrintState = .ready
    @Published private(set) var printedThisSession = 0
    @Published var showQR = false
    @Published private(set) var askPresence = false
    @Published private(set) var presenceCountdown = 0
    /// Greenscreen: voorbeeldjes om uit te kiezen, en het live-beeld met de gekozen achtergrond
    @Published private(set) var backgroundChoices: [UIImage] = []
    @Published private(set) var liveKeyed: CGImage?
    private var chosenBackground: UIImage?
    /// Gezichtsfilter: keuzes (id "" = geen filter) en de gekozen
    struct FilterChoice: Identifiable { let id: String; let name: String; let thumb: UIImage? }
    @Published private(set) var filterChoices: [FilterChoice] = []
    private var chosenFilter: String?          // nil = nog niet gekozen, "" = geen filter
    private var pendingMode: CaptureMode?
    private var liveKeyRun = 0

    let settings: AppSettings
    let store: EventStore
    let camera: CameraController
    let led: LEDController
    let printer: PrintService
    let uploads: UploadQueue

    private var task: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    private var runId = UUID()
    private var lastTouch = Date()
    private var stopRequested = false
    private var presenceDeadline = Date()

    init(settings: AppSettings, store: EventStore, camera: CameraController, led: LEDController, printer: PrintService, uploads: UploadQueue) {
        self.settings = settings
        self.store = store
        self.camera = camera
        self.led = led
        self.printer = printer
        self.uploads = uploads
    }

    var isBusy: Bool { phase != .idle }

    /// Hoeveel prints er in deze sessie nog mogen
    var printsLeft: Int { max(0, (result?.maxCopies ?? 0) - printedThisSession) }

    // MARK: Besturing

    func enterIdle() {
        watchTask?.cancel()
        watchTask = nil
        chosenBackground = nil
        chosenFilter = nil
        filterChoices = []
        pendingMode = nil
        backgroundChoices = []
        liveKeyed = nil
        liveKeyRun += 1
        phase = .idle
        result = nil
        lastShot = nil
        showQR = false
        askPresence = false
        printState = .ready
        printedThisSession = 0
        if let ev = store.current {
            camera.setMirroring(preview: ev.settings.camera.mirrorPreview, photo: ev.settings.camera.mirrorPhoto)
            led.startIdle(ev.settings.led)
        }
    }

    func start() {
        guard phase == .idle, task == nil, let ev = store.current else { return }
        let modes = ev.settings.enabledModes
        if modes.count == 1 {
            begin(modes[0], ev)
            return
        }
        // Meerdere soorten: eerst laten kiezen (na 20 s zonder keuze terug naar het startscherm)
        phase = .chooseMode
        let id = UUID()
        runId = id
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, self.runId == id, self.phase == .chooseMode else { return }
            self.enterIdle()
        }
    }

    func choose(_ mode: CaptureMode) {
        guard phase == .chooseMode, let ev = store.current else { return }
        begin(mode, ev)
    }

    private func begin(_ mode: CaptureMode, _ ev: EventConfig) {
        guard task == nil else { return }
        // Greenscreen: eerst een achtergrond laten kiezen (niet bij video)
        let bgs = ev.greenScreenBackgrounds
        if chosenBackground == nil, mode != .video, !bgs.isEmpty {
            let thumbs = bgs.compactMap { store.image(asset: $0.id)?.preparingThumbnail(of: CGSize(width: 720, height: 480)) }
            if !thumbs.isEmpty {
                pendingMode = mode
                backgroundChoices = thumbs
                phase = .chooseBackground
                let id = UUID()
                runId = id
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 45_000_000_000)
                    guard let self, self.runId == id, self.phase == .chooseBackground else { return }
                    self.enterIdle()
                }
                return
            }
        }
        // Gezichtsfilter laten kiezen (niet bij video)
        let filters = FaceFilters.choices(ev.settings.facefilters)
        if chosenFilter == nil, mode != .video, !filters.isEmpty {
            var list: [FilterChoice] = []
            if ev.settings.facefilters?.allowNone ?? true { list.append(FilterChoice(id: "", name: "Geen filter", thumb: FaceFilters.thumbnail(""))) }
            list += filters.map { FilterChoice(id: $0.id, name: $0.name, thumb: FaceFilters.thumbnail($0.id)) }
            pendingMode = mode
            filterChoices = list
            phase = .chooseFilter
            let id = UUID()
            runId = id
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                guard let self, self.runId == id, self.phase == .chooseFilter else { return }
                self.enterIdle()
            }
            return
        }
        printer.prepare()      // printer alvast wakker maken terwijl de foto's gemaakt worden
        let id = UUID()
        runId = id
        task = Task { [weak self] in
            if mode == .photo {
                await self?.run(ev)
            } else {
                await self?.runMotion(ev, mode)
            }
            if self?.runId == id { self?.task = nil }
        }
    }

    /// Aftellen in hele seconden; de flits gaat `leadSeconds` vóór het einde aan (tenzij hij al aan staat).
    /// Geeft false als de sessie werd afgebroken.
    private func countdownWithFlash(_ secs: Int, shot: Int, total: Int, led s: LEDSettings, alwaysOn: Bool) async -> Bool {
        let lead = alwaysOn ? 0 : min(s.leadSeconds, Double(secs))
        let flashAt = Double(secs) - lead          // seconden na de start van het aftellen
        var t = 0.0
        var flashed = alwaysOn
        if !alwaysOn && lead > 0 && flashAt <= 0 { led.flashOn(s); flashed = true }
        for value in stride(from: secs, through: 1, by: -1) {
            phase = .countdown(shot: shot, total: total, value: value)
            if !flashed && flashAt < t + 1 {
                // De flits valt in deze seconde: eerst tot het flitsmoment wachten
                guard await pause(max(0, flashAt - t)) else { return false }
                led.flashOn(s)
                flashed = true
                guard await pause(t + 1 - max(flashAt, t)) else { return false }
            } else {
                guard await pause(1) else { return false }
            }
            t += 1
        }
        if !flashed { led.flashOn(s) }             // 'flits vooraf' = 0: op het moment zelf
        return true
    }

    /// Greenscreen: gast tikt een achtergrond aan
    func chooseBackground(_ index: Int) {
        guard phase == .chooseBackground, let ev = store.current, let mode = pendingMode else { return }
        let bgs = ev.greenScreenBackgrounds
        guard bgs.indices.contains(index), let img = store.image(asset: bgs[index].id) else { return }
        chosenBackground = img
        backgroundChoices = []
        PrintLog.shared.add("booth", "greenscreen-achtergrond \(index + 1) gekozen")
        begin(mode, ev)
    }

    /// Gezichtsfilter: gast tikt een filter aan ("" = geen filter)
    func chooseFilter(_ id: String) {
        guard phase == .chooseFilter, let ev = store.current, let mode = pendingMode else { return }
        chosenFilter = id
        filterChoices = []
        PrintLog.shared.add("booth", "gezichtsfilter: \(id.isEmpty ? "geen" : id)")
        begin(mode, ev)
    }

    private var activeFilter: String? { (chosenFilter?.isEmpty ?? true) ? nil : chosenFilter }

    /// Live-beeld met de gekozen achtergrond en/of het filter tonen (tijdens het aftellen)
    private func startLiveKey(_ ev: EventConfig) {
        guard chosenBackground != nil || activeFilter != nil else { return }
        liveKeyRun += 1
        let run = liveKeyRun
        let keyer = LiveKeyer(background: chosenBackground, settings: ev.settings.greenscreen, filter: activeFilter) { [weak self] cg in
            Task { @MainActor in
                guard let self, self.liveKeyRun == run else { return }
                self.liveKeyed = cg
            }
        }
        camera.startStream(to: keyer)
    }

    private func stopLiveKey() {
        liveKeyRun += 1
        camera.stopStream()
        liveKeyed = nil
    }

    /// Stopknop tijdens een video-opname
    func stopRecording() {
        stopRequested = true
    }

    /// Afbreken (bijv. als het beheer wordt geopend)
    func cancelSession() {
        task?.cancel()
        task = nil
        camera.stopStream()
        Task { _ = await camera.setAudio(false) }
        runId = UUID()
        enterIdle()
    }

    // MARK: Resultaatscherm

    /// Elke aanraking op het resultaatscherm stelt "Ben je er nog?" uit
    func touch() {
        guard phase == .result, !askPresence else { return }
        lastTouch = Date()
    }

    /// "Ja" op "Ben je er nog?"
    func stillHere() {
        askPresence = false
        lastTouch = Date()
    }

    /// "Nee" op "Ben je er nog?", of de tijd is om
    func finishSession() {
        enterIdle()
    }

    /// Gast wil de foto niet digitaal bewaren: overal verwijderen en terug naar het startscherm
    func deleteSession() {
        guard let r = result else { return }
        uploads.delete(eventId: r.eventId, eventName: r.eventName, token: r.token, takenAt: r.takenAt)
        finishSession()
    }

    func toggleQR() {
        touch()
        showQR.toggle()
    }

    func retake() {
        guard let r = result, r.allowRetake, printState != .printing, let ev = store.current else { return }
        enterIdle()
        begin(r.kind, ev)    // zelfde soort opnieuw, zonder keuzescherm
    }

    /// Tegen per ongeluk dubbel tikken: snel printen is in een paar tiende seconde klaar,
    /// waardoor een tweede tik meteen een tweede print gaf.
    private var lastPrintTap = Date.distantPast

    func printTapped() {
        touch()
        guard Date().timeIntervalSince(lastPrintTap) > 3 else { return }
        guard let r = result, r.printAllowed, let sheet = r.sheet, printState != .printing else { return }
        lastPrintTap = Date()
        let n = min(max(1, copies), printsLeft)
        guard n > 0 else { return }
        printState = .printing
        printAttempt += 1
        let attempt = printAttempt
        PrintLog.shared.add("booth", "printknop ingedrukt (\(n)×)")
        // Lukt het na een paar tellen nog niet: printknop weer vrijgeven (opnieuw proberen kan dan)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(Self.printReleaseAfter * 1_000_000_000))
            guard result?.token == r.token, printAttempt == attempt, printState == .printing else { return }
            PrintLog.shared.add("booth", "printen duurt langer dan \(Int(Self.printReleaseAfter)) s: printknop weer vrijgegeven")
            printState = .failed
        }
        Task { @MainActor in
            let ok = await printer.print(sheet: sheet, copies: n, profile: r.printProfile,
                                         jobName: "\(r.eventName) \(r.token.prefix(6))")
            guard result?.token == r.token else { return }   // sessie is intussen afgesloten
            lastTouch = Date()
            if ok {
                printedThisSession += n
                settings.addPrints(n, event: r.eventId)
                uploads.updatePrintCount(eventId: r.eventId, token: r.token, takenAt: r.takenAt, printCount: printedThisSession)
                copies = min(copies, max(1, printsLeft))
                printState = .done(n)
            } else if printAttempt == attempt {
                printState = .failed
            }
        }
    }

    /// Na zoveel seconden zonder resultaat wordt de printknop weer vrijgegeven
    static let printReleaseAfter: Double = 10
    private var printAttempt = 0

    private func startWatch(idle: Double, confirm: Int, ask: Bool = true) {
        watchTask?.cancel()
        lastTouch = Date()
        askPresence = false
        watchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, !Task.isCancelled, self.phase == .result else { return }
                if self.printState == .printing {        // tijdens printen nooit wegsturen
                    self.lastTouch = Date()
                    continue
                }
                if !self.askPresence {
                    if Date().timeIntervalSince(self.lastTouch) >= idle {
                        if !ask {                          // zonder vraag terug naar het startscherm
                            self.finishSession()
                            return
                        }
                        self.presenceDeadline = Date().addingTimeInterval(Double(confirm))
                        self.presenceCountdown = confirm
                        self.askPresence = true
                    }
                } else {
                    let left = Int(ceil(self.presenceDeadline.timeIntervalSinceNow))
                    self.presenceCountdown = max(0, left)
                    if left <= 0 {
                        self.finishSession()
                        return
                    }
                }
            }
        }
    }

    // MARK: Sessie

    private func run(_ ev: EventConfig) async {
        let s = ev.settings
        let total = max(1, ev.shots)
        var photos: [UIImage] = []
        let takenAt = Date()

        let alwaysOn = s.led.flashAlwaysOn
        if alwaysOn { led.flashOn(s.led) } else { led.countdown(s.led) }
        startLiveKey(ev)
        var gsKey: SIMD3<Float>?
        for shot in 1...total {
            let next = s.capture.countdownNext ?? 0
            let secs = shot > 1 && next > 0 ? next : s.capture.countdown
            // Aftellen; de flits gaat 'flits vooraf' ms vóór het einde al aan (Bluetooth + opwarmen van de ring)
            guard await countdownWithFlash(secs, shot: shot, total: total, led: s.led, alwaysOn: alwaysOn) else { return }

            phase = .flash(shot: shot, total: total)
            var image = await camera.capture()
            if image == nil {
                _ = await pause(0.3)
                image = await camera.capture()
            }
            _ = await pause(max(0.05, Double(s.led.flashHoldMs) / 1000))
            if !alwaysOn { led.countdown(s.led) }

            guard var image else {
                stopLiveKey()
                await show(message: "De foto mislukte. Probeer het nog een keer!")
                return
            }
            if let bg = chosenBackground, let gs = s.greenscreen {
                // Greenscreen: groen vervangen (sleutelkleur één keer per sessie meten)
                let (keyed, k) = await Task.detached(priority: .userInitiated) { [image, gsKey] in
                    GreenScreen.apply(image, background: bg, settings: gs, key: gsKey)
                }.value
                image = keyed
                gsKey = k
            }
            if let filter = activeFilter {
                image = await Task.detached(priority: .userInitiated) { [image] in FaceFilters.apply(filter, to: image) }.value
            }
            photos.append(image)
            lastShot = image
            // Geen tussenresultaat: meteen door naar het aftellen van de volgende foto
        }

        stopLiveKey()
        phase = .processing
        led.startIdle(s.led)

        // Strip opbouwen buiten de main thread
        let fontNames = ev.layout.texts.reduce(into: [Int: String]()) { map, t in
            if let id = t.fontAsset, let name = store.fontName(asset: id) { map[id] = name }
        }
        let renderer = StripRenderer(layout: ev.layout,
                                     background: store.image(asset: ev.layout.backgroundAsset),
                                     overlay: store.image(asset: ev.layout.overlayAsset),
                                     fontNames: fontNames, eventName: ev.name, eventDate: ev.eventDate)
        let shots = photos
        let rendered = await Task.detached(priority: .userInitiated) { () -> (UIImage, UIImage, Data?, [Data]) in
            let design = renderer.renderDesign(photos: shots)
            let sheet = renderer.printSheet(design: design)
            return (design, sheet, design.jpegData(compressionQuality: 0.92), shots.compactMap { $0.jpeg(maxSide: 2400) })
        }.value
        guard !Task.isCancelled else { return }
        let (design, sheet, stripData, photoData) = rendered

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let shareURL = s.share.qrEnabled ? ev.shareURL(token: token) : nil
        let remaining = s.print.maxPrintsEvent > 0 ? max(0, s.print.maxPrintsEvent - settings.printCount(event: ev.id)) : 99
        let maxCopies = min(s.print.maxCopies, remaining)
        copies = max(1, min(s.print.copies, maxCopies))

        // Meteen veiligstellen en uploaden, zodat de QR-link direct werkt (printteller volgt later)
        if let stripData, !settings.isDemo, ev.id != 0 {   // demo: niets online zetten
            uploads.add(eventId: ev.id, eventName: ev.name, eventDate: ev.eventEndDate ?? ev.eventDate, token: token, takenAt: takenAt,
                        printCount: 0, strip: stripData, photos: photoData)
        }

        printer.preparePrint(sheet)    // alvast als JPEG klaarzetten voor de printknop
        result = SessionResult(kind: .photo, token: token, design: design, sheet: sheet, mediaURL: nil,
                               gifFrames: [], gifFrameDelay: 0, shareURL: shareURL,
                               qr: shareURL.flatMap { QRCode.image(for: $0.absoluteString, logo: store.image(asset: ev.qrLogoAsset), logoFraction: ev.qrLogoFraction) },
                               eventId: ev.id, eventName: ev.name, takenAt: takenAt,
                               printProfile: ev.layout.printerProfile,
                               printAllowed: s.print.enabled && maxCopies > 0,
                               maxCopies: maxCopies, allowRetake: s.capture.retake)
        printState = .ready
        printedThisSession = 0
        showQR = false
        phase = .result
        let rs = s.result ?? ResultSettings()
        startWatch(idle: Double(rs.idleSeconds), confirm: rs.confirmSeconds, ask: rs.ask ?? true)
    }

    // MARK: GIF, boomerang en video

    private func runMotion(_ ev: EventConfig, _ mode: CaptureMode) async {
        let s = ev.settings
        let takenAt = Date()
        stopRequested = false

        // Bij video met geluid de microfoon alvast aanzetten (kort haperen van het beeld valt zo in het aftellen)
        let wantsAudio = mode == .video && (s.video ?? VideoSettings()).audio
        let audioTask = wantsAudio ? Task { await camera.setAudio(true) } : nil

        if s.led.flashAlwaysOn { led.flashOn(s.led) } else { led.countdown(s.led) }
        startLiveKey(ev)
        guard await countdownWithFlash(s.capture.countdown, shot: 1, total: 1, led: s.led, alwaysOn: s.led.flashAlwaysOn) else {
            stopLiveKey(); await cleanUpAudio(wantsAudio); return
        }
        if chosenBackground != nil || activeFilter != nil { stopLiveKey() }   // de opname neemt de camerastroom over
        led.flashOn(s.led)   // de ring als lamp aan tijdens de opname (staat er meestal al)
        let gsBackground = chosenBackground
        let gsSettings = s.greenscreen
        let faceFilter = activeFilter

        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let overlay = store.image(asset: s.modes?.overlayAsset)
        var mediaURL: URL?
        var mediaData: Data?
        var posterImage: CGImage?
        var gifFrames: [UIImage] = []
        var gifDelay = 0.5
        let tmp = FileManager.default.temporaryDirectory

        switch mode {
        case .gif:
            let g = s.gif ?? GifSettings()
            gifDelay = Double(g.frameMs) / 1000
            phase = .recording(label: "Poseer!", detail: "1 / \(g.frames)", seconds: nil)
            let raw = await camera.grabFrames(.interval(count: g.frames, every: gifDelay), maxSide: 960) { [weak self] n in
                guard let self else { return }
                guard case .recording = self.phase else { return }
                self.phase = .recording(label: "Poseer!", detail: "\(min(n + 1, g.frames)) / \(g.frames)", seconds: nil)
            }
            led.startIdle(s.led)
            guard !Task.isCancelled else { return }
            guard !raw.isEmpty else { await show(message: "De opname mislukte. Probeer het nog een keer!"); return }
            phase = .processing
            let composed = await Task.detached(priority: .userInitiated) { () -> [CGImage] in
                var frames = (gsBackground != nil && gsSettings != nil) ? GreenScreen.apply(frames: raw, background: gsBackground!, settings: gsSettings!) : raw
                if let faceFilter { frames = FaceFilters.apply(faceFilter, frames: frames) }
                return MotionRenderer.compose(frames, overlay: overlay)
            }.value
            mediaData = await Task.detached(priority: .userInitiated) { MotionRenderer.gif(composed, frameDelay: gifDelay) }.value
            gifFrames = composed.map { UIImage(cgImage: $0) }
            posterImage = composed.first

        case .boomerang:
            let secs = Double((s.boomerang ?? BoomerangSettings()).seconds)
            phase = .recording(label: "Beweeg!", detail: nil, seconds: nil)
            let raw = await camera.grabFrames(.continuous(duration: secs, fps: 20), maxSide: 960) { _ in }
            led.startIdle(s.led)
            guard !Task.isCancelled else { return }
            guard raw.count > 2 else { await show(message: "De opname mislukte. Probeer het nog een keer!"); return }
            phase = .processing
            let composed = await Task.detached(priority: .userInitiated) { () -> [CGImage] in
                var frames = (gsBackground != nil && gsSettings != nil) ? GreenScreen.apply(frames: raw, background: gsBackground!, settings: gsSettings!) : raw
                if let faceFilter { frames = FaceFilters.apply(faceFilter, frames: frames) }
                return MotionRenderer.compose(frames, overlay: overlay)
            }.value
            let url = tmp.appendingPathComponent("boomerang-\(token).mp4")
            do {
                try await MotionRenderer.boomerang(composed, to: url)
                mediaURL = url
            } catch {
                await show(message: "De boomerang kon niet gemaakt worden. Probeer het nog een keer!")
                return
            }
            posterImage = composed.first

        case .video:
            let v = s.video ?? VideoSettings()
            let hasAudio = await audioTask?.value ?? false
            let url = tmp.appendingPathComponent("video-\(token).mp4")
            let recorder = VideoFileRecorder(url: url, withAudio: hasAudio)
            camera.startStream(to: recorder)
            let started = Date()
            while !stopRequested && !Task.isCancelled {
                let left = v.seconds - Int(Date().timeIntervalSince(started))
                if left <= 0 { break }
                phase = .recording(label: "Opnemen", detail: nil, seconds: left)
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            let saved = await camera.finishRecording(recorder)
            await cleanUpAudio(wantsAudio)
            led.startIdle(s.led)
            guard !Task.isCancelled else { return }
            guard let saved else { await show(message: "De opname mislukte. Probeer het nog een keer!"); return }
            phase = .processing
            mediaURL = saved
            posterImage = recorder.poster

        case .photo:
            return
        }

        guard let posterImage else { await show(message: "De opname mislukte. Probeer het nog een keer!"); return }
        let poster = UIImage(cgImage: posterImage)
        let posterData = poster.jpeg(maxSide: 1280, quality: 0.85) ?? Data()

        // Veiligstellen en uploaden (alleen via QR/galerij, niet printbaar)
        if settings.isDemo || ev.id == 0 {
            // demo: niets online zetten
        } else if let mediaData {
            uploads.addMotion(eventId: ev.id, eventName: ev.name, eventDate: ev.eventEndDate ?? ev.eventDate, token: token, takenAt: takenAt,
                              kind: mode.rawValue, media: mediaData, ext: "gif", poster: posterData)
        } else if let mediaURL, let data = try? Data(contentsOf: mediaURL, options: .mappedIfSafe) {
            uploads.addMotion(eventId: ev.id, eventName: ev.name, eventDate: ev.eventEndDate ?? ev.eventDate, token: token, takenAt: takenAt,
                              kind: mode.rawValue, media: data, ext: "mp4", poster: posterData)
        }

        let shareURL = ev.shareURL(token: token)
        result = SessionResult(kind: mode, token: token, design: poster, sheet: nil, mediaURL: mediaURL,
                               gifFrames: gifFrames, gifFrameDelay: gifDelay, shareURL: shareURL,
                               qr: shareURL.flatMap { QRCode.image(for: $0.absoluteString, logo: store.image(asset: ev.qrLogoAsset), logoFraction: ev.qrLogoFraction) },
                               eventId: ev.id, eventName: ev.name, takenAt: takenAt,
                               printProfile: ev.layout.printerProfile, printAllowed: false,
                               maxCopies: 0, allowRetake: s.capture.retake)
        printState = .ready
        printedThisSession = 0
        showQR = true      // niet printbaar: de QR-code meteen tonen
        phase = .result
        let rs = s.result ?? ResultSettings()
        startWatch(idle: Double(rs.idleSeconds), confirm: rs.confirmSeconds, ask: rs.ask ?? true)
    }

    private func cleanUpAudio(_ used: Bool) async {
        if used { _ = await camera.setAudio(false) }
    }

    private func show(message: String) async {
        phase = .message(message)
        _ = await pause(3)
        enterIdle()
    }

    /// Wacht `seconds`; geeft false terug als de sessie is afgebroken.
    private func pause(_ seconds: Double) async -> Bool {
        do {
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            return true
        } catch {
            return false
        }
    }
}
