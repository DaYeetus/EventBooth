import SwiftUI

/// Beheer (achter de pincode): event, camera, LED-ring, printers, server.
@MainActor
struct AdminView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var uploads: UploadQueue
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var printer: PrintService
    @State private var crashText: String? = CrashLog.last

    var body: some View {
        NavigationStack {
            List {
                Section("Event") {
                    if let ev = store.current {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ev.name).font(.headline)
                            Text([DateText.long(ev.eventDate), "\(ev.layout.format) · \(ev.shots) foto's"].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let last = store.lastSync {
                                Text("Laatst gesynchroniseerd: \(last.formatted(date: .omitted, time: .shortened))")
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
                        Text("Prints dit event op deze iPad: \(settings.printCount(event: ev.id))")
                            .font(.subheadline)
                    } else {
                        Text("Nog geen event gekozen").foregroundStyle(.secondary)
                    }
                    NavigationLink("Event kiezen") { EventPickerView() }
                    if store.current != nil {
                        NavigationLink { EventLEDView() } label: {
                            Label("LED-ring van dit event instellen", systemImage: "sparkles")
                        }
                    }
                    if let err = store.lastError {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                }

                if let crash = crashText {
                    Section {
                        Text(crash).font(.system(.caption2, design: .monospaced)).textSelection(.enabled).lineLimit(12)
                        ShareLink(item: crash) { Label("Doorsturen", systemImage: "square.and.arrow.up") }
                        Button("Wissen", role: .destructive) { CrashLog.clear(); crashText = nil }
                    } header: { Text("App is vorige keer afgesloten") }
                }

                Section("Apparatuur") {
                    NavigationLink { CameraSettingsView() } label: {
                        Label("Camera (witbalans, belichting, zoom)", systemImage: "camera")
                    }
                    NavigationLink { LEDSettingsView() } label: {
                        HStack {
                            Label("LED-ring", systemImage: "circle.dashed")
                            Spacer()
                            Text(led.state.text).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink { PrinterSettingsView() } label: {
                        HStack {
                            Label("Printers", systemImage: "printer")
                            Spacer()
                            Text(printer.printerName(.strip) ?? printer.printerName(.photo) ?? "Niet ingesteld").foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Online") {
                    NavigationLink { ServerSettingsView() } label: {
                        Label("Server en apparaatsleutel", systemImage: "network")
                    }
                    HStack {
                        Label("Wachtende uploads", systemImage: "icloud.and.arrow.up")
                        Spacer()
                        Text("\(uploads.pendingCount)")
                        if uploads.pendingCount > 0 {
                            Button("Nu proberen") { uploads.kick() }.buttonStyle(.bordered)
                        }
                    }
                    if !uploads.online {
                        Text("Geen internet. Foto's worden bewaard en later geüpload.").font(.footnote).foregroundStyle(.orange)
                    } else if let err = uploads.lastError, uploads.pendingCount > 0 {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                }

                Section("Beveiliging") {
                    NavigationLink("Pincode wijzigen") { PinChangeView() }
                }

                Section {
                    Text("Tip: zet Begeleide toegang aan (Instellingen › Toegankelijkheid) zodat gasten de app niet kunnen verlaten. Foto's staan ook als back-up in de Bestanden-app onder 'Op mijn iPad › Photobooth'.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Beheer")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Naar photobooth") { dismiss() }.bold()
                }
            }
        }
    }
}

// MARK: - Server

@MainActor
struct ServerSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var url = ""
    @State private var key = ""
    @State private var result: String?
    @State private var testing = false

    var body: some View {
        Form {
            Section {
                TextField("https://www.eventvrienden.nl/Photobooth", text: $url)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
            } header: { Text("Server-adres") }
            Section {
                TextField("Plak hier de sleutel", text: $key)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
            } header: { Text("Apparaatsleutel") } footer: {
                Text("Maak een sleutel aan op de website onder iPads.")
            }
            Section {
                Button("Opslaan en verbinding testen") { Task { await save() } }
                    .disabled(testing)
                if testing { ProgressView() }
                if let result { Text(result) }
            }
        }
        .navigationTitle("Server")
        .onAppear {
            url = settings.serverURL
            key = settings.deviceKey
        }
    }

    private func save() async {
        settings.serverURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        settings.deviceKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api = APIClient(settings: settings) else {
            result = "Vul een geldig adres en een volledige sleutel in."
            return
        }
        testing = true
        defer { testing = false }
        do {
            let name = try await api.ping()
            result = "✅ Verbonden als \"\(name)\""
        } catch {
            result = "❌ \(error.localizedDescription)"
        }
    }
}

// MARK: - Event kiezen

@MainActor
struct EventPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @State private var events: [EventSummary] = []
    @State private var loading = true
    @State private var error: String?

    var body: some View {
        List {
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            ForEach(events) { ev in
                Button {
                    Task {
                        await store.sync(id: ev.id, settings: settings)
                        if store.current?.id == ev.id { dismiss() }
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(ev.name).font(.headline)
                            Text([DateText.long(ev.eventDate), ev.location ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if store.current?.id == ev.id { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
                    }
                }
                .disabled(store.syncing)
            }
        }
        .overlay { if store.syncing { ProgressView("Downloaden…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .navigationTitle("Event kiezen")
        .task { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        guard let api = APIClient(settings: settings) else {
            error = "Stel eerst de server in."
            loading = false
            return
        }
        loading = true
        defer { loading = false }
        do {
            events = try await api.events()
            error = events.isEmpty ? "Geen komende events gevonden op de website." : nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Pincode

@MainActor
struct PinChangeView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var settings: AppSettings
    @State private var pin1 = ""
    @State private var pin2 = ""
    @State private var message: String?

    var body: some View {
        Form {
            SecureField("Nieuwe pincode (4–8 cijfers)", text: $pin1).keyboardType(.numberPad)
            SecureField("Herhaal pincode", text: $pin2).keyboardType(.numberPad)
            Button("Opslaan") {
                guard pin1.count >= 4, pin1.count <= 8, pin1.allSatisfy(\.isNumber) else {
                    message = "Gebruik 4 tot 8 cijfers."
                    return
                }
                guard pin1 == pin2 else {
                    message = "De pincodes zijn niet gelijk."
                    return
                }
                settings.adminPin = pin1
                dismiss()
            }
            if let message { Text(message).foregroundStyle(.red) }
        }
        .navigationTitle("Pincode")
    }
}
