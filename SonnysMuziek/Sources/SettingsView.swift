import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var session: PlaySession
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Pref.notes) private var notesOn = true
    @AppStorage(Pref.drawing) private var drawingOn = true
    @AppStorage(Pref.trim) private var trim = true
    @AppStorage(Pref.tvSize) private var tvSize = 1.0
    @AppStorage(Pref.tvRotation) private var tvRotation = 0
    @AppStorage(Pref.tvLine) private var tvLine = true
    @State private var backup: URL?
    @State private var backingUp = false
    @State private var backupError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Notities", isOn: $notesOn)
                    Toggle("Tekenen op de tekst", isOn: $drawingOn)
                } header: { Text("Extra's") } footer: { Text("Uitzetten verbergt ze overal, ook op de tv. Wat je al gemaakt hebt blijft bewaard.") }

                Section {
                    Toggle("Witte randen wegsnijden", isOn: $trim)
                } header: { Text("Tekst") } footer: { Text("Maakt de tekst zo groot mogelijk.") }

                Section {
                    Picker("Tekstgrootte", selection: $tvSize) {
                        Text("Klein").tag(0.55); Text("Middel").tag(0.75); Text("Groot").tag(1.0)
                    }
                    Toggle("Lijn tot waar de tv komt", isOn: $tvLine)
                    Picker("Draaien", selection: $tvRotation) {
                        Text("Niet").tag(0); Text("Kwartslag rechts").tag(90); Text("Kwartslag links").tag(270)
                    }
                } header: { Text("Tv") } footer: {
                    Text(session.tvAspect == nil
                         ? "Geen tv aangesloten. Sluit de tv aan met de usb-c/HDMI-adapter."
                         : "Tv aangesloten. Kleinere tekst laat meer regels tegelijk zien.")
                }

                Section {
                    if let backup {
                        ShareLink(item: backup) { Label("Delen (AirDrop of bewaren)", systemImage: "square.and.arrow.up") }
                    } else {
                        Button {
                            backingUp = true
                            Task {
                                do { backup = try await library.makeBackup() } catch { backupError = error.localizedDescription }
                                backingUp = false
                            }
                        } label: {
                            HStack { Label("Alles klaarzetten om te delen", systemImage: "archivebox"); if backingUp { Spacer(); ProgressView() } }
                        }
                        .disabled(backingUp || library.songs.isEmpty)
                    }
                    if let backupError { Text("Back-up maken is niet gelukt: \(backupError)").foregroundStyle(.red) }
                } header: { Text("Overzetten naar andere iPad / back-up") } footer: {
                    Text("Maakt een zip met alle nummers en setlists. Stuur die met AirDrop naar de andere iPad en kies daar Sonny's Muziek Text. Dubbele nummers worden overgeslagen, setlists met dezelfde naam bijgewerkt. Notities en tekeningen gaan niet mee.")
                }

                Section {
                    LabeledContent("Nummers", value: "\(library.songs.count)")
                    LabeledContent("Versie", value: version)
                }

                Section {
                    VStack(spacing: 10) {
                        Image("Expressive").resizable().scaledToFit().frame(maxWidth: 280)
                        Text("Gemaakt door Expressive Audio Rental").font(.footnote).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
                    .accessibilityElement(children: .ignore).accessibilityLabel("Gemaakt door Expressive Audio Rental")
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle("Instellingen").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Klaar") { dismiss() } } }
        }
    }

    private var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] ?? "") (\(i?["CFBundleVersion"] ?? ""))"
    }
}
