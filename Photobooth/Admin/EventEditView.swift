import AVFoundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Het huidige event aanpassen op de iPad: gegevens, startscherm, printontwerp, opnames en printen.
/// Bestanden kunnen uit Foto's of uit Bestanden komen (bijv. via AirDrop naar de iPad gestuurd).
@MainActor
struct EventEditView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore

    @State private var name = ""
    @State private var hasDate = false
    @State private var date = Date()
    @State private var multiDay = false
    @State private var cButton = Color.pink
    @State private var cButtonAuto = true
    @State private var cButtonText = Color.white
    @State private var cHighlight = Color.pink
    @State private var cHighlightAuto = true
    @State private var cText = Color.white
    @State private var cBackground = Color.black
    @State private var endDate = Date()
    @State private var location = ""
    @State private var client = ""
    @State private var title = ""
    @State private var buttonText = ""
    @State private var loaded = false

    @State private var busy: String?
    @State private var message: String?
    @State private var isError = false

    @State private var photoItem: PhotosPickerItem?
    @State private var pickFor: MediaPrep.Purpose?
    @State private var showFiles = false
    @State private var removeTexts = true

    var body: some View {
        Group {
            if let ev = store.current { form(ev) } else {
                ContentUnavailableView("Geen event gekozen", systemImage: "calendar",
                                       description: Text("Kies eerst een event in het beheermenu."))
            }
        }
        .navigationTitle("Event bewerken")
        .onAppear(perform: fill)
        .onChange(of: store.current?.id) { _, _ in loaded = false; fill() }
        .onChange(of: photoItem) { _, item in
            guard let item, let purpose = pickFor else { return }
            photoItem = nil
            Task { await upload(purpose) { try await MediaPrep.fromPhotos(item, purpose: purpose) } }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: pickFor == .start ? [.image, .movie] : [.image],
                      allowsMultipleSelection: false) { result in
            guard let purpose = pickFor, case let .success(urls) = result, let url = urls.first else { return }
            Task { await upload(purpose) { try await MediaPrep.fromFile(url, purpose: purpose) } }
        }
        .overlay {
            if let busy {
                ProgressView(busy).padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .disabled(busy != nil)
    }

    // MARK: Formulier

    @ViewBuilder
    private func form(_ ev: EventConfig) -> some View {
        Form {
            if let message {
                Section {
                    Label(message, systemImage: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(isError ? .orange : .green)
                }
            }

            Section("Gegevens") {
                TextField("Naam van het event", text: $name)
                Toggle("Datum", isOn: $hasDate.animation())
                if hasDate {
                    DatePicker(multiDay ? "Eerste dag" : "Datum", selection: $date, displayedComponents: .date)
                        .environment(\.locale, Locale(identifier: "nl_NL"))
                    Toggle("Meerdaags event", isOn: $multiDay.animation())
                    if multiDay {
                        DatePicker("Tot en met", selection: $endDate,
                                   in: Calendar.current.date(byAdding: .day, value: 1, to: date)!..., displayedComponents: .date)
                            .environment(\.locale, Locale(identifier: "nl_NL"))
                    }
                }
                TextField("Locatie", text: $location)
                TextField("Naam klant", text: $client)
                Button("Gegevens opslaan") { Task { await saveInfo() } }
                    .bold()
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Section {
                HStack {
                    Text("Nu")
                    Spacer()
                    Text(startDescription(ev)).foregroundStyle(.secondary)
                }
                pickButtons(.start)
                Toggle("Titel en startknop tonen", isOn: Binding(
                    get: { ev.settings.start.showOverlay ?? false },
                    set: { v in Task { await save(["start": ["show_overlay": v]]) } }))
                if ev.settings.start.showOverlay ?? false {
                    TextField("Titel", text: $title)
                    TextField("Tekst op de knop", text: $buttonText)
                    Button("Teksten opslaan") { Task { await save(["start": ["title": title, "button_text": buttonText]]) } }
                }
            } header: { Text("Startscherm") } footer: {
                Text("Kies een afbeelding of een video (mp4 of video uit Foto's; wordt automatisch omgezet). Zit de 'klik hier'-tekst al in je video, zet dan 'Titel en startknop tonen' uit.")
            }

            Section {
                if let preview = printPreview(ev) {
                    HStack {
                        Spacer()
                        Image(uiImage: preview).resizable().scaledToFit()
                            .frame(maxHeight: 320)
                            .shadow(radius: 4)
                        Spacer()
                    }
                    Text("\(ev.layout.format)\(ev.layout.orientation == "landscape" ? " liggend" : "") · \(ev.shots) foto's")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Toggle("Teksten van de oude layout weghalen", isOn: $removeTexts)
                pickButtons(.print)
            } header: { Text("Printontwerp") } footer: {
                Text("Upload je complete printje (liefst PNG met doorzichtige vakken voor de foto's). Het formaat (2x6, 2x2x6 of 4x6) en de fotovakken worden automatisch herkend, net als 'Printje importeren' op de website.")
            }

            Section {
                HStack {
                    Spacer()
                    if let qr = QRCode.image(for: "https://www.eventvrienden.nl/Photobooth/s/voorbeeld-qr-code-0000000000", size: 400,
                                             logo: store.image(asset: ev.qrLogoAsset), logoFraction: ev.qrLogoFraction) {
                        Image(uiImage: qr).interpolation(.none).resizable().frame(width: 180, height: 180)
                            .padding(10).background(RoundedRectangle(cornerRadius: 12).fill(.white))
                    }
                    Spacer()
                }
                pickButtons(.qrlogo)
                if ev.qrLogoAsset != nil {
                    Stepper("Grootte logo: \(Int((ev.qrLogoFraction * 100).rounded()))%",
                            value: Binding(get: { Int((ev.qrLogoFraction * 100).rounded()) },
                                           set: { v in Task { await save(["qr_logo_size": v]) } }),
                            in: 14...30, step: 2)
                }
                if ev.qrLogoAsset != nil {
                    Button("Logo uit de QR-code halen", role: .destructive) {
                        Task { await save(["qr_logo_asset": NSNull()], done: "QR-code is weer zonder logo.") }
                    }
                }
            } header: { Text("Logo in de QR-code") } footer: {
                Text("Een logo in het midden van de QR-code op het resultaatscherm (gaat mee met het layout-sjabloon). Uitsnijden van een stuk uit een afbeelding kan op de website bij Branding. Het best: een vierkant logo als PNG. De code krijgt automatisch extra foutcorrectie, zodat hij gewoon blijft scannen. Test hem even met je telefoon.")
            }

            Section {
                Toggle("Knoppen in de hoofdkleur", isOn: $cButtonAuto)
                if !cButtonAuto { ColorPicker("Knoppen", selection: $cButton, supportsOpacity: false) }
                ColorPicker("Tekst op de knoppen", selection: $cButtonText, supportsOpacity: false)
                Toggle("Aftellen in de hoofdkleur", isOn: $cHighlightAuto)
                if !cHighlightAuto { ColorPicker("Aftellen en opname", selection: $cHighlight, supportsOpacity: false) }
                ColorPicker("Tekst op de schermen", selection: $cText, supportsOpacity: false)
                ColorPicker("Achtergrond resultaatscherm", selection: $cBackground, supportsOpacity: false)
                HStack(spacing: 14) {
                    Text("Print")
                        .font(.headline).foregroundStyle(cButtonText)
                        .padding(.horizontal, 22).padding(.vertical, 10)
                        .background(Capsule().fill(cButtonAuto ? Color(hex: ev.branding.primary) : cButton))
                    Circle().stroke(cHighlightAuto ? Color(hex: ev.branding.primary) : cHighlight, lineWidth: 5)
                        .frame(width: 40, height: 40)
                        .overlay(Text("3").bold().foregroundStyle(cHighlightAuto ? Color(hex: ev.branding.primary) : cHighlight))
                    Text("Wat een plaatje!").foregroundStyle(cText)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 12).fill(cBackground))
                Button("Kleuren opslaan") {
                    Task {
                        await save(["colors": [
                            "button": cButtonAuto ? NSNull() : PreviewEditor.hex(cButton) as Any,
                            "button_text": PreviewEditor.hex(cButtonText),
                            "highlight": cHighlightAuto ? NSNull() : PreviewEditor.hex(cHighlight) as Any,
                            "text": PreviewEditor.hex(cText),
                            "background": PreviewEditor.hex(cBackground),
                        ]], done: "Kleuren opgeslagen.")
                    }
                }
            } header: { Text("Kleuren op de iPad") } footer: {
                Text("Kleuren van de knoppen en schermen van de fotobooth. Een kleur precies uit je printlayout halen (pipet) kan op de website bij Branding.")
            }

            Section("Soorten opnames") {
                let m = ev.settings.modes ?? ModeSettings()
                modeToggle("Foto's (printbaar)", m.photo, key: "photo")
                modeToggle("GIF", m.gif, key: "gif")
                modeToggle("Boomerang", m.boomerang, key: "boomerang")
                modeToggle("Video", m.video, key: "video")
            }

            Section("Printen") {
                Toggle("Printen aan", isOn: Binding(
                    get: { ev.settings.print.enabled },
                    set: { v in Task { await save(["print": ["enabled": v]]) } }))
                Stepper(ev.settings.print.maxPrintsEvent == 0 ? "Maximum prints: onbeperkt" : "Maximum prints: \(ev.settings.print.maxPrintsEvent)",
                        value: Binding(get: { ev.settings.print.maxPrintsEvent },
                                       set: { v in Task { await save(["print": ["max_prints_event": max(0, v)]]) } }),
                        in: 0...2000, step: 25)
            }
        }
    }

    private func modeToggle(_ label: String, _ on: Bool, key: String) -> some View {
        Toggle(label, isOn: Binding(get: { on }, set: { v in Task { await save(["modes": [key: v]]) } }))
    }

    @ViewBuilder
    private func pickButtons(_ purpose: MediaPrep.Purpose) -> some View {
        HStack(spacing: 12) {
            PhotosPicker(selection: Binding(get: { photoItem }, set: { pickFor = purpose; photoItem = $0 }),
                         matching: purpose == .start ? .any(of: [.images, .videos]) : .images) {
                Label("Uit Foto's", systemImage: "photo.on.rectangle")
            }
            .buttonStyle(.bordered)
            Button {
                pickFor = purpose
                showFiles = true
            } label: { Label("Uit Bestanden", systemImage: "folder") }
                .buttonStyle(.bordered)
        }
    }

    private func startDescription(_ ev: EventConfig) -> String {
        guard let id = ev.settings.start.backgroundAsset, let a = ev.assets.first(where: { $0.id == id }) else { return "Alleen een kleur" }
        return a.isVideo ? "Eigen video" : "Eigen afbeelding"
    }

    private func printPreview(_ ev: EventConfig) -> UIImage? {
        let r = StripRenderer(layout: ev.layout,
                              background: store.image(asset: ev.layout.backgroundAsset),
                              overlay: store.image(asset: ev.layout.overlayAsset),
                              fontNames: [:], eventName: ev.name, eventDate: ev.eventDate)
        return r.renderDesign(photos: [])
    }

    // MARK: Opslaan

    private static let iso: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private func fill() {
        guard !loaded, let ev = store.current else { return }
        loaded = true
        name = ev.name
        location = ev.location ?? ""
        client = ev.clientName ?? ""
        title = ev.settings.start.title
        let c = ev.settings.colors
        cButtonAuto = c?.button == nil
        cButton = Color(hex: c?.button ?? ev.branding.primary)
        cButtonText = Color(hex: c?.buttonText ?? "#ffffff")
        cHighlightAuto = c?.highlight == nil
        cHighlight = Color(hex: c?.highlight ?? ev.branding.primary)
        cText = Color(hex: c?.text ?? "#ffffff")
        cBackground = Color(hex: c?.background ?? "#000000")
        buttonText = ev.settings.start.buttonText
        if let d = ev.eventDate, let parsed = Self.iso.date(from: d) {
            hasDate = true
            date = parsed
        } else {
            hasDate = false
        }
        if let e = ev.eventEndDate, let parsed = Self.iso.date(from: e) {
            multiDay = true
            endDate = parsed
        } else {
            multiDay = false
            endDate = Calendar.current.date(byAdding: .day, value: 1, to: date) ?? date
        }
    }

    private func saveInfo() async {
        await save(["name": name.trimmingCharacters(in: .whitespaces),
                    "event_date": hasDate ? Self.iso.string(from: date) : "",
                    "event_end_date": hasDate && multiDay && endDate > date ? Self.iso.string(from: endDate) : "",
                    "location": location, "client_name": client],
                   done: "Gegevens opgeslagen.")
    }

    private func save(_ fields: [String: Any], done: String? = nil) async {
        guard let ev = store.current, let api = APIClient(settings: settings) else { return show("Geen verbinding met de website ingesteld.", error: true) }
        busy = "Opslaan…"
        defer { busy = nil }
        do {
            try await api.updateEvent(id: ev.id, fields)
            await store.sync(id: ev.id, settings: settings)
            if let err = store.lastError, err.hasPrefix("Synchroniseren mislukt") {
                // Wel op de website bewaard, maar de iPad kon het niet ophalen: dat moet zichtbaar zijn
                show("Opgeslagen op de website, maar deze iPad kon het niet ophalen: \(err)", error: true)
            } else if let done { show(done) } else { message = nil }
        } catch {
            show("Niet opgeslagen: \(error.localizedDescription)", error: true)
        }
    }

    private func upload(_ purpose: MediaPrep.Purpose, prepare: () async throws -> MediaPrep.Prepared) async {
        guard let ev = store.current, let api = APIClient(settings: settings) else { return show("Geen verbinding met de website ingesteld.", error: true) }
        busy = "Bestand voorbereiden…"
        defer { busy = nil }
        do {
            let file = try await prepare()
            defer { try? FileManager.default.removeItem(at: file.url) }
            busy = "Uploaden…"
            var fields: [String: String] = [:]
            if purpose == .print { fields["remove_texts"] = removeTexts ? "1" : "0" }
            let msg = try await api.uploadEventMedia(id: ev.id, purpose: purpose.rawValue, file: file.url, mime: file.mime, fields: fields)
            busy = "Bijwerken…"
            await store.sync(id: ev.id, settings: settings)
            show(msg)
        } catch {
            show("Uploaden mislukt: \(error.localizedDescription)", error: true)
        }
    }

    private func show(_ text: String, error: Bool = false) {
        message = text
        isError = error
    }
}

// MARK: - Bestanden klaarmaken voor upload

enum MediaPrep {
    enum Purpose: String { case start, print, qrlogo }

    struct Prepared {
        let url: URL
        let mime: String
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Video uit Foto's als bestand
    struct Movie: Transferable {
        let url: URL
        static var transferRepresentation: some TransferRepresentation {
            FileRepresentation(contentType: .movie) { m in SentTransferredFile(m.url) } importing: { received in
                let dest = tempURL(ext: received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)
                try FileManager.default.copyItem(at: received.file, to: dest)
                return Movie(url: dest)
            }
        }
    }

    static func tempURL(ext: String) -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("pb-\(UUID().uuidString).\(ext)")
    }

    static func fromPhotos(_ item: PhotosPickerItem, purpose: Purpose) async throws -> Prepared {
        if item.supportedContentTypes.contains(where: { $0.conforms(to: .movie) }) {
            guard purpose == .start else { throw Failure(message: "Een printontwerp moet een afbeelding zijn.") }
            guard let movie = try await item.loadTransferable(type: Movie.self) else { throw Failure(message: "Video kon niet geladen worden.") }
            defer { try? FileManager.default.removeItem(at: movie.url) }
            return try await video(movie.url)
        }
        guard let data = try await item.loadTransferable(type: Data.self) else { throw Failure(message: "Afbeelding kon niet geladen worden.") }
        let type = item.supportedContentTypes.first
        return try image(data: data, type: type, purpose: purpose)
    }

    static func fromFile(_ url: URL, purpose: Purpose) async throws -> Prepared {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let type = UTType(filenameExtension: url.pathExtension.lowercased())
        if let type, type.conforms(to: .movie) {
            guard purpose == .start else { throw Failure(message: "Een printontwerp moet een afbeelding zijn.") }
            let tmp = tempURL(ext: url.pathExtension.lowercased())
            try FileManager.default.copyItem(at: url, to: tmp)
            defer { try? FileManager.default.removeItem(at: tmp) }
            return try await video(tmp)
        }
        let data = try Data(contentsOf: url)
        return try image(data: data, type: type, purpose: purpose)
    }

    /// PNG, JPEG en WebP gaan ongewijzigd (volle kwaliteit, doorzichtigheid blijft). HEIC e.d. worden omgezet.
    static func image(data: Data, type: UTType?, purpose: Purpose) throws -> Prepared {
        let direct: [(UTType, String, String)] = [(.png, "png", "image/png"), (.jpeg, "jpg", "image/jpeg"), (.webP, "webp", "image/webp")]
        if let type, let match = direct.first(where: { type.conforms(to: $0.0) }) {
            let url = tempURL(ext: match.1)
            try data.write(to: url)
            return Prepared(url: url, mime: match.2)
        }
        guard let img = UIImage(data: data) else { throw Failure(message: "Dit bestand is geen bruikbare afbeelding.") }
        // Printontwerp: PNG (houdt doorzichtigheid). Startscherm: JPEG (kleiner).
        if purpose != .start, let png = img.pngData() {
            let url = tempURL(ext: "png")
            try png.write(to: url)
            return Prepared(url: url, mime: "image/png")
        }
        guard let jpg = img.jpegData(compressionQuality: 0.9) else { throw Failure(message: "Omzetten mislukt.") }
        let url = tempURL(ext: "jpg")
        try jpg.write(to: url)
        return Prepared(url: url, mime: "image/jpeg")
    }

    /// Video omzetten naar mp4 (H.264, max. 1080p) zodat de website en de app hem kunnen afspelen.
    static func video(_ src: URL) async throws -> Prepared {
        let asset = AVURLAsset(url: src)
        guard let ex = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1920x1080) else {
            throw Failure(message: "Video kan niet omgezet worden.")
        }
        let out = tempURL(ext: "mp4")
        ex.outputURL = out
        ex.outputFileType = .mp4
        ex.shouldOptimizeForNetworkUse = true
        await ex.export()
        guard ex.status == .completed else {
            throw Failure(message: "Video omzetten mislukt: \(ex.error?.localizedDescription ?? "onbekende fout")")
        }
        return Prepared(url: out, mime: "video/mp4")
    }
}
