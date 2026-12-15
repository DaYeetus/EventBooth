import SwiftUI

/// Snelle instellingen: alles wat je bij het opbouwen van een event nodig hebt op één plek
/// (event bijwerken, LED-ring koppelen, printer kiezen en testen).
@MainActor
struct QuickSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var printer: PrintService
    @ObservedObject private var wifi = WiFiInfo.shared
    @ObservedObject private var keeper = WiFiKeeper.shared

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
                if let t = store.prefetchText {
                    Label(t, systemImage: "arrow.down.circle").font(.caption).foregroundStyle(.secondary)
                }
            }

            Section {
                HStack {
                    Label("Wifi", systemImage: wifi.ssid == nil ? "wifi.slash" : "wifi")
                    Spacer()
                    if let ssid = wifi.ssid {
                        Text(ssid).bold()
                    } else if wifi.needsPermission {
                        Text("geen toegang tot locatie").foregroundStyle(.secondary)
                    } else {
                        Text(wifi.checked ? "niet verbonden" : "…").foregroundStyle(.secondary)
                    }
                }
                if keeper.configured {
                    Toggle(isOn: $keeper.enabled) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Altijd verbinden met \(keeper.ssid)")
                            Text(keeper.enabled ? "Zet uit als je even met een ander netwerk wilt verbinden" : "Uit: de iPad blijft op het netwerk dat je zelf kiest")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                NavigationLink(keeper.configured ? "Booth-wifi wijzigen" : "Booth-wifi instellen (automatisch verbinden)") { WiFiSettingsView() }
                if wifi.needsPermission {
                    Button("Toegang geven (Instellingen › Photobooth › Locatie)") {
                        if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                    }
                }
            } header: { Text("Netwerk") } footer: {
                Text("Printer en iPad moeten op hetzelfde wifi-netwerk zitten.")
            }

            if !settings.isStation {
                LEDConnectionSection(showEditLink: true)
            }

            if !settings.isStation {
                Section("Camera") {
                    NavigationLink { CameraSettingsView() } label: {
                        Label("Camera afstellen (witbalans, belichting, zoom)", systemImage: "camera")
                    }
                }
            }

            if !settings.isStation, store.current?.settings.greenscreen?.enabled == true {
                Section {
                    NavigationLink { GreenScreenSetupView() } label: {
                        Label("Greenscreen afstellen (kleur groen kiezen)", systemImage: "eyedropper")
                    }
                } header: { Text("Greenscreen") } footer: {
                    Text("Dit event is een greenscreen-event. Wijs het groene doek aan in het live-beeld en bekijk meteen het resultaat.")
                }
            }

            Section {
                PrinterControls(compact: true)
                NavigationLink("Meer printerinstellingen") { PrinterSettingsView() }
            } header: { Text("Printer (alle formaten)") }
        }
        .navigationTitle("Snelle instellingen")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                BoothButton { settings.adminOpen = false }
            }
        }
        .onAppear { printer.requestLocalNetworkAccess(); wifi.refresh() }
    }
}
