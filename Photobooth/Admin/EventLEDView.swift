import SwiftUI

/// De LED-ring van het huidige event instellen op de iPad zelf. Elke wijziging is meteen
/// op de ring te zien en wordt automatisch online opgeslagen (dezelfde instellingen als op de website).
@MainActor
struct EventLEDView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var led: LEDController

    @State private var draft: LEDSettings?
    @State private var favorites: [APIClient.LEDFavorite] = []
    @State private var saveTask: Task<Void, Never>?
    @State private var status: SaveStatus = .idle

    enum SaveStatus: Equatable {
        case idle, pending, saving, saved
        case failed(String)
    }

    private var animationRange: ClosedRange<Int> { led.type == .sp107e ? 1...180 : 0...200 }

    var body: some View {
        Group {
            if let ev = store.current, draft != nil {
                form(ev)
            } else {
                ContentUnavailableView("Geen event gekozen", systemImage: "circle.dashed",
                                       description: Text("Kies eerst een event in het beheermenu."))
            }
        }
        .navigationTitle("LED-ring van dit event")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { statusPill }
        }
        .onAppear {
            if draft == nil { draft = store.current?.settings.led }
        }
        .task { await loadFavorites() }
        .onDisappear {
            // Niet-opgeslagen wijziging direct wegschrijven
            if status == .pending { saveTask?.cancel(); save(now: true) }
        }
    }

    // MARK: Formulier

    @ViewBuilder
    private func form(_ ev: EventConfig) -> some View {
        Form {
            if !led.isReady {
                Section {
                    Label("LED-ring niet verbonden (\(led.state.text)). Je kunt wel instellen; het voorbeeld zie je zodra de ring verbonden is.",
                          systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            if let d = draft {
                Section {
                    HStack {
                        Spacer()
                        VirtualRingView(config: .event(d, favorites: favorites))
                            .frame(height: 280)
                        Spacer()
                    }
                    if d.idleMode == "animation", favorites.first(where: { $0.number == d.animation })?.has_preview != true {
                        Text("Van dit loopje is nog geen voorbeeld bewaard; je ziet een standaard regenboog. Stel het voorbeeld in bij 'Alle loopjes bekijken en benoemen'.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: { Text("Voorbeeld") }
            }

            Section {
                Picker("Verlichting", selection: binding(\.idleMode)) {
                    Text("Kleurenloop").tag("cycle")
                    Text("Ingebouwd loopje").tag("animation")
                    Text("Vaste kleur").tag("static")
                    Text("Uit").tag("off")
                }
                .pickerStyle(.segmented)

                switch draft?.idleMode {
                case "animation":
                    animationSection
                case "static":
                    ColorPicker("Kleur", selection: colorBinding(0), supportsOpacity: false)
                case "off":
                    EmptyView()
                default:
                    colorsSection
                }

                if draft?.idleMode != "off" {
                    Stepper("Ledring-helderheid: \(draft?.idleBrightness ?? 0)", value: binding(\.idleBrightness), in: 0...6)
                }
            } header: { Text("Startscherm") } footer: {
                Text("Wat je kiest is meteen op de ring te zien en wordt automatisch opgeslagen, ook op de website.")
            }

            Section {
                ColorPicker("Kleur tijdens aftellen", selection: hexBinding(\.countdownColor), supportsOpacity: false)
                Picker("Flits", selection: binding(\.flashMode)) {
                    Text("Wit (W-led)").tag("white1")
                    Text("Extra fel (RGB + W)").tag("white2")
                    Text("RGB-wit").tag("rgb")
                }
                Stepper("Flits-helderheid: \(draft?.flashBrightness ?? 0)", value: binding(\.flashBrightness), in: 0...6)
                Stepper("Flits vooraf: \(draft?.flashLeadMs ?? 700) ms", value: Binding(
                    get: { draft?.flashLeadMs ?? 700 },
                    set: { draft?.flashLeadMs = $0; changed() }), in: 0...3000, step: 100)
                Stepper("Flits na de foto: \(draft?.flashHoldMs ?? 0) ms", value: binding(\.flashHoldMs), in: 200...3000, step: 100)
                Toggle("Ring al op het felst tijdens het aftellen", isOn: Binding(
                    get: { draft?.flashDuringCountdown ?? false },
                    set: { draft?.flashDuringCountdown = $0; changed() }))
                Button("Flits testen") { testFlash() }
                    .disabled(!led.isReady)
            } header: { Text("Aftellen en flits") } footer: {
                Text("Flitst de ring te laat (foto al gemaakt voordat hij fel is)? Zet 'Flits vooraf' hoger. Met 'al op het felst tijdens het aftellen' hoeft er op het fotomoment niets te schakelen.")
            }
        }
    }

    @ViewBuilder
    private var animationSection: some View {
        if !favorites.isEmpty {
            Picker("Favoriet", selection: binding(\.animation)) {
                if !favorites.contains(where: { $0.number == draft?.animation }) {
                    Text("Nr. \(draft?.animation ?? 0)").tag(draft?.animation ?? 0)
                }
                ForEach(favorites) { f in Text("\(f.name) (\(f.number))").tag(f.number) }
            }
        }
        HStack {
            Text("Loopje nr.")
            Spacer()
            Button { step(-1) } label: { Image(systemName: "minus.circle.fill").font(.title2) }
                .buttonStyle(.borderless)
            Text("\(draft?.animation ?? 0)")
                .font(.title3.monospacedDigit().bold())
                .frame(minWidth: 56)
            Button { step(1) } label: { Image(systemName: "plus.circle.fill").font(.title2) }
                .buttonStyle(.borderless)
        }
        Stepper("Snelheid: \(draft?.animationSpeed ?? 0)", value: binding(\.animationSpeed), in: 0...6)
        NavigationLink("Alle loopjes bekijken en benoemen") { AnimationBrowserView() }
    }

    @ViewBuilder
    private var colorsSection: some View {
        let count = draft?.idleColors.count ?? 0
        ForEach(0..<count, id: \.self) { i in
            HStack {
                Image(systemName: "line.3.horizontal").foregroundStyle(.secondary)
                ColorPicker("Kleur \(i + 1)", selection: colorBinding(i), supportsOpacity: false)
                if count > 1 {
                    Button(role: .destructive) { removeColor(i) } label: {
                        Image(systemName: "minus.circle.fill")
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.red)
                }
            }
        }
        .onMove { from, to in
            guard var d = draft else { return }
            d.idleColors.move(fromOffsets: from, toOffset: to)
            draft = d
            changed()
        }
        if count < 8 {
            Button { addColor() } label: { Label("Kleur toevoegen", systemImage: "plus") }
        }
        if count > 1 {
            Text("Houd een kleur vast en sleep hem om de volgorde te veranderen.").font(.caption).foregroundStyle(.secondary)
        }
        Stepper("Per kleur: \(draft?.cycleSeconds ?? 0) s", value: binding(\.cycleSeconds), in: 1...30)
    }

    @ViewBuilder
    private var statusPill: some View {
        switch status {
        case .idle: EmptyView()
        case .pending, .saving:
            HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Opslaan…") }.font(.footnote)
        case .saved:
            Label("Opgeslagen", systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
        case .failed(let msg):
            Button { save(now: true) } label: {
                Label(msg, systemImage: "exclamationmark.triangle.fill").font(.footnote)
            }
            .foregroundStyle(.orange)
        }
    }

    // MARK: Bindings

    private func binding<T>(_ key: WritableKeyPath<LEDSettings, T>) -> Binding<T> {
        Binding(
            get: { draft![keyPath: key] },
            set: { draft![keyPath: key] = $0; changed() }
        )
    }

    private func hexBinding(_ key: WritableKeyPath<LEDSettings, String>) -> Binding<Color> {
        Binding(
            get: { Color(hex: draft![keyPath: key]) },
            set: { draft![keyPath: key] = Self.hex($0); changed() }
        )
    }

    private func colorBinding(_ i: Int) -> Binding<Color> {
        Binding(
            get: { Color(hex: draft?.idleColors[safe: i] ?? "#ffffff") },
            set: { c in
                guard var d = draft else { return }
                if d.idleColors.isEmpty { d.idleColors = ["#ffffff"] }
                if d.idleColors.indices.contains(i) { d.idleColors[i] = Self.hex(c) }
                draft = d
                changed()
            }
        )
    }

    // MARK: Acties

    private func step(_ delta: Int) {
        guard var d = draft else { return }
        let r = animationRange
        var n = d.animation + delta
        if n > r.upperBound { n = r.lowerBound }
        if n < r.lowerBound { n = r.upperBound }
        d.animation = n
        draft = d
        changed()
    }

    private func addColor() {
        guard var d = draft, d.idleColors.count < 8 else { return }
        d.idleColors.append(d.idleColors.last ?? "#ffffff")
        draft = d
        changed()
    }

    private func removeColor(_ i: Int) {
        guard var d = draft, d.idleColors.count > 1, d.idleColors.indices.contains(i) else { return }
        d.idleColors.remove(at: i)
        draft = d
        changed()
    }

    private func testFlash() {
        guard let d = draft else { return }
        led.flashOn(d)
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(200, d.flashHoldMs)) * 1_000_000)
            led.startIdle(d)
        }
    }

    /// Meteen tonen op de ring; opslaan gebeurt even later (zodat schuiven niet elke stap verstuurt).
    private func changed() {
        guard let d = draft else { return }
        if d.idleMode == "animation", !animationRange.contains(d.animation) {
            draft?.animation = min(max(d.animation, animationRange.lowerBound), animationRange.upperBound)
        }
        led.startIdle(draft!)
        status = .pending
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return }
            save(now: true)
        }
    }

    private func save(now: Bool) {
        guard let d = draft else { return }
        status = .saving
        Task { @MainActor in
            do {
                try await store.saveLED(d, settings: settings)
                if draft == d { status = .saved }
            } catch {
                let reason = error.localizedDescription
                if reason.contains("404") {
                    status = .failed("Niet opgeslagen: werk eerst de website bij (nieuwe versie nodig)")
                } else {
                    status = .failed("Niet opgeslagen: \(reason) – tik om opnieuw te proberen")
                }
            }
        }
    }

    private func loadFavorites() async {
        guard let api = APIClient(settings: settings) else { return }
        if let list = try? await api.ledFavorites() { favorites = list.sorted { $0.number < $1.number } }
    }

    private static func hex(_ c: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        _ = UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int(max(0, min(255, (v * 255).rounded()))) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }
}
