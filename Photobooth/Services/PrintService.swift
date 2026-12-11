import Combine
import Network
import UIKit

/// Printen via AirPrint (WCM Plus AirPrint-server → DNP DS620) zonder printdialoog.
@MainActor
final class PrintService: NSObject, ObservableObject {
    @Published var lastError: String?
    @Published var lastMethod: String?
    /// Laatste printopdracht: gelukt of niet (voor de diagnose op afstand)
    @Published private(set) var lastPrint: (ok: Bool, at: Date, text: String)?
    /// Status van de printer per profiel (storingen, resterende prints), elke minuut opgehaald bij de printserver
    @Published private(set) var health: [PrinterProfile: PrinterHealth] = [:]
    private var lastStatusDump: [String: String] = [:]

    /// Hoe lang geleden de printer voor dit profiel nog antwoordde (nil = nog nooit)
    func contactAge(_ profile: PrinterProfile) -> TimeInterval? {
        guard let s = printerURL(profile), let d = lastContact[s] else { return nil }
        return Date().timeIntervalSince(d)
    }

    var directPrinting: Bool { directEnabled }
    private var targets: [String: DirectIPP.Target] = [:]
    private var lastCalibrationFail: Date?

    /// Direct naar de printserver printen (snel). Uit = altijd via de printservice van iOS.
    var directEnabled: Bool {
        get { UserDefaults.standard.object(forKey: "directPrint") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "directPrint"); objectWillChange.send() }
    }

    /// Printserver-adres als vast IP (zonder Bonjour-opzoeken bij elke print). Wordt bewaard,
    /// zodat ook na herstarten meteen geprint kan worden. refresh = opnieuw opzoeken via Bonjour.
    private func directTarget(_ p: UIPrinter, refresh: Bool = false) async -> DirectIPP.Target? {
        let key = p.url.absoluteString
        let storeKey = "ippPinned_" + key
        if !refresh {
            if let t = targets[key] { return t }
            if let saved = UserDefaults.standard.string(forKey: storeKey), var t = DirectIPP.decode(saved) {
                // Eenmalig: werkt het ook zonder versleuteling (ipp)? Dat is veel lichter voor de printserver.
                if t.tls, !UserDefaults.standard.bool(forKey: storeKey + "_plainChecked") {
                    UserDefaults.standard.set(true, forKey: storeKey + "_plainChecked")
                    let plain = t.with(tls: false)
                    if await ipp({ await DirectIPP.ping(plain, timeout: 4) }) {
                        PrintLog.shared.add("kalibratie", "zonder versleuteling (ipp) werkt ook: dat gebruiken we voortaan")
                        t = plain
                        if let enc = DirectIPP.encode(t) { UserDefaults.standard.set(enc, forKey: storeKey) }
                    }
                }
                targets[key] = t
                return t
            }
        }
        guard let found = await DirectIPP.target(for: p.url) else { return nil }
        let pinned = await DirectIPP.pin(found) ?? found
        // Uitzoeken welke variant de printserver accepteert (Host-header, ipp/ipps)
        let origHost = (URLComponents(url: p.url, resolvingAgainstBaseURL: false)?.percentEncodedHost ?? p.url.host)?.removingPercentEncoding
        guard let t = await ipp({ await DirectIPP.calibrate(pinned, originalHost: origHost) }) else {
            lastCalibrationFail = Date()
            return pinned        // werkt (nog) niet direct; print() valt dan terug op iOS
        }
        targets[key] = t
        if let enc = DirectIPP.encode(t) { UserDefaults.standard.set(enc, forKey: storeKey) }
        return t
    }

    /// Houdt de verbinding met de printserver warm: elke 20 s een klein berichtje. Daardoor slaapt
    /// de wifi/printserver niet in en is de eerste print net zo snel als de volgende.
    private func keepWarm() async {
        // Staat er iets in de printrij of laten we de printserver even met rust? Dan niet pingen:
        // de wachtrij zelf houdt contact, en extra verzoeken maken een drukke printserver alleen trager.
        guard queue.isEmpty, Date() >= quietUntil else { return }
        for profile in uniqueProfiles {
            guard let p = printer(profile), let t = await directTarget(p) else { continue }
            if await ipp({ await DirectIPP.ping(t) }) {
                lastContact[p.url.absoluteString] = Date()
            } else if await addressMoved(t),
                      lastCalibrationFail.map({ Date().timeIntervalSince($0) > 300 }) ?? true,
                      let fresh = await directTarget(p, refresh: true), await ipp({ await DirectIPP.ping(fresh) }) {
                lastContact[p.url.absoluteString] = Date()     // printserver had een ander IP-adres gekregen
            }
        }
    }

    /// Storingen en voorraad opvragen bij de printserver. Ook als er prints in de rij staan (juist dan wil je
    /// weten dat het papier op is), maar niet als de printserver net druk is.
    func probeStatus() async {
        guard Date() >= quietUntil else { return }
        for profile in uniqueProfiles {
            guard let p = printer(profile), let t = await directTarget(p) else { continue }
            let key = p.url.absoluteString
            guard let a = await ipp({ await PrinterStatusProbe.fetch(t) }) else {
                PrintLog.shared.add("status", "printerstatus opvragen mislukt")
                continue
            }
            lastContact[key] = Date()
            var h = PrinterStatusProbe.health(from: a)
            // De echte printerstatus zit in de WCM+ zelf (UiHub)
            if case let .hostPort(hh, _) = t.endpoint, case let .ipv4(ip) = hh,
               let list = await WCMHub.printers(host: "\(ip)"), let first = list.first {
                h.merge(wcm: first)
            }
            // Eén regel in het logboek, alleen als er iets veranderd is
            var line = h.summary
            if let c = h.wcmCode { line += " (WCM-code \(c)\(h.media.isEmpty ? "" : ", \(h.media.trimmingCharacters(in: .whitespaces))")\(h.lifeCounter.map { ", teller \($0)" } ?? ""))" }
            else { line += " (printserver: state \(h.state), \(h.reasons.joined(separator: ",")))" }
            if lastStatusDump[key] != line {
                lastStatusDump[key] = line
                PrintLog.shared.add("status", line)
            }
            // Alle profielen die deze printer gebruiken krijgen dezelfde status
            for prof in PrinterProfile.allCases where printerURL(prof) == printerURL(profile) { health[prof] = h }
        }
    }

    // MARK: Formaten op de printserver (DNP WCM+)

    /// IP-adres van de printserver voor dit profiel
    func serverHost(_ profile: PrinterProfile) async -> String? {
        guard let p = printer(profile), let t = await directTarget(p),
              case let .hostPort(h, _) = t.endpoint, case let .ipv4(ip) = h else { return nil }
        return "\(ip)"
    }

    /// Welke formaten (printrijen) de printserver nu aanbiedt
    func serverQueues(_ profile: PrinterProfile) async -> [String]? {
        guard let host = await serverHost(profile) else { return nil }
        return await ipp({ await WCMHub.queues(host: host) })
    }

    /// Instellingen van de printer op de WCM+ in het printlog (alleen lezen), om "formaat aanzetten" te kunnen bouwen
    func logServerSettings(_ profile: PrinterProfile) async -> Bool {
        guard let host = await serverHost(profile) else { return false }
        PrintLog.shared.add("wcm", "printrijen: " + ((await WCMHub.queues(host: host))?.joined(separator: ", ") ?? "onbekend"))
        guard let list = await WCMHub.printers(host: host), let serial = list.first?["serialNumber"] as? String else { return false }
        let r1 = await WCMHub.call(host: host, target: "GetPrinterSettings", arguments: [serial], timeout: 10, logRaw: true)
        if r1?.result == nil {
            // Misschien wil de WCM+ het hele printerobject of het id
            if let first = list.first { _ = await WCMHub.call(host: host, target: "GetPrinterSettings", arguments: [first], timeout: 10, logRaw: true) }
        }
        return true
    }

    /// Is het bewaarde adres helemaal niet meer bereikbaar (ander IP)? Zo niet, dan is de printserver
    /// alleen druk en heeft opnieuw zoeken/uitproberen geen zin (dat maakt het juist erger).
    private func addressMoved(_ t: DirectIPP.Target) async -> Bool {
        guard case let .hostPort(h, port) = t.endpoint, case let .ipv4(a) = h else { return true }
        return !(await DirectIPP.tcpReachable("\(a)", port: port, timeout: 3))
    }

    // MARK: Eén verzoek tegelijk naar de printserver

    /// Kleine printservers lopen vast als er veel verbindingen tegelijk openstaan (pings, printopdrachten,
    /// uitproberen). Daarom gaat al het verkeer naar de printserver één voor één.
    private var ippLocked = false
    private var ippWaiters: [CheckedContinuation<Void, Never>] = []
    private func ipp<T>(_ body: () async -> T) async -> T {
        while ippLocked { await withCheckedContinuation { ippWaiters.append($0) } }
        ippLocked = true
        defer {
            ippLocked = false
            if !ippWaiters.isEmpty { ippWaiters.removeFirst().resume() }
        }
        return await body()
    }

    // MARK: Printrij

    /// Printopdrachten gaan via een eigen rij: één tegelijk, en pas de volgende als de printserver de vorige
    /// heeft aangenomen. Antwoordt de printserver even niet (druk), dan wachten we steeds iets langer
    /// (5, 10, 20, 40, 60 s) in plaats van hem te bestoken; de prints blijven in de rij en komen alsnog.
    private struct QueuedJob {
        let jpeg: Data
        let sheet: UIImage
        let printer: UIPrinter
        let jobName: String
        let added = Date()
    }
    private var queue: [QueuedJob] = []
    private var queueTask: Task<Void, Never>?
    private var quietUntil = Date.distantPast
    private var failStreak = 0
    @Published private(set) var queuedJobs = 0
    /// Prints die langer dan dit in de rij staan, vervallen (gast is al weg)
    private let maxQueueAge: TimeInterval = 15 * 60

    /// Prints in de rij weggooien (beheer)
    func clearQueue() {
        let n = queue.count
        queue.removeAll()
        queuedJobs = 0
        if n > 0 { PrintLog.shared.add("print", "printrij leeggemaakt (\(n) weg)") }
    }

    private func enqueue(_ job: QueuedJob) {
        if queue.count >= 20 {            // geheugen sparen: de oudste vervalt
            let old = queue.remove(at: 1 < queue.count ? 1 : 0)
            PrintLog.shared.add("fout", "printrij vol: '\(old.jobName)' vervallen")
        }
        queue.append(job)
        queuedJobs = queue.count
        runQueue()
    }

    private func runQueue() {
        guard queueTask == nil else { return }
        queueTask = Task { @MainActor [weak self] in
            while let self, let job = self.queue.first {
                let wait = self.quietUntil.timeIntervalSinceNow
                if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
                guard self.queue.first?.added == job.added else { continue }      // rij is intussen leeggemaakt
                if Date().timeIntervalSince(job.added) > self.maxQueueAge {
                    self.queue.removeFirst(); self.queuedJobs = self.queue.count
                    PrintLog.shared.add("fout", "print '\(job.jobName)' vervallen: stond langer dan 15 min in de rij")
                    continue
                }
                await self.sendQueued(job)
            }
            self?.queueTask = nil
        }
    }

    private func sendQueued(_ job: QueuedJob) async {
        let log = PrintLog.shared
        guard let t = await directTarget(job.printer), t.acceptsJPEG else {
            backOff("printserver niet gevonden")
            return
        }
        let t0 = PrintLog.now()
        let err: Error? = await ipp({
            do {
                try await DirectIPP.send(job.jpeg, to: t, jobName: job.jobName, timeout: 25, waitForReply: true)
                return nil
            } catch {
                return error
            }
        })
        if err == nil {
            queue.removeFirst(); queuedJobs = queue.count
            failStreak = 0
            lastContact[job.printer.url.absoluteString] = Date()
            let waited = Date().timeIntervalSince(job.added)
            log.add("print", "'\(job.jobName)' aangenomen door de printserver na \(PrintLog.ms(t0))" + (waited > 3 ? " (stond \(Int(waited)) s in de rij)" : "") + (queue.isEmpty ? "" : ", nog \(queue.count) in de rij"))
            if waited > 3 { lastPrint = (true, Date(), "print uit de rij alsnog verstuurd") }
        } else if let f = err as? DirectIPP.Failure, f.rejected {
            // Echt geweigerd: deze ene via iOS proberen, daarna door met de rest
            queue.removeFirst(); queuedJobs = queue.count
            failStreak = 0
            lastError = "Directe print geweigerd (\(f.message)); via iOS geprint."
            log.add("print", "'\(job.jobName)' geweigerd: \(f.message); via iOS")
            _ = await printViaIOS(sheet: job.sheet, copies: 1, printer: job.printer, jobName: job.jobName)
        } else {
            backOff(err?.localizedDescription ?? "onbekend")
            // Na een paar keer: misschien heeft de printserver een ander IP gekregen
            if failStreak >= 3, await addressMoved(t), lastCalibrationFail.map({ Date().timeIntervalSince($0) > 120 }) ?? true {
                _ = await directTarget(job.printer, refresh: true)
            }
        }
    }

    private func backOff(_ why: String) {
        failStreak += 1
        let delay = min(5 * pow(2, Double(failStreak - 1)), 60)
        quietUntil = Date().addingTimeInterval(delay)
        let oldest = queue.first.map { Int(Date().timeIntervalSince($0.added)) } ?? 0
        PrintLog.shared.add("print", "printserver antwoordt niet (\(why)); over \(Int(delay)) s opnieuw, \(queue.count) in de rij")
        if oldest >= 30 {
            lastError = "Printserver antwoordt al \(oldest) s niet; \(queue.count) print(s) wachten in de rij."
            lastPrint = (false, Date(), lastError!)
        }
    }
    private let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    /// Eén printer voor alle formaten: heeft een formaat geen eigen printer, dan die van het andere.
    func printerURL(_ profile: PrinterProfile) -> String? {
        settings.printerURLs[profile.rawValue] ?? PrinterProfile.allCases.lazy.compactMap { self.settings.printerURLs[$0.rawValue] }.first
    }

    func printerName(_ profile: PrinterProfile) -> String? {
        if settings.printerURLs[profile.rawValue] != nil { return settings.printerNames[profile.rawValue] }
        return PrinterProfile.allCases.lazy.compactMap { self.settings.printerURLs[$0.rawValue] != nil ? self.settings.printerNames[$0.rawValue] : nil }.first
    }

    /// Profielen met elk een ándere printer (zelfde printer maar één keer pingen/opwarmen)
    private var uniqueProfiles: [PrinterProfile] {
        var seen = Set<String>()
        return PrinterProfile.allCases.filter { prof in
            guard let u = printerURL(prof) else { return false }
            return seen.insert(u).inserted
        }
    }

    /// Zelfde printer voor alle formaten instellen
    private func setAll(url: String?, name: String?) {
        for prof in PrinterProfile.allCases {
            settings.printerURLs[prof.rawValue] = url
            settings.printerNames[prof.rawValue] = name
        }
    }

    /// Steeds hetzelfde UIPrinter-object per printer gebruiken: iOS onthoudt per object of de printer
    /// al gevonden is. Een vers object zonder contact laat opdrachten in de wachtrij hangen.
    private var cache: [String: UIPrinter] = [:]
    private var lastContact: [String: Date] = [:]
    private var warmTask: Task<Void, Never>?

    func printer(_ profile: PrinterProfile) -> UIPrinter? {
        guard let s = printerURL(profile), let url = URL(string: s) else { return nil }
        if let p = cache[s] { return p }
        targets[s] = nil
        let p = UIPrinter(url: url)
        cache[s] = p
        return p
    }

    /// Zorgt dat iOS de printer(s) gevonden heeft voordat er geprint wordt, en houdt dat zo.
    func startWarmUp() {
        guard warmTask == nil else { return }
        warmTask = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                guard let self else { return }
                if self.directEnabled {
                    await self.keepWarm()
                    if tick % 3 == 0 { await self.probeStatus() }   // elke minuut de printerstatus
                    if tick % 6 == 0 { await self.warmUp() }   // af en toe ook de iOS-route warm houden
                } else {
                    await self.warmUp()
                }
                tick += 1
                try? await Task.sleep(nanoseconds: (self.directEnabled ? 20 : 45) * 1_000_000_000)
            }
        }
    }

    func warmUp() async {
        for profile in uniqueProfiles {
            guard let p = printer(profile) else { continue }
            if directEnabled { _ = await directTarget(p) }
            if await contact(p, timeout: 15) { lastContact[p.url.absoluteString] = Date() }
        }
    }

    /// Recent contact gehad? Dan weet iOS de printer nog en kan er direct geprint worden.
    private func isFresh(_ p: UIPrinter) -> Bool {
        guard let d = lastContact[p.url.absoluteString] else { return false }
        return Date().timeIntervalSince(d) < 150
    }

    /// Alvast contact maken als er een sessie begint, zodat de printknop straks meteen werkt.
    func prepare() {
        Task { @MainActor in
            for profile in uniqueProfiles {
                guard let p = printer(profile) else { continue }
                if directEnabled, let t = await directTarget(p) {
                    // printserver wakker maken terwijl de foto's gemaakt worden (niet als hij al druk is)
                    if queue.isEmpty, Date() >= quietUntil { _ = await ipp({ await DirectIPP.ping(t) }) }
                    continue
                }
                guard !isFresh(p) else { continue }
                if await contact(p, timeout: 15) { lastContact[p.url.absoluteString] = Date() }
            }
        }
    }

    /// Alleen contact zoeken als dat een tijd geleden is; anders direct door.
    private func ensureContact(_ p: UIPrinter) async -> Bool {
        if isFresh(p) { return true }
        if await contact(p, timeout: 4) {
            lastContact[p.url.absoluteString] = Date()
            return true
        }
        return false
    }

    /// Laat de beheerder een printer kiezen (systeemvenster met AirPrint-printers op het netwerk).
    func pickPrinter(_ profile: PrinterProfile, from view: UIView, rect: CGRect) {
        let picker = UIPrinterPickerController(initiallySelectedPrinter: printer(profile))
        // iOS 27 roept deze terug-functie niet altijd op de hoofdthread aan: via een helper buiten de
        // MainActor (anders crasht de app bij het kiezen van een printer), en dan pas naar de hoofdthread.
        picker.present(from: rect, in: view, animated: true, completionHandler: PrintCallbacks.pickerHandler { box in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let p = box?.printer else { return }
                    self.setAll(url: p.url.absoluteString, name: p.displayName)
                    self.cache[p.url.absoluteString] = p      // het gekozen (al gevonden) object hergebruiken
                    self.targets[p.url.absoluteString] = nil
                    UserDefaults.standard.removeObject(forKey: "ippPinned_" + p.url.absoluteString)
                    Task { await self.warmUp() }
                }
            }
        })
    }

    /// Gedeelde printer van de DSLR-app kiezen (zonder het AirPrint-venster van iOS)
    func useShared(_ profile: PrinterProfile, url: String, name: String) {
        setAll(url: url, name: name)
        cache[url] = nil
        targets[url] = nil
        UserDefaults.standard.removeObject(forKey: "ippPinned_" + url)
        Task { await self.warmUp() }
    }

    /// Printer op een vast IP-adres gebruiken (bijv. een Airkon via de router). De wachtrij
    /// (/printers/...) en ipp/ipps blijven gelijk aan de gekozen printer.
    func useIP(_ profile: PrinterProfile, ip: String) -> String? {
        let ip = ip.trimmingCharacters(in: .whitespaces)
        guard ip.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil else { return "Vul een IP-adres in, bijv. 192.168.1.50" }
        var comps = URLComponents()
        if let s = printerURL(profile), let old = URLComponents(string: s) {
            comps.scheme = old.scheme ?? "ipps"
            comps.port = old.port ?? 631
            comps.percentEncodedPath = old.percentEncodedPath.isEmpty ? "/ipp/print" : old.percentEncodedPath
        } else {
            comps.scheme = "ipps"; comps.port = 631; comps.percentEncodedPath = "/ipp/print"
        }
        comps.host = ip
        guard let url = comps.url?.absoluteString else { return "Ongeldig adres" }
        let name = (printerName(profile) ?? "Printer").components(separatedBy: " (").first ?? "Printer"
        useShared(profile, url: url, name: "\(name) (\(ip))")
        return nil
    }

    func forgetPrinter(_ profile: PrinterProfile) {
        setAll(url: nil, name: nil)
    }

    /// Stuur het printvel `copies` keer naar de printer. Geeft true terug als de opdracht is aangenomen.
    func print(sheet: UIImage, copies: Int, profile: PrinterProfile, jobName: String) async -> Bool {
        guard copies > 0 else { return true }
        lastError = nil
        let ok = await printJob(sheet: sheet, copies: copies, profile: profile, jobName: jobName)
        lastPrint = (ok, Date(), ok ? "\(copies)× \(profile.title) via \(lastMethod ?? "?")" : (lastError ?? "Printen mislukt"))
        if !ok { PrintLog.shared.add("fout", "print mislukt: \(lastError ?? "onbekend")") }
        return ok
    }

    private func printJob(sheet: UIImage, copies: Int, profile: PrinterProfile, jobName: String) async -> Bool {
        guard let printer = printer(profile) else {
            lastError = "Geen printer ingesteld voor \(profile.title)."
            return false
        }

        let log = PrintLog.shared
        let t0 = PrintLog.now()
        log.add("print", "start: \(copies)× '\(jobName)', profiel \(profile.rawValue), snel printen \(directEnabled ? "aan" : "uit")")
        defer { log.add("print", "klaar na \(PrintLog.ms(t0)) via \(lastMethod ?? "?")") }

        // Snelle route: rechtstreeks naar de printserver
        let tj = PrintLog.now()
        let cachedJPEG = Self.jpegCache.map { $0.0 == ObjectIdentifier(sheet) } ?? false
        let jpegData = directEnabled ? Self.jpeg(sheet) : nil
        if let jpegData { log.add("print", "JPEG \(jpegData.count / 1024) KB \(cachedJPEG ? "(al klaar)" : "gemaakt in \(PrintLog.ms(tj))")") }
        if directEnabled, let jpeg = jpegData {
            let ta = PrintLog.now()
            let target = await directTarget(printer)
            log.add("print", "adres \(target.map { "\($0.endpoint)" } ?? "niet gevonden") (\(PrintLog.ms(ta)))")
            if let t = target, t.acceptsJPEG {
                for _ in 0..<copies { enqueue(QueuedJob(jpeg: jpeg, sheet: sheet, printer: printer, jobName: jobName)) }
                let wait = quietUntil.timeIntervalSinceNow
                log.add("print", "in de printrij gezet (\(queue.count) in de rij\(wait > 0 ? ", printserver krijgt nog \(Int(wait)) s rust" : ""))")
                lastMethod = "Direct naar \(t.label) op \(t.endpoint) (\(t.tls ? "ipps" : "ipp"), /\(t.resource), via de printrij)"
                return true
            }
            lastMethod = "Via iOS (printserver niet gevonden of ondersteunt geen JPEG)"
        } else {
            lastMethod = "Via iOS"
        }

        return await printViaIOS(sheet: sheet, copies: copies, printer: printer, jobName: jobName)
    }

    /// De gewone (tragere) route via de printservice van iOS
    private func printViaIOS(sheet: UIImage, copies: Int, printer: UIPrinter, jobName: String) async -> Bool {
        // Eerst zeker weten dat iOS de printer gevonden heeft; anders blijft de opdracht in de wachtrij hangen.
        let tc = PrintLog.now()
        let reachable = await ensureContact(printer)
        PrintLog.shared.add("ios", "contact met printer: \(reachable ? "ok" : "geen antwoord") na \(PrintLog.ms(tc))")
        let tp = PrintLog.now()
        defer { PrintLog.shared.add("ios", "iOS-printservice klaar na \(PrintLog.ms(tp))") }

        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .photo
        info.jobName = jobName
        info.orientation = sheet.size.width > sheet.size.height ? .landscape : .portrait
        info.duplex = .none

        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.delegate = self
        controller.showsNumberOfCopies = false
        // Als JPEG aanbieden i.p.v. als UIImage: dan stuurt iOS het beeld rechtstreeks door (AirPrint
        // ondersteunt image/jpeg) en hoeft het niet eerst zelf om te rekenen naar een groot printbestand.
        let item: Any = Self.jpeg(sheet) ?? sheet
        controller.printingItem = nil
        controller.printingItems = Array(repeating: item, count: copies)

        let (ok, err) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, String?), Never>) in
            let handler = PrintCallbacks.printHandler { ok, err in
                DispatchQueue.main.async { cont.resume(returning: (ok, err)) }
            }
            if !controller.print(to: printer, completionHandler: handler) {
                handler(controller, false, nil)
            }
        }
        if ok && !reachable {
            lastError = "Opdracht verstuurd, maar de printer reageerde niet op contact; hij kan in de wachtrij blijven staan."
        }
        if !ok {
            lastError = err.map { "Printen mislukt: \($0)" } ?? "De printer \(printer.displayName) nam de opdracht niet aan. " + Self.hint
        }
        return ok
    }

    /// Printvel als JPEG (exact 1200×1800 px = 4×6 inch op 300 dpi), met een klein geheugen per vel
    static var jpegCache: (ObjectIdentifier, Data)?
    static func jpeg(_ img: UIImage) -> Data? {
        if let c = jpegCache, c.0 == ObjectIdentifier(img) { return c.1 }
        guard let d = img.jpegData(compressionQuality: 0.93) else { return nil }
        jpegCache = (ObjectIdentifier(img), d)
        return d
    }

    /// Alvast omzetten zodat de printknop direct kan versturen
    func preparePrint(_ sheet: UIImage) {
        _ = Self.jpeg(sheet)
    }

    static let hint = "Controleer of de iPad op hetzelfde wifi-netwerk zit als de printserver, en of 'Lokaal netwerk' aan staat bij Instellingen › Privacy en beveiliging › Lokaal netwerk › Photobooth."

    /// Contact met de printer zoeken, maximaal `timeout` seconden.
    func contact(_ printer: UIPrinter, timeout: Double = 8) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            PrintCallbacks.contact(printer, timeout: timeout) { ok in
                DispatchQueue.main.async { cont.resume(returning: ok) }
            }
        }
    }

    /// Verbinding controleren en uitleggen wat er mis is.
    func diagnose(_ profile: PrinterProfile) async -> String {
        guard let p = printer(profile) else { return "Geen printer ingesteld." }
        let ok = await contact(p)
        var lines = ["Printer: \(p.displayName)", "Adres: \(p.url.absoluteString)"]
        if ok {
            lines.append("Verbinding: OK")
            if let loc = p.displayLocation, !loc.isEmpty { lines.append("Locatie: \(loc)") }
            if let model = p.makeAndModel, !model.isEmpty { lines.append("Model: \(model)") }
        } else {
            lines.append("Verbinding: geen antwoord. " + Self.hint)
        }
        if let t = await directTarget(p, refresh: true) {
            lines.append("Snel printen: \(t.endpoint) \(t.tls ? "ipps" : "ipp") /\(t.resource)" + (t.acceptsJPEG ? " (JPEG ok)" : " (geen JPEG: valt terug op iOS)"))
            if !t.formats.isEmpty { lines.append("Formaten: \(t.formats.joined(separator: ", "))") }
        } else {
            lines.append("Snel printen: printserver niet gevonden via Bonjour")
        }
        // Welke IP-adressen meldt de printserver, en welke zijn vanaf deze iPad bereikbaar?
        if let host = p.url.host, !host.isEmpty, host.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) == nil {
            let port = NWEndpoint.Port(rawValue: UInt16(p.url.port ?? 631)) ?? 631
            let addrs = await DirectIPP.ipv4Addresses(of: host)
            if addrs.isEmpty {
                lines.append("IP-adressen: \(host) niet gevonden op dit netwerk")
            } else {
                var parts: [String] = []
                for a in addrs { parts.append(a + (await DirectIPP.tcpReachable(a, port: port) ? " (bereikbaar)" : " (geen antwoord)")) }
                lines.append("IP-adressen: " + parts.joined(separator: ", "))
            }
        }
        if let m = lastMethod { lines.append("Laatste print: \(m)") }
        return lines.joined(separator: "\n")
    }

    /// Testprint via het normale printvenster van iOS (handig om te zien of het aan de app of aan het netwerk ligt).
    func printWithDialog(sheet: UIImage, profile: PrinterProfile, from view: UIView) {
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .photo
        info.jobName = "Photobooth testprint"
        info.orientation = sheet.size.width > sheet.size.height ? .landscape : .portrait
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.delegate = self
        controller.printingItems = nil
        controller.printingItem = sheet
        let handler = PrintCallbacks.printHandler { ok, err in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let err { self.lastError = "Printen mislukt: \(err)" }
                }
            }
        }
        controller.present(from: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), in: view, animated: true, completionHandler: handler)
    }

    // MARK: Toestemming lokaal netwerk

    private var browser: NWBrowser?

    /// iOS vraagt pas om 'Lokaal netwerk' als de app zelf het netwerk afzoekt. De printerkiezer is een
    /// systeemvenster en doet dat niet namens ons, dus we zoeken hier kort zelf naar AirPrint-printers.
    func requestLocalNetworkAccess() {
        guard browser == nil else { return }
        browser = PrintCallbacks.startBrowser()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            self?.browser?.cancel()
            self?.browser = nil
        }
    }
}

