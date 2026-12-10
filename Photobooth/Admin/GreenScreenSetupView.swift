import SwiftUI
import CoreImage
import CoreMedia

/// Camerabeelden voor het afstellen van het greenscreen: het ruwe beeld (om groen aan te wijzen)
/// en meteen het resultaat met de achtergrond eronder.
final class GreenSetupSink: FrameSink {
    private let lock = NSLock()
    private var settings: GreenScreenSettings
    private var bgSource: UIImage?
    private var background: CIImage?
    private var cachedBg: (CGRect, CIImage)?
    private var last = Date.distantPast
    private let onFrame: (CGImage, CGImage?, SIMD3<Float>) -> Void

    init(settings: GreenScreenSettings, background: UIImage?, onFrame: @escaping (CGImage, CGImage?, SIMD3<Float>) -> Void) {
        self.settings = settings
        self.onFrame = onFrame
        setBackground(background)
    }

    func update(settings: GreenScreenSettings, background: UIImage?) {
        lock.lock(); defer { lock.unlock() }
        self.settings = settings
        if background !== bgSource { setBackground(background) }
    }

    private func setBackground(_ img: UIImage?) {
        bgSource = img
        cachedBg = nil
        if let img, let ci = GreenScreen.ciImage(img) {
            background = ci
        } else {
            // Geen achtergrond: een ruitjespatroon, dan zie je goed wat er weggehaald wordt
            background = CIFilter(name: "CICheckerboardGenerator", parameters: [
                "inputColor0": CIColor(red: 0.85, green: 0.85, blue: 0.85), "inputColor1": CIColor(red: 1, green: 1, blue: 1),
                "inputWidth": 24, "inputCenter": CIVector(x: 0, y: 0),
            ])?.outputImage
        }
    }

    func handle(_ sample: CMSampleBuffer, isAudio: Bool) {
        guard !isAudio, Date().timeIntervalSince(last) > 0.08, let buf = CMSampleBufferGetImageBuffer(sample) else { return }
        last = Date()
        var img = CIImage(cvPixelBuffer: buf)
        let side = max(img.extent.width, img.extent.height)
        if side > 960 {
            let s = 960 / side
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        guard let raw = GreenScreen.context.createCGImage(img, from: img.extent) else { return }

        lock.lock()
        let gs = settings
        var bg: CIImage?
        if let background {
            if let c = cachedBg, c.0 == img.extent { bg = c.1 } else {
                let scaled = background.extent.isInfinite ? background.cropped(to: img.extent) : GreenScreen.cover(background, in: img.extent)
                let cg = GreenScreen.context.createCGImage(scaled, from: img.extent)
                bg = cg.map { CIImage(cgImage: $0) } ?? scaled
                cachedBg = (img.extent, bg!)
            }
        }
        lock.unlock()

        guard let bg else { onFrame(raw, nil, GreenScreen.defaultKey); return }
        let (out, key) = GreenScreen.composite(CIImage(cgImage: raw), background: bg, settings: gs, key: nil)
        onFrame(raw, GreenScreen.context.createCGImage(out, from: img.extent), key)
    }
}

/// Greenscreen afstellen op de iPad: tik in het live-beeld op het groene doek om die kleur te kiezen,
/// stel de gevoeligheid bij en bekijk meteen het resultaat. Wordt online bij het event bewaard.
@MainActor
struct GreenScreenSetupView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var camera: CameraController
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var store: EventStore

    @State private var gs = GreenScreenSettings()
    @State private var loaded = false
    @State private var raw: CGImage?
    @State private var keyed: CGImage?
    @State private var usedKey = GreenScreen.defaultKey
    @State private var showResult = false
    @State private var bgIndex = 0
    @State private var sink: GreenSetupSink?
    @State private var picked: CGPoint?          // plek van de laatste tik (0...1 in het beeld)
    @State private var flashOn = true
    @State private var saveTask: Task<Void, Never>?
    @State private var saveNote: String?

