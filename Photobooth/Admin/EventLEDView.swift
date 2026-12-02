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
        Form {
            LEDConnectionSection()
            if let ev = store.current, draft != nil {
                eventSections(ev)
            } else {
                Section("Verlichting") {
                    Text("Kies eerst een event; de verlichting stel je per event in.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("LED-ring")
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
    private func eventSections(_ ev: EventConfig) -> some View {
            if let d = draft {
                Section {
                    HStack {
                        Spacer()
                        VirtualRingView(config: .event(d, favorites: favorites))
                            .frame(height: 280)
                        Spacer()
                    }
                } header: { Text("Verlichting van \(ev.name)") }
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
            } header: { Text("Aftellen") } footer: {
                Text("De flits (kleur, helderheid, vooraf en na de foto) stel je in op de website bij het event › LED-ring. De booth flitst altijd met die instelling.")
            }
    }

    @ViewBuilder
    private var animationSection: some View {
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
        VStack(alignment: .leading, spacing: 6) {
            Text("Alle loopjes (echte opnames van de ring). Tik om te kiezen.").font(.footnote).foregroundStyle(.secondary)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                        ForEach(RecordedPatterns.shared.numbers, id: \.self) { n in
                            Button {
                                guard var d = draft else { return }
                                d.animation = n
                                draft = d
                                changed()
                            } label: {
                                VStack(spacing: 2) {
                                    VirtualRingView(config: .recorded(n, speed: draft?.animationSpeed ?? 3), fps: 12)
                                        .frame(height: 110)
                                    Text(label(n)).font(.caption2).lineLimit(1)
                                }
                                .padding(4)
                                .background(RoundedRectangle(cornerRadius: 10)
                                    .fill(Color(red: 0.07, green: 0.05, blue: 0.21)))
                                .overlay(RoundedRectangle(cornerRadius: 10)
                                    .stroke(draft?.animation == n ? Color.green : .clear, lineWidth: 3))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .id(n)
                        }
                    }
                    .padding(6)
                }
                .frame(height: 430)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color(red: 0.05, green: 0.04, blue: 0.17)))
                .onAppear { if let n = draft?.animation { proxy.scrollTo(n, anchor: .center) } }
            }
        }
    }

    private func label(_ n: Int) -> String {
        if let f = favorites.first(where: { $0.number == n }) { return "\(n) · \(f.name)" }
        return "nr. \(n)"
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
