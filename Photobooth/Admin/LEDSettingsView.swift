import SwiftUI

/// LED-ring: verbonden of niet, en zo niet een lijst met LED-modules om te kiezen.
/// Type module wordt automatisch herkend; strip-instellingen staan online bij Instellingen.
@MainActor
struct LEDConnectionSection: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var led: LEDController
    /// In Snelle instellingen: link naar "Led Ring Bewerken" in dit blok
    var showEditLink = false
    @State private var showAllDevices = false

    var body: some View {
        Section {
            Toggle(isOn: $settings.ledEnabled) { Label("LED-ring gebruiken", systemImage: "circle.dashed") }
            if settings.ledEnabled {
                if led.state == .connected {
                    Label("Verbonden", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    Button("Module vergeten", role: .destructive) { led.forget() }
                } else {
                    if led.state == .connecting {
                        HStack { ProgressView(); Text("Verbinden…").foregroundStyle(.secondary) }
                    } else if led.state == .bluetoothOff || led.state == .unauthorized {
                        Text(led.state.text).foregroundStyle(.orange)
                    }
                    let list = led.discovered.filter { $0.likely || showAllDevices }
                    ForEach(list) { d in
                        Button { led.pair(d) } label: {
                            HStack {
                                Image(systemName: d.likely ? "lightbulb.led.fill" : "dot.radiowaves.left.and.right")
                                VStack(alignment: .leading) {
                                    Text(d.name)
                                    if d.connectedElsewhere {
                                        Text("Verbonden met een andere app (bijv. Fiesta)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                if !d.connectedElsewhere { Text("\(d.rssi) dBm").font(.caption).foregroundStyle(.secondary) }
                            }
                        }
                    }
                    if led.state == .scanning {
                        HStack {
                            ProgressView()
                            Text(list.isEmpty ? "Zoeken naar LED-modules…" : "Tik op een module om te verbinden").foregroundStyle(.secondary)
                            Spacer()
                            Button("Stop") { led.stopScan() }.buttonStyle(.borderless)
                        }
                    } else if led.state != .connecting {
                        Button("Zoek LED-module") { led.startScan() }
                    }
                    if !led.discovered.isEmpty {
                        Toggle("Ook andere Bluetooth-apparaten tonen", isOn: $showAllDevices).font(.footnote)
                    }
                    if led.state != .notPaired && led.state != .scanning {
                        Button("Module vergeten", role: .destructive) { led.forget() }
                    }
                }
                if showEditLink {
                    NavigationLink { EventLEDView() } label: { Label("Led Ring Bewerken", systemImage: "sparkles") }
                }
            }
        } header: { Text("LED ring") } footer: {
            if settings.ledEnabled && led.state != .connected {
                Text("Zie je de Salsa-module (S4-…) niet? Open even Fiesta zodat de module verbonden is, zoek hier opnieuw, koppel hem en sluit Fiesta daarna helemaal af.")
            }
        }
        .onAppear {
            // Niet verbonden en geen module onthouden: meteen gaan zoeken
            if settings.ledEnabled && led.state == .notPaired { led.startScan() }
        }
        .onChange(of: settings.ledEnabled) { _, on in led.enabled = on }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
