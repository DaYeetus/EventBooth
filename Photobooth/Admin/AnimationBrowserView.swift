import SwiftUI

/// Blader door de ingebouwde loopjes van de controller (SP105E: 0–200, SP107E/Salsa: 1–180) en geef de mooie een naam.
/// Favorieten worden op de website bewaard en verschijnen daar in de keuzelijst per event.
@MainActor
struct AnimationBrowserView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var store: EventStore

    @AppStorage("browserAnimation") private var number = 0
    @AppStorage("browserSpeed") private var speed = 3
    @AppStorage("browserBrightness") private var brightness = 5
    @State private var favorites: [APIClient.LEDFavorite] = []
    @State private var name = ""
    @State private var message: String?
    @State private var busy = false
    @State private var preview = LEDPreview()
    @State private var showRecord = false

    private var currentFavorite: APIClient.LEDFavorite? { favorites.first { $0.number == number } }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // Bediening
            ScrollView {
            VStack(spacing: 24) {
                if !led.isReady {
                    Label("LED-ring niet verbonden (\(led.state.text))", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                Text(currentFavorite?.name ?? "Loopje")
                    .font(.title2.bold())
                    .foregroundStyle(currentFavorite == nil ? .secondary : .primary)
                HStack(spacing: 30) {
                    stepButton("chevron.left.2", -10)
                    stepButton("chevron.left", -1)
                    Text("\(number)")
                        .font(.system(size: 96, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .frame(minWidth: 190)
                    stepButton("chevron.right", 1)
                    stepButton("chevron.right.2", 10)
                }
                HStack(spacing: 40) {
                    Stepper("Snelheid: \(speed)", value: $speed, in: 0...6)
                    Stepper("Helderheid: \(brightness)", value: $brightness, in: 0...6)
                }
                .frame(maxWidth: 560)

                VStack(spacing: 12) {
                    HStack {
                        TextField("Naam voor dit loopje", text: $name)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 360)
                        Button(currentFavorite == nil ? "Bewaar als favoriet" : "Naam wijzigen") { Task { await save(name) } }
                            .buttonStyle(.borderedProminent)
                            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || busy)
                        if currentFavorite != nil {
                            Button("Verwijderen", role: .destructive) { Task { await save("") } }
                                .disabled(busy)
                        }
                    }
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                }

                // Virtuele ring: zo verschijnt dit loopje op de website en in de app
                VStack(alignment: .leading, spacing: 14) {
                    Text("Voorbeeld op het scherm").font(.headline)
                    Text("De echte ring speelt het loopje af. Stel hier na hoe het eruitziet; dat voorbeeld wordt met de favoriet bewaard en verschijnt op de website, de voorstelpagina en in de app.")
                        .font(.footnote).foregroundStyle(.secondary)
                    HStack(alignment: .top, spacing: 24) {
                        VirtualRingView(config: .preview(preview, brightness: max(1, brightness)))
                            .frame(height: 300)
                        PreviewEditor(preview: $preview)
                    }
                    if currentFavorite != nil {
                        Button("Voorbeeld bewaren bij deze favoriet") { Task { await save(name) } }
                            .buttonStyle(.bordered)
                            .disabled(busy || preview == currentFavorite?.preview)
                    }
                }
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.secondary.opacity(0.1)))
                .frame(maxWidth: 640)
            }
            .padding(30)
            .frame(maxWidth: .infinity)
            }

            // Favorieten
            List {
                Section {
                    if favorites.isEmpty {
                        Text("Nog geen favorieten").foregroundStyle(.secondary)
                    }
                    ForEach(favorites) { fav in
                        Button {
                            number = fav.number
                        } label: {
                            HStack {
                                Text(fav.name)
                                Spacer()
                                Text("\(fav.number)").monospacedDigit().foregroundStyle(.secondary)
                                if fav.number == number { Image(systemName: "play.fill").foregroundStyle(.green) }
                            }
                        }
                    }
                } header: { Text("Favorieten") } footer: {
                    Text("Kies het loopje per event op de website, onder LED-ring.")
                }
            }
            .frame(width: 340)
        }
        .navigationTitle("Loopjes bekijken")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showRecord = true } label: { Label("Opname-modus", systemImage: "video") }
            }
        }
        .fullScreenCover(isPresented: $showRecord, onDismiss: { play() }) { RecordModeView() }
        .task { await load() }
        .onAppear {
            if !led.type.animationRange.contains(number) { number = led.type.animationRange.lowerBound }
            play()
        }
        .onChange(of: number) { _, _ in
            name = currentFavorite?.name ?? ""
            preview = currentFavorite?.preview ?? LEDPreview()
            message = nil
            play()
        }
        .onChange(of: speed) { _, v in led.setSpeed(v) }
        .onChange(of: brightness) { _, v in led.setBrightness(v) }
        .onDisappear {
            if let ev = store.current { led.startIdle(ev.settings.led) }
        }
    }

    private func stepButton(_ icon: String, _ delta: Int) -> some View {
        Button {
            let r = led.type.animationRange                  // rondlopend binnen het bereik van de controller
            let size = r.upperBound - r.lowerBound + 1
            number = r.lowerBound + ((number - r.lowerBound + delta) % size + size) % size
        } label: {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .bold))
                .frame(width: 70, height: 70)
                .background(Circle().fill(Color.secondary.opacity(0.15)))
        }
        .buttonStyle(.plain)
    }

    private func play() {
        led.testAnimation(number, speed: speed, brightness: brightness)
    }

    private func load() async {
        guard let api = APIClient(settings: settings) else {
            message = "Stel eerst de server in om favorieten te bewaren."
            return
        }
        do {
            favorites = try await api.ledFavorites()
            name = currentFavorite?.name ?? ""
            preview = currentFavorite?.preview ?? LEDPreview()
        } catch {
            message = "Favorieten ophalen mislukt: \(error.localizedDescription)"
        }
    }

    private func save(_ newName: String) async {
        guard let api = APIClient(settings: settings) else {
            message = "Stel eerst de server in."
            return
        }
        busy = true
        defer { busy = false }
        do {
            favorites = try await api.saveLEDFavorite(number: number, name: newName.trimmingCharacters(in: .whitespaces),
                                                      preview: newName.isEmpty ? nil : preview)
            name = currentFavorite?.name ?? ""
            message = newName.isEmpty ? "Verwijderd." : "Bewaard. Staat nu ook in de lijst op de website."
        } catch {
            message = "Bewaren mislukt: \(error.localizedDescription)"
        }
    }
}