extension PrintService: UIPrintInteractionControllerDelegate {
    /// Kies papier van 4 × 6 inch (288 × 432 punten). De printer(server) bepaalt of er gesneden wordt.
    nonisolated func printInteractionController(_ printInteractionController: UIPrintInteractionController, choosePaper paperList: [UIPrintPaper]) -> UIPrintPaper {
        let want = CGSize(width: 288, height: 432)
        // Zelf het dichtstbijzijnde formaat kiezen (staand of liggend), zonder op bestPaper te vertrouwen
        func diff(_ p: UIPrintPaper) -> CGFloat {
            let s = p.paperSize
            return min(abs(s.width - want.width) + abs(s.height - want.height),
                       abs(s.width - want.height) + abs(s.height - want.width))
        }
        if let best = paperList.min(by: { diff($0) < diff($1) }) { return best }
        return UIPrintPaper.bestPaper(forPageSize: want, withPapersFrom: paperList)
    }
}


/// Alle terugroep-functies van UIKit/Network staan hier, buiten de MainActor. UIKit roept ze soms
/// op een achtergrond-thread aan; zo kan dat nooit een crash geven, en elke callback telt maar één keer.
enum PrintCallbacks {
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if fired { return false }
            fired = true
            return true
        }
    }

    nonisolated static func printHandler(_ done: @escaping @Sendable (Bool, String?) -> Void) -> UIPrintInteractionController.CompletionHandler {
        let once = Once()
        return { _, completed, error in
            guard once.fire() else { return }
            done(completed && error == nil, error?.localizedDescription)
        }
    }

    final class PrinterBox: @unchecked Sendable {
        let printer: UIPrinter
        init(_ p: UIPrinter) { printer = p }
    }

    nonisolated static func pickerHandler(_ done: @escaping @Sendable (PrinterBox?) -> Void) -> UIPrinterPickerController.CompletionHandler {
        let once = Once()
        return { controller, selected, _ in
            guard once.fire() else { return }
            done(selected ? controller.selectedPrinter.map(PrinterBox.init) : nil)
        }
    }

    nonisolated static func contact(_ printer: UIPrinter, timeout: Double, _ done: @escaping @Sendable (Bool) -> Void) {
        let once = Once()
        printer.contactPrinter { ok in
            if once.fire() { done(ok) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if once.fire() { done(false) }
        }
    }

    nonisolated static func startBrowser() -> NWBrowser {
        let b = NWBrowser(for: .bonjour(type: "_ipp._tcp", domain: nil), using: .tcp)
        b.stateUpdateHandler = { _ in }
        b.browseResultsChangedHandler = { _, _ in }
        b.start(queue: DispatchQueue.global())
        return b
    }
}
