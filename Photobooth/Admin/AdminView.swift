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
    @State private var cleaning = false
    // (bijwerken als je terugkomt uit het ontwikkelaarsmenu)

    @ViewBuilder
    private var codeSection: some View {
        Section {
            NavigationLink { ServerSettingsView() } label: {
                HStack {
                    Label("Photobooth-code", systemImage: "key.fill")
                    Spacer()
                    if settings.isDemo {
                        Text("DEMO").font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.orange.opacity(0.3)))
                    } else {
                        Text("Actief").font(.caption.bold()).foregroundStyle(.green)
                    }
                }
            }
        } footer: {
            if settings.isDemo {
                Text(settings.codeRejected && !settings.codeMessage.isEmpty ? settings.codeMessage
                     : "Zonder code draait de app als demo: alles uitproberen kan, maar printen, delen en uploaden staan uit. Een account of code aanvragen: \(AppSettings.contactEmail)")
            }
        }
    }

    @State private var showQuick = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { EventPickerView(onPicked: { showQuick = true }) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "calendar").font(.system(size: 30)).foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Event kiezen").font(.title2.bold())
                                Text(store.current?.name ?? "Nog geen event gekozen")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                }

                Section {
                    NavigationLink { QuickSettingsView() } label: {
                        Label("Snelle instellingen", systemImage: "bolt.fill")
                            .font(.headline)
                    }
                } footer: {
                    Text("Event bijwerken, LED-ring koppelen en printer kiezen op één plek.")
                }

                Section {
                    Picker("Deze iPad gebruiken als", selection: $settings.deviceMode) {
                        Text("Photobooth").tag("booth")
                        Text("Deelstation").tag("station")
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Gebruik van deze iPad")
                } footer: {
                    Text(settings.isStation
                         ? "Deelstation: gasten zien alle foto's van het event en kunnen ze via de QR-code downloaden en/of printen. Wat er mag (QR, printen, aantal) stel je op de website in bij het event › Delen › Deelstation. Camera en LED-ring staan uit."
                         : "Photobooth: maakt de foto's. Kies Deelstation voor een losse iPad waarop gasten hun foto's terugvinden.")
                }

                if settings.isDemo { codeSection }

                Section("Event") {
                    if let ev = store.current {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(ev.name).font(.headline)
                                if ev.boothType == "dslr" {
                                    Text("📷 DSLR").font(.caption.bold()).padding(.horizontal, 6).padding(.vertical, 2)
                                        .background(Capsule().fill(Color.orange.opacity(0.25)))
                                }
                            }
                            Text([DateText.long(ev.eventDate), "\(ev.layout.format) · \(ev.shots) foto's"].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                            if let last = store.lastSync {
                                Text("Laatst gesynchroniseerd: \(last.formatted(date: .omitted, time: .shortened))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            if let auto = store.autoSyncText {
                                Label("Automatisch bijwerken: \(auto)", systemImage: store.autoSyncOK ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(store.autoSyncOK ? Color.green : .orange)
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
                    if store.current != nil {
                        NavigationLink { EventEditView() } label: {
                            Label("Event bewerken (gegevens, startscherm, printje)", systemImage: "square.and.pencil")
                        }
                    }
                    if let err = store.lastError {
                        Text(err).font(.footnote).foregroundStyle(.red)
                    }
                }

                if crashText != nil {
                    Section {
                        Label("De app is de vorige keer onverwacht afgesloten. Details staan bij Ontwikkelaar.", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(.orange)
                    }
                }

                Section("Apparatuur") {
                    NavigationLink { CameraSettingsView() } label: {
                        Label("Camera (witbalans, belichting, zoom)", systemImage: "camera")
                    }
                    NavigationLink { EventLEDView() } label: {
                        HStack {
                            Label("LED-ring", systemImage: "circle.dashed")
                            Spacer()
                            Text(led.state.text).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink { WiFiSettingsView() } label: {
                        HStack {
                            Label("Wifi", systemImage: "wifi")
                            Spacer()
                            Text(WiFiKeeper.shared.configured ? WiFiKeeper.shared.ssid : "Niet ingesteld").foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink { PrinterSettingsView() } label: {
                        HStack {
                            Label("Printer", systemImage: "printer")
                            Spacer()
                            Text(printer.printerName(.strip) ?? printer.printerName(.photo) ?? "Niet ingesteld").foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Online") {
                    NavigationLink { ServerSettingsView() } label: {
                        Label("Photobooth-code en server", systemImage: "network")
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

                Section {
                    let usage = uploads.localUsage()
                    HStack {
                        Label("Foto's op deze iPad", systemImage: "internaldrive")
                        Spacer()
                        Text("\(usage.megabytes) MB · \(usage.events) event(s)").foregroundStyle(.secondary)
                    }
                    Button(cleaning ? "Bezig met controleren…" : "Nu opruimen wat al online staat") {
                        cleaning = true
                        Task { _ = await uploads.cleanupArchives(); cleaning = false }
                    }
                    .disabled(cleaning)
                    if let last = uploads.lastCleanup { Text(last).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("Opslag") } footer: {
                    Text("Foto's worden 1 dag na het event automatisch van de iPad verwijderd, maar alleen als de website heeft bevestigd dat álles er staat. Op de server blijven ze bewaard tot de ingestelde termijn (standaard 60 dagen).")
                }


                if !settings.isDemo { codeSection }

                Section {
                    NavigationLink { DevGateView() } label: {
                        Label("Ontwikkelaar", systemImage: "hammer")
                    }
                } footer: { Text("Printlog, crashmeldingen en testinstellingen. Met een aparte pincode.") }

                Section {
                    Text("Tip: zet Begeleide toegang aan (Instellingen › Toegankelijkheid) zodat gasten de app niet kunnen verlaten. Foto's staan ook als back-up in de Bestanden-app onder 'Op mijn iPad › Photobooth'.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Beheer")
            .navigationDestination(isPresented: $showQuick) { QuickSettingsView() }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    BoothButton { dismiss() }
                }
            }
        }
    }
}

// MARK: - Code

@MainActor
struct ServerSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @State private var url = ""
    @State private var key = ""
    @State private var result: String?
    @State private var testing = false
    @State private var confirmRemove = false
    @State private var editing = false

    /// Ingevulde code alleen als puntjes tonen (laatste 4 tekens zichtbaar)
    private var maskedCode: String {
        let k = settings.normalizedKey
        return String(repeating: "•", count: max(0, min(k.count, 16) - 4)) + String(k.suffix(4))
    }

    var body: some View {
        Form {
            Section {
                if !settings.normalizedKey.isEmpty && !settings.isDemo && !editing {
                    HStack {
                        Text(maskedCode).font(.system(.title3, design: .monospaced))
                        Spacer()
                        Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    }
                    Button("Andere code invullen") { key = ""; editing = true }
                } else {
                    TextField("XXXX-XXXX-XXXX-XXXX-XXXX", text: $key)
                        .textInputAutocapitalization(.characters).autocorrectionDisabled()
                        .font(.system(.title3, design: .monospaced))
                    Button("Code opslaan en controleren") { Task { await save(); if !settings.isDemo { editing = false } } }
                        .disabled(testing || key.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if testing { ProgressView() }
                if let result { Text(result) }
            } header: { Text("Photobooth-code") } footer: {
                Text("Elke photobooth heeft een eigen code; maak hem aan op de website bij Apparaten. Een code werkt op één apparaat tegelijk. Nog geen account of code? Mail naar \(AppSettings.contactEmail).")
            }

            Section {
                HStack {
                    Text("Status")
                    Spacer()
                    Text(settings.isDemo ? "Demo (printen en delen uit)" : "Actief").foregroundStyle(settings.isDemo ? .orange : .green)
                }
                if settings.codeRejected, !settings.codeMessage.isEmpty {
                    Text(settings.codeMessage).foregroundStyle(.orange)
                }
            }

            if settings.isDemo {
                DemoOwnSection()
            }

            if !settings.normalizedKey.isEmpty {
                Section {
                    Button("Code verwijderen van deze iPad", role: .destructive) { confirmRemove = true }
                } footer: {
                    Text("Haal de code hier weg voordat je hem op een ander apparaat gebruikt. Deze iPad gaat dan naar de demostand.")
                }
            }

            Section {
                DisclosureGroup("Geavanceerd: server-adres") {
                    TextField("https://www.eventvrienden.nl/Photobooth", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                }
            }
        }
        .navigationTitle("Code")
        .onAppear {
            url = settings.serverURL
            key = settings.isDemo ? settings.deviceKey : ""
        }
        .confirmationDialog("Code verwijderen van deze iPad?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Verwijderen", role: .destructive) { Task { await remove() } }
        } message: {
            Text("De code wordt vrijgegeven, zodat je hem op een ander apparaat kunt invullen. Foto's die nog niet online staan, worden eerst geüpload als dat lukt.")
        }
    }

    private func save() async {
        let k = key.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        // Alleen een versleuteld (https) adres: de code gaat bij elk verzoek mee
        let newURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: newURL), u.scheme?.lowercased() == "https", u.host != nil else {
            result = "❌ Het server-adres moet met https:// beginnen."
            return
        }
        if newURL != settings.serverURL && k.isEmpty {
            // Ander adres: de bestaande code nooit automatisch naar een nieuwe server sturen
            result = "Vul de code opnieuw in om het nieuwe server-adres te gebruiken."
            return
        }
        settings.serverURL = newURL
        // Hoofdletters alleen voor de nieuwe codes (met streepjes); oude lange sleutels ongewijzigd
        settings.deviceKey = k.contains("-") ? k : key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let api = APIClient(settings: settings) else {
            result = "Vul de volledige code in."
            return
        }
        testing = true
        defer { testing = false }
        do {
            let name = try await api.ping()
            settings.codeRejected = false
            settings.codeMessage = ""
            result = "✅ Actief als \"\(name)\". Kies nu een event."
        } catch {
            result = "❌ \(error.localizedDescription)"
        }
    }

    private func remove() async {
        if let api = APIClient(settings: settings) {
            try? await api.releaseCode()
        }
        settings.deviceKey = ""
        settings.codeRejected = false
        settings.codeMessage = ""
        key = ""
        result = "Code verwijderd. Deze iPad staat nu in de demostand."
        PrintLog.shared.add("code", "code verwijderd van deze iPad")
    }
}

// MARK: - Event kiezen

@MainActor
struct EventPickerView: View {
    /// Wordt aangeroepen nadat een event gekozen en geladen is (bijv. om Snelle instellingen te openen)
    var onPicked: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @State private var events: [EventSummary] = []
    @State private var loading = true
    @State private var error: String?
    @State private var search = ""
    @AppStorage("eventSort") private var sort = "eerstvolgend"
    @AppStorage("eventShowPast") private var showPast = false
    @State private var duplicating: EventSummary?
    @State private var copyName = ""
    @State private var info: String?

    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func date(_ e: EventSummary) -> Date? { e.eventDate.flatMap { Self.iso.date(from: $0) } }
    private func endDate(_ e: EventSummary) -> Date? { e.eventEndDate.flatMap { Self.iso.date(from: $0) } }

    private func dayDiff(_ d: Date) -> Int? {
        let cal = Calendar.current
        return cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: cal.startOfDay(for: d)).day
    }

    /// Dagen tot het event (0 = vandaag of nu bezig bij meerdaags, negatief = helemaal geweest)
    private func days(_ e: EventSummary) -> Int? {
        guard let d = date(e), let start = dayDiff(d) else { return nil }
        if start < 0, let end = endDate(e).flatMap(dayDiff) { return end >= 0 ? 0 : end }
        return start
    }

    /// Meerdaags event dat vandaag bezig is (niet de eerste dag)
    private func busy(_ e: EventSummary) -> Bool {
        guard let d = date(e), let s = dayDiff(d), s < 0, let end = endDate(e).flatMap(dayDiff) else { return false }
        return end >= 0
    }

    private var filtered: [EventSummary] {
        let words = search.lowercased().split(separator: " ").map(String.init)
        let list = events.filter { e in
            if !showPast, let d = days(e), d < -3 { return false }
            guard !words.isEmpty else { return true }
            let hay = [e.name, e.clientName ?? "", e.location ?? "", DateText.long(e.eventDate), e.eventDate ?? "", e.eventEndDate ?? "", shortDate(e)]
                .joined(separator: " ").lowercased()
            return words.allSatisfy { hay.contains($0) }
        }
        switch sort {
        case "naam":
            return list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case "nieuwste":
            return list.sorted { (date($0) ?? .distantPast) > (date($1) ?? .distantPast) }
        default:
            // Eerst wat nog komt (eerstvolgende bovenaan), dan zonder datum, dan wat geweest is (recentste eerst)
            func group(_ e: EventSummary) -> Int { guard let d = days(e) else { return 1 }; return d >= 0 ? 0 : 2 }
            return list.sorted { a, b in
                let ga = group(a), gb = group(b)
                if ga != gb { return ga < gb }
                let da = date(a) ?? .distantPast, db = date(b) ?? .distantPast
                return ga == 0 ? da < db : da > db
            }
        }
    }

    private func shortDate(_ e: EventSummary) -> String {
        guard let d = date(e) else { return "" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "nl_NL")
        f.dateFormat = "EEE d-MM-yyyy"
        if let end = endDate(e), end > d {
            return f.string(from: d) + " t/m " + f.string(from: end)
        }
        return f.string(from: d)
    }

    private func whenText(_ e: EventSummary) -> String? {
        guard let d = days(e) else { return nil }
        if busy(e) { return "nu bezig" }
        switch d {
        case 0: return "vandaag"
        case 1: return "morgen"
        case 2...60: return "over \(d) dagen"
        case ..<0: return "geweest"
        default: return nil
        }
    }

    var body: some View {
        List {
            Section {
                Picker("Sorteren", selection: $sort) {
                    Text("Eerstvolgende bovenaan").tag("eerstvolgend")
                    Text("Datum: laatste eerst").tag("nieuwste")
                    Text("Naam A–Z").tag("naam")
                }
                Toggle("Ook voorbije events tonen", isOn: $showPast)
                    .onChange(of: showPast) { _, _ in Task { await load() } }
            }
            if loading { ProgressView() }
            if let error { Text(error).foregroundStyle(.red) }
            if let info { Text(info).foregroundStyle(.green) }
            ForEach(filtered) { ev in
                Button {
                    Task {
                        await store.sync(id: ev.id, settings: settings)
                        if store.current?.id == ev.id {
                            dismiss()
                            if let onPicked {
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                onPicked()
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 14) {
                        VStack(spacing: 0) {
                            if let d = date(ev) {
                                Text(d.formatted(.dateTime.day())).font(.title2.bold())
                                Text(d.formatted(.dateTime.month(.abbreviated).locale(Locale(identifier: "nl_NL")))).font(.caption).textCase(.uppercase)
                            } else {
                                Image(systemName: "calendar.badge.questionmark").font(.title2)
                            }
                        }
                        .frame(width: 54)
                        .foregroundStyle((days(ev) ?? 0) < 0 ? .secondary : .primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(ev.name).font(.headline)
                            Text([shortDate(ev), ev.location ?? "", ev.clientName ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if let w = whenText(ev) {
                            Text(w).font(.caption.bold())
                                .foregroundStyle((days(ev) ?? 99) <= 7 && (days(ev) ?? -1) >= 0 ? Color.green : .secondary)
                        }
                        if store.current?.id == ev.id {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        } else if store.isCached(ev.id) {
                            Image(systemName: "arrow.down.circle.fill").foregroundStyle(.secondary)
                                .accessibilityLabel("Staat op de iPad (ook offline te openen)")
                        }
                    }
                }
                .disabled(store.syncing)
                .swipeActions(edge: .trailing) {
                    Button { startDuplicate(ev) } label: { Label("Dupliceren", systemImage: "plus.square.on.square") }.tint(.blue)
                }
                .contextMenu {
                    Button { startDuplicate(ev) } label: { Label("Dupliceren (alle instellingen)", systemImage: "plus.square.on.square") }
                }
            }
            if !loading && filtered.isEmpty && error == nil {
                Text(search.isEmpty ? "Geen events gevonden." : "Niets gevonden voor \"\(search)\".").foregroundStyle(.secondary)
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Zoek op naam, klant, locatie of datum")
        .overlay { if store.syncing { ProgressView("Downloaden…").padding().background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)) } }
        .navigationTitle("Event kiezen")
        .task { await load() }
        .refreshable { await load() }
        .alert("Event dupliceren", isPresented: Binding(get: { duplicating != nil }, set: { if !$0 { duplicating = nil } })) {
            TextField("Naam van de kopie", text: $copyName)
            Button("Dupliceren") { Task { await duplicate() } }
            Button("Annuleren", role: .cancel) { duplicating = nil }
        } message: {
            Text("Alle instellingen, de printlayout, het startscherm, de LED-ring en alle bestanden gaan mee. De datum vul je daarna in bij Event bewerken (of op de website).")
        }
    }

    private func startDuplicate(_ ev: EventSummary) {
        copyName = "Kopie van \(ev.name)"
        duplicating = ev
    }

    private func duplicate() async {
        guard let src = duplicating, let api = APIClient(settings: settings) else { return }
        duplicating = nil
        do {
            _ = try await api.duplicateEvent(id: src.id, name: copyName, date: nil)
            await load()
            info = "Kopie \"\(copyName)\" gemaakt (zonder datum). Tik erop om hem te kiezen."
            search = ""
        } catch {
            self.error = "Dupliceren mislukt: \(error.localizedDescription)"
        }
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
            events = try await api.events(all: showPast)
            error = events.isEmpty ? "Geen events gevonden op de website." : nil
            if !showPast { store.saveEventList(events) }
        } catch {
            // Geen internet: de events die op deze iPad staan
            let cached = store.cachedEventList()
            if cached.isEmpty {
                self.error = error.localizedDescription
            } else {
                events = cached
                self.error = nil
                info = "Geen internet: dit zijn de events die op deze iPad staan."
            }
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

/// Grote, opvallende knop terug naar de photobooth (rechtsboven in het beheer)
struct BoothButton: View {
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            // Geen Label: in de bovenbalk maakt iOS 26+ daar alleen een icoontje van. Zo blijft de tekst staan.
            HStack(spacing: 8) {
                Image(systemName: "camera.fill")
                Text("Naar photobooth")
            }
            .font(.headline)
            .padding(.horizontal, 6)
            .fixedSize()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .tint(.green)
    }
}