    private var mirrored: Bool {
        guard let c = store.current?.settings.camera else { return false }
        return c.mirrorPreview != c.mirrorPhoto
    }
    private var keySwatch: Color { Color(red: Double(usedKey.x), green: Double(usedKey.y), blue: Double(usedKey.z)) }
    private var backgrounds: [AssetInfo] { store.current?.greenScreenBackgrounds ?? [] }
    @State private var bgCache: (Int, UIImage)?
    private var bgImage: UIImage? {
        guard backgrounds.indices.contains(bgIndex) else { return nil }
        let id = backgrounds[bgIndex].id
        if let c = bgCache, c.0 == id { return c.1 }
        return store.image(asset: id)
    }
    private func refreshBackground() {
        if backgrounds.indices.contains(bgIndex), let img = store.image(asset: backgrounds[bgIndex].id) {
            bgCache = (backgrounds[bgIndex].id, img)
        } else { bgCache = nil }
        sink?.update(settings: gs, background: bgCache?.1)
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            previewColumn
            controls
        }
        .navigationTitle("Greenscreen")
        .onAppear {
            if !loaded, let g = store.current?.settings.greenscreen { gs = g; loaded = true }
            camera.apply(settings.camera)
            if backgrounds.indices.contains(bgIndex), let img = store.image(asset: backgrounds[bgIndex].id) { bgCache = (backgrounds[bgIndex].id, img) }
            startStream()
            if flashOn, let ev = store.current { led.flashOn(ev.settings.led) }
        }
        .onDisappear {
            camera.stopStream()
            sink = nil
            if flashOn, let ev = store.current { led.startIdle(ev.settings.led) }
        }
        .onChange(of: gs) { _, new in
            sink?.update(settings: new, background: bgImage)
            scheduleSave(new)
        }
        .onChange(of: bgIndex) { _, _ in refreshBackground() }
        .onChange(of: store.current?.version) { _, _ in
            // Event opnieuw opgehaald (bijv. na opslaan): achtergrond bijwerken en de camera zeker aan dit scherm houden
            refreshBackground()
            if let sink { camera.startStream(to: sink) }
        }
        .onChange(of: flashOn) { _, on in
            guard let ev = store.current else { return }
            if on { led.flashOn(ev.settings.led) } else { led.startIdle(ev.settings.led) }
        }
    }

    // MARK: Onderdelen (los, zodat de compiler het snel kan nagaan)

    private var previewColumn: some View {
        VStack(spacing: 12) {
            Picker("", selection: $showResult) {
                Text("Groen aanwijzen").tag(false)
                Text("Resultaat").tag(true)
            }
            .pickerStyle(.segmented)

            ZStack(alignment: .bottomTrailing) {
                // Houdt de camera aan; we tonen zelf de bewerkte beelden
                CameraPreview(camera: camera, active: true, fill: false).opacity(0.01)
                Color.black
                cameraImage
                // Klein het andere beeld erbij (bij aanwijzen het resultaat, bij resultaat het ruwe beeld)
                if let small = showResult ? raw : keyed {
                    Image(decorative: small, scale: 1)
                        .resizable().scaledToFit()
                        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                        .frame(width: 220)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: 2))
                        .padding(12)
                        .allowsHitTesting(false)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12))

            Text(showResult ? "Zo komen de foto's eruit te zien. Tik op het groen dat nog zichtbaar is om die kleur te kiezen." : "Tik in het beeld op het groene doek om precies die kleur groen te kiezen.")
                .font(.footnote).foregroundStyle(.secondary)
            if !backgrounds.isEmpty && bgImage == nil {
                Text("De achtergrond is nog niet op deze iPad gedownload. Synchroniseer het event, tot die tijd zie je een ruitjespatroon.")
                    .font(.footnote).foregroundStyle(.orange)
            }
            Toggle("Flits aan tijdens afstellen", isOn: $flashOn)
                .disabled(store.current == nil)
        }
        .padding()
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private var cameraImage: some View {
        if let img = showResult ? (keyed ?? raw) : raw {
            GeometryReader { geo in
                let fit = fittedRect(CGSize(width: img.width, height: img.height), in: geo.size)
                ZStack(alignment: .topLeading) {
                    Image(decorative: img, scale: 1)
                        .resizable().scaledToFit()
                        .scaleEffect(x: mirrored ? -1 : 1, y: 1)
                        .frame(width: geo.size.width, height: geo.size.height)
                    if !showResult, let p = picked {
                        Circle().stroke(.white, lineWidth: 3)
                            .background(Circle().fill(keySwatch))
                            .frame(width: 34, height: 34)
                            .shadow(radius: 3)
                            .position(x: fit.minX + p.x * fit.width, y: fit.minY + p.y * fit.height)
                    }
                }
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { v in
                    pick(at: v.location, fit: fit)
                    // Meteen het resultaat groot laten zien (met de achtergrond erin)
                    if picked != nil { withAnimation { showResult = true } }
                })
            }
        } else {
            ProgressView().tint(.white).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var controls: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(keySwatch)
                        .frame(width: 48, height: 48)
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(.secondary.opacity(0.4)))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(gs.keyColor.isEmpty ? "Automatisch" : gs.keyColor.uppercased()).font(.headline)
                        Text(gs.keyColor.isEmpty ? "Gemeten uit de bovenrand van het beeld" : "Aangewezen in het beeld")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if !gs.keyColor.isEmpty {
                    Button("Weer automatisch meten") { gs.keyColor = ""; picked = nil }
                }
            } header: { Text("Kleur van het doek") } footer: {
                Text("Tik links in het beeld op het groen. Kies een plek die gemiddeld belicht is, niet de felste of donkerste plek.")
            }

            Section {
                slider("Gevoeligheid", value: $gs.sensitivity)
                slider("Zachte rand", value: $gs.softness)
                slider("Groene gloed wegfilteren", value: $gs.spill)
            } header: { Text("Afstelling") } footer: {
                Text("Blijft er groen staan? Zet de gevoeligheid hoger. Verdwijnen er stukjes van mensen? Zet hem lager. Groene randjes om haar en kleding: zet de groene gloed hoger.")
            }

            if backgrounds.isEmpty {
                Section {
                    Text("Nog geen greenscreen-achtergronden. Voeg ze toe op de website bij het event › Greenscreen. Tot die tijd zie je een ruitjespatroon.")
                        .foregroundStyle(.secondary)
                }
            } else {
                Section("Voorbeeld met achtergrond") {
                    Picker("Achtergrond", selection: $bgIndex) {
                        ForEach(backgrounds.indices, id: \.self) { i in Text("Achtergrond \(i + 1)").tag(i) }
                    }
                }
            }

            if let saveNote {
                Section { Text(saveNote).foregroundStyle(.secondary) }
            }
        }
        .frame(width: 430)
    }

    // MARK: Camera

    private func startStream() {
        let s = GreenSetupSink(settings: gs, background: bgImage) { raw, keyed, key in
            Task { @MainActor in
                self.raw = raw
                self.keyed = keyed
                self.usedKey = key
            }
        }
        sink = s
        camera.startStream(to: s)
    }

    /// Kleur onder de vinger (gemiddelde van een klein vlakje) als sleutelkleur
    private func pick(at loc: CGPoint, fit: CGRect) {
        guard let raw, fit.contains(loc) else { return }
        var u = (loc.x - fit.minX) / fit.width
        let v = (loc.y - fit.minY) / fit.height
        picked = CGPoint(x: u, y: v)
        if mirrored { u = 1 - u }
        let w = CGFloat(raw.width), h = CGFloat(raw.height)
        let r: CGFloat = max(4, min(w, h) * 0.01)
        let rect = CGRect(x: u * w - r, y: (1 - v) * h - r, width: r * 2, height: r * 2)   // CoreImage: y omhoog
            .intersection(CGRect(x: 0, y: 0, width: w, height: h))
        guard !rect.isEmpty,
              let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: CIImage(cgImage: raw), kCIInputExtentKey: CIVector(cgRect: rect)])?.outputImage
        else { return }
        var px = [UInt8](repeating: 0, count: 4)
        GreenScreen.context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                                   format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        gs.keyColor = String(format: "#%02x%02x%02x", px[0], px[1], px[2])
        PrintLog.shared.add("greenscreen", "kleur gekozen: \(gs.keyColor)")
    }

    private func fittedRect(_ size: CGSize, in box: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let s = min(box.width / size.width, box.height / size.height)
        let w = size.width * s, h = size.height * s
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }

    // MARK: Opslaan (online bij het event)

    private func scheduleSave(_ g: GreenScreenSettings) {
        guard let ev = store.current, ev.settings.greenscreen != g else { return }
        saveNote = "Opslaan…"
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            if Task.isCancelled { return }
            guard let api = APIClient(settings: settings) else { saveNote = "Geen verbinding met de website ingesteld."; return }
            do {
                try await api.updateEvent(id: ev.id, ["greenscreen": [
                    "key_color": g.keyColor, "sensitivity": g.sensitivity, "softness": g.softness, "spill": g.spill,
                ]])
                await store.sync(id: ev.id, settings: settings)
                saveNote = "Opgeslagen bij het event"
            } catch {
                saveNote = "Niet opgeslagen: \(error.localizedDescription)"
            }
        }
    }

    private func slider(_ title: String, value: Binding<Int>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack { Text(title); Spacer(); Text("\(value.wrappedValue)").monospacedDigit().foregroundStyle(.secondary) }
            Slider(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0.rounded()) }), in: 0...100, step: 1)
        }
    }
}
