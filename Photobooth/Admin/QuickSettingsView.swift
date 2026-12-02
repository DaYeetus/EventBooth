import SwiftUI

/// Snelle instellingen: alles wat je bij het opbouwen van een event nodig hebt op één plek
/// (event bijwerken, LED-ring koppelen, printer kiezen en testen).
@MainActor
struct QuickSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var printer: PrintService

    var body: some View {
        Form {
            Section("Event") {
                if let ev = store.current {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ev.name).font(.headline)
                        if let last = store.lastSync {
                            Text("Bijgewerkt om \(last.formatted(date: .omitted, time: .shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Button {
                        Task { await store.sync(id: ev.id, settings: settings) }
                    } label: {
                        HStack {
                            Label("Opnieuw synchroniseren", systemImage: "arrow.triangle.2.circlepath")
                            if store.syncing { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(store.syncing)
                } else {
                    Text("Nog geen event gekozen").foregroundStyle(.secondary)
                }
                NavigationLink("Event kiezen") { EventPickerView() }
            }

            if !settings.isStation {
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
                        if led.state == .scanning {
                            Button("Stop met zoeken") { led.stopScan() }
                        } else {
                            Button(led.state == .connected ? "Andere LED-module kiezen" : "Zoek LED-module") { led.startScan() }
                        }
                        let modules = led.discovered.filter { $0.likely }
                        ForEach(modules) { d in
                            Button {
                                led.pair(d)
                            } label: {
                                HStack {
                                    Image(systemName: "lightbulb.led.fill")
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
                        if led.state == .scanning && modules.isEmpty {
                            HStack { ProgressView(); Text("Zoeken naar LED-modules…").foregroundStyle(.secondary) }
                        }
                        if led.state == .connected {
                            Button("Test: flits") {
                                if let ev = store.current { led.flashOn(ev.settings.led) } else { led.showColor(RGB(r: 255, g: 255, b: 255)) }
                            }
                            Button("Startscherm-verlichting tonen") {
                                if let ev = store.current { led.startIdle(ev.settings.led) }
                            }
                            .disabled(store.current == nil)
                        }
                        NavigationLink("Meer LED-instellingen") { LEDSettingsView() }
                    }
                } header: { Text("LED-ring") } footer: {
                    Text("Alleen LED-modules worden getoond (geen tv's, telefoons of speakers). Staat de module er niet bij? Kijk bij Meer LED-instellingen.")
                }
            }

            Section {
                PrinterControls(compact: true)
                NavigationLink("Meer printerinstellingen") { PrinterSettingsView() }
            } header: { Text("Printer (alle formaten)") }
        }
        .navigationTitle("Snelle instellingen")
        .onAppear { printer.requestLocalNetworkAccess() }
    }
}
