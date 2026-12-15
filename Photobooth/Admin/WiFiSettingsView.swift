import SwiftUI

/// Instellen met welk wifi-netwerk de booth altijd moet verbinden (ook na een stroomstoring).
struct WiFiSettingsView: View {
    @ObservedObject private var keeper = WiFiKeeper.shared
    @ObservedObject private var wifi = WiFiInfo.shared
    @State private var ssid = ""
    @State private var password = ""
    @State private var showPassword = false
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Label("Nu verbonden met", systemImage: wifi.ssid == nil ? "wifi.slash" : "wifi")
                    Spacer()
                    Text(wifi.ssid ?? (wifi.needsPermission ? "geen toegang tot locatie" : "niet verbonden")).foregroundStyle(.secondary)
                }
                if !keeper.status.isEmpty {
                    Text(keeper.status).font(.footnote).foregroundStyle(.secondary)
                }
            }

            Section {
                Toggle(isOn: $keeper.enabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Automatisch verbinden met het booth-netwerk").bold()
                        Text(keeper.enabled ? "Aan: na een stroomstoring of op een ander netwerk gaat de iPad terug naar \(keeper.configured ? keeper.ssid : "het booth-netwerk")."
                                            : "Uit: de iPad blijft op het netwerk dat je zelf in Instellingen kiest.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Moet je even met een ander netwerk verbinden (bijv. de wifi van de locatie)? Zet dit dan eerst uit, anders zet de app de iPad binnen een paar minuten terug.")
            }

            Section {
                HStack {
                    TextField("Netwerknaam", text: $ssid)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if let cur = wifi.ssid, cur != ssid {
                        Button("Huidig netwerk") { ssid = cur }
                            .buttonStyle(.bordered)
                    }
                }
                HStack {
                    Group {
                        if showPassword {
                            TextField("Wachtwoord", text: $password)
                        } else {
                            SecureField(keeper.hasPassword && password.isEmpty ? "Wachtwoord (bewaard)" : "Wachtwoord", text: $password)
                        }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Button { showPassword.toggle() } label: { Image(systemName: showPassword ? "eye.slash" : "eye") }
                        .buttonStyle(.borderless)
                }
                Button("Opslaan en verbinden") {
                    keeper.save(ssid: ssid, password: password)
                    password = ""
                    saved = true
                }
                .disabled(ssid.trimmingCharacters(in: .whitespaces).isEmpty)
                if saved {
                    Text("Opgeslagen. Vraagt iOS om toestemming om te verbinden? Tik dan op 'Verbind'; dat is maar één keer nodig.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("Wifi-netwerk van de booth")
            } footer: {
                Text("Laat het wachtwoord leeg bij een open netwerk. Het wachtwoord blijft alleen op deze iPad (in de sleutelhanger).")
            }

            Section {
                Button("Nu verbinden") { keeper.joinNow() }
                    .disabled(!keeper.configured)
                if keeper.configured {
                    Button("Netwerk vergeten", role: .destructive) {
                        keeper.forget()
                        ssid = ""
                        password = ""
                        saved = false
                    }
                }
            } footer: {
                Text("Valt de wifi weg (bijvoorbeeld na een stroomstoring van de router) of zit de iPad op een ander netwerk, dan verbindt de app hem opnieuw met dit netwerk zodra het in de buurt is. Is het netwerk er niet, dan blijft de iPad gewoon waar hij is.")
            }
        }
        .navigationTitle("Wifi")
        .onAppear {
            ssid = keeper.ssid.isEmpty ? (wifi.ssid ?? "") : keeper.ssid
            wifi.refresh()
        }
    }
}