/// Effect, kleuren (met gaten) en snelheid van het voorbeeld van een loopje
struct PreviewEditor: View {
    @Binding var preview: LEDPreview
    @State private var dropTarget: Int?

    private func move(_ from: Int, to: Int) {
        guard from != to, preview.colors.indices.contains(from), preview.colors.indices.contains(to) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            let c = preview.colors.remove(at: from)
            preview.colors.insert(c, at: to)
        }
        dropTarget = nil
    }

    @ViewBuilder
    private func chipFace(_ i: Int) -> some View {
        if preview.colors[safe: i] == "off" {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [4]))
                .foregroundStyle(.secondary)
                .overlay(Text("gat").font(.caption2).foregroundStyle(.secondary))
        } else {
            RoundedRectangle(cornerRadius: 8).fill(Color(hex: preview.colors[safe: i] ?? "#ffffff"))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Effect", selection: $preview.effect) {
                ForEach(LEDPreview.effects, id: \.id) { e in Text(e.title).tag(e.id) }
            }
            .pickerStyle(.menu)

            Text("Kleuren").font(.subheadline.bold())
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(preview.colors.indices, id: \.self) { i in
                    chip(i)
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius: 10)
                            .stroke(dropTarget == i ? Color.accentColor : .clear, lineWidth: 2))
                        .draggable("pbcolor:\(i)") {
                            chipFace(i).frame(width: 44, height: 44)
                        }
                        .dropDestination(for: String.self) { items, _ in
                            guard let s = items.first, s.hasPrefix("pbcolor:"), let from = Int(s.dropFirst(8)) else { return false }
                            move(from, to: i)
                            return true
                        } isTargeted: { on in
                            if on { dropTarget = i } else if dropTarget == i { dropTarget = nil }
                        }
                }
            }
            Text("Houd een kleur of gat vast en sleep hem naar een andere plek om de volgorde te veranderen.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { add("#ffffff") } label: { Label("Kleur", systemImage: "plus") }
                Button { add("off") } label: { Label("Gat", systemImage: "plus") }
            }
            .buttonStyle(.bordered)
            .disabled(preview.colors.count >= 12)

            VStack(alignment: .leading) {
                Text("Snelheid: \(preview.speed)").font(.subheadline)
                Slider(value: Binding(get: { Double(preview.speed) }, set: { preview.speed = Int($0.rounded()) }), in: 1...10, step: 1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func chip(_ i: Int) -> some View {
        VStack(spacing: 4) {
            if preview.colors[safe: i] == "off" {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [4]))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .overlay(Text("gat").font(.caption2).foregroundStyle(.secondary))
            } else {
                ColorPicker("", selection: Binding(
                    get: { Color(hex: preview.colors[safe: i] ?? "#ffffff") },
                    set: { c in if preview.colors.indices.contains(i) { preview.colors[i] = Self.hex(c) } }
                ), supportsOpacity: false)
                .labelsHidden()
                .frame(width: 44, height: 44)
            }
            Menu {
                if preview.colors[safe: i] == "off" {
                    Button("Maak er een kleur van") { preview.colors[i] = "#ffffff" }
                } else {
                    Button("Maak er een gat van") { preview.colors[i] = "off" }
                }
                if preview.colors.count > 1 {
                    Button("Verwijderen", role: .destructive) { preview.colors.remove(at: i) }
                }
            } label: {
                Image(systemName: "ellipsis.circle").font(.caption)
            }
        }
    }

    private func add(_ c: String) {
        guard preview.colors.count < 12 else { return }
        preview.colors.append(c)
    }

    static func hex(_ c: Color) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        _ = UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> Int { Int(max(0, min(255, (v * 255).rounded()))) }
        return String(format: "#%02x%02x%02x", byte(r), byte(g), byte(b))
    }
}
