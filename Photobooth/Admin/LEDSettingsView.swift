import SwiftUI

/// Verbinding met de LED-module: zoeken, koppelen, vergeten. Alleen LED-modules worden getoond.
/// (Strip-instellingen zoals aantal LEDs en type staan online bij Instellingen.)
@MainActor
struct LEDConnectionSection: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var led: LEDController
    @State private var showAllDevices = false
    @State private var showDiagnostics = false

    var body: some View {
        Section {
            Toggle(isOn: $settings.ledEnabled) { Label("LED-ring gebruiken", systemImage: "circle.dashed") }
            if settings.ledEnabled {
                HStack {
                    Text("Status")
                    Spacer()
                    Text(led.state.text).foregroundStyle(led.state == .connected ? .green : .secondary)
                }
                if let name = led.deviceName {
                    HStack { Text("Module"); Spacer(); Text(name).foregroundStyle(.secondary) }
                }
                Picker("Type module", selection: $led.type) {
                    ForEach(LEDControllerType.allCases) { t in Text(t.title).tag(t) }
                }
                if led.state == .scanning {
                    Button("Stop met zoeken") { led.stopScan() }
                } else {
                    Button(led.state == .connected ? "Andere LED-module kiezen" : "Zoek LED-module") { led.startScan() }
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
                if led.state == .scanning && list.isEmpty {
                    HStack { ProgressView(); Text("Zoeken naar LED-modules…").foregroundStyle(.secondary) }
                }
                if led.state == .scanning || !led.discovered.isEmpty {
                    Toggle("Ook andere Bluetooth-apparaten tonen", isOn: $showAllDevices).font(.footnote)
                }
                if !led.diagnostics.isEmpty {
                    DisclosureGroup("Technische gegevens van de module", isExpanded: $showDiagnostics) {
                        Text(led.diagnostics).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
                    }
                }
                if led.state != .notPaired {
                    Button("Module vergeten", role: .destructive) { led.forget() }
                }
            }
        } header: { Text("LED-module") } footer: {
            Text("Zie je de Salsa-module (S4-…) niet? Open even Fiesta zodat de module verbonden is, zoek hier opnieuw, koppel hem en sluit Fiesta daarna helemaal af. Aantal LEDs en type strip stel je online in bij Instellingen.")
        }
        .onChange(of: settings.ledEnabled) { _, on in led.enabled = on }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
