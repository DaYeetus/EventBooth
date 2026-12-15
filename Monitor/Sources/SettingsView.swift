import SwiftUI
import UIKit

struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @State private var testResult: String?
    @State private var testing = false
    @State private var confirmLogout = false

    private func binding(_ code: String) -> Binding<Bool> {
        Binding(
            get: { state.prefs.codes.contains(code) },
            set: { on in
                var c = state.prefs.codes.filter { $0 != code }
                if on { c.append(code) }
                state.prefs.codes = c
                Task { await state.savePrefs() }
            })
    }

    var body: some View {
        NavigationStack {
            Form {
                if state.pushAllowed == false {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Meldingen staan uit voor deze app", systemImage: "bell.slash.fill").foregroundStyle(Color.pbBad).bold()
                            Text("Zet ze aan in Instellingen › Booth Monitor › Berichtgeving om storingen te krijgen.").font(.footnote)
                            Button("Open Instellingen") {
                                if let u = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(u) }
                            }
                        }
                    }
                } else if !state.serverPush {
                    Section {
                        Text("Pushmeldingen zijn nog niet ingesteld op de website (APNs-sleutel ontbreekt in config.php). Je keuzes worden wel bewaard.")
                            .font(.footnote).foregroundStyle(Color.pbWarn)
                    }
                }

                Section {
                    ForEach(state.categories) { c in
                        Toggle(isOn: binding(c.code)) {
                            Label(c.label, systemImage: issueIcon(c.code))
                        }
                    }
                } header: {
                    Text("Melding bij")
                } footer: {
                    Text("Deze keuzes gelden alleen voor deze telefoon. Je krijgt meldingen van je eigen booths én van booths die met jou gedeeld zijn.")
                }
                .disabled(state.pushToken == nil)

                Section {
                    Toggle("Geluid", isOn: Binding(get: { state.prefs.sound }, set: { state.prefs.sound = $0; Task { await state.savePrefs() } }))
                    Toggle("Ook melden als het opgelost is", isOn: Binding(get: { state.prefs.resolved }, set: { state.prefs.resolved = $0; Task { await state.savePrefs() } }))
                    Picker("Pas melden na", selection: Binding(get: { state.prefs.delay }, set: { state.prefs.delay = $0; Task { await state.savePrefs() } })) {
                        Text("Direct").tag(0)
                        Text("1 minuut").tag(1)
                        Text("2 minuten").tag(2)
                        Text("5 minuten").tag(5)
                        Text("10 minuten").tag(10)
                    }
                } footer: {
                    Text("Met een korte wachttijd krijg je geen melding van storingen die vanzelf weer weg zijn (bijv. even de klep open bij het wisselen van de rol). Trillen volgt de instelling van je iPhone; zonder geluid trilt hij alleen.")
                }
                .disabled(state.pushToken == nil)

                Section {
                    Button {
                        testing = true
                        Task {
                            testResult = await state.testPush()
                            testing = false
                        }
                    } label: {
                        HStack { Text("Testmelding sturen"); if testing { Spacer(); ProgressView() } }
                    }
                    .disabled(state.pushToken == nil || testing)
                    if let testResult { Text(testResult).font(.footnote).foregroundStyle(.secondary) }
                    if state.pushToken == nil && state.pushAllowed != false {
                        Text("Deze telefoon wordt nog aangemeld voor meldingen…").font(.footnote).foregroundStyle(.secondary)
                    }
                }

                Section("Account") {
                    LabeledContent("Naam", value: state.userName)
                    LabeledContent("Account", value: state.accountName)
                    LabeledContent("Server", value: URL(string: state.server)?.host ?? state.server)
                    Button("Uitloggen", role: .destructive) { confirmLogout = true }
                }

                Section {
                    Text("Booth Monitor \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") (\(Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""))")
                        .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle("Meldingen")
            .task { await state.setupPush() }
            .confirmationDialog("Uitloggen? Deze telefoon krijgt dan geen meldingen meer.", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("Uitloggen", role: .destructive) { Task { await state.logout() } }
            }
        }
    }
}
