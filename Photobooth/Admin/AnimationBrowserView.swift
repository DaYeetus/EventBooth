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

    private var currentFavorite: APIClient.LEDFavorite? { favorites.first { $0.number == number } }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            // Bediening
            VStack(spacing: 28) {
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
                Spacer()
            }
            .padding(30)
            .frame(maxWidth: .infinity)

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
        .task { await load() }
        .onAppear {
            if !led.type.animationRange.contains(number) { number = led.type.animationRange.lowerBound }
            play()
        }
        .onChange(of: number) { _, _ in
            name = currentFavorite?.name ?? ""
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
            favorites = try await api.saveLEDFavorite(number: number, name: newName.trimmingCharacters(in: .whitespaces))
            name = currentFavorite?.name ?? ""
            message = newName.isEmpty ? "Verwijderd." : "Bewaard. Staat nu ook in de lijst op de website."
        } catch {
            message = "Bewaren mislukt: \(error.localizedDescription)"
        }
    }
}
