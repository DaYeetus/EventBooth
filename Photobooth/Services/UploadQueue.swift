import Combine
import Foundation
import Network
import UIKit

/// Bewaart elke sessie lokaal en uploadt op de achtergrond zodra er internet is.
/// Er gaat dus niets verloren als de wifi op locatie wegvalt.
@MainActor
final class UploadQueue: ObservableObject {
    struct Item: Codable {
        let eventId: Int
        let token: String
        let takenAt: Date
        var printCount: Int
        let photoCount: Int
        var kind: String? = nil       // gif / boomerang / video (leeg = foto)
        var mediaExt: String? = nil   // gif of mp4
        var deleted: Bool? = nil      // gast wil de foto niet bewaren: van de server verwijderen
    }

    @Published private(set) var pendingCount = 0
    @Published private(set) var lastError: String?
    @Published private(set) var online = true

    private let settings: AppSettings
    private let fm = FileManager.default
    private var running = false
    private var retryDelay: Double = 5
    private let monitor = NWPathMonitor()

    init(settings: AppSettings) {
        self.settings = settings
        monitor.pathUpdateHandler = { [weak self] path in
            Task { @MainActor in
                self?.online = path.status == .satisfied
                if path.status == .satisfied { self?.kick() }
            }
        }
        monitor.start(queue: DispatchQueue(label: "photobooth.network"))
        refreshCount()
    }

    /// Wachtrij-map (wordt na een geslaagde upload geleegd)
    private var queueDir: URL {
        let d = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("UploadQueue", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Archief in de map Documenten: via de Bestanden-app of Finder te kopiëren als back-up.
    private func archiveDir(eventId: Int, eventName: String) -> URL {
        let safe = eventName.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: "-")
        let d = fm.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("\(eventId)-\(safe)", isDirectory: true)
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// Sla een sessie op (archief + wachtrij) en start de upload.
    func add(eventId: Int, eventName: String, eventDate: String? = nil, token: String, takenAt: Date, printCount: Int, strip: Data, photos: [Data]) {
        let dir = queueDir.appendingPathComponent(token, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? strip.write(to: dir.appendingPathComponent("strip.jpg"))
        for (i, p) in photos.enumerated() {
            try? p.write(to: dir.appendingPathComponent("photo_\(i + 1).jpg"))
        }
        let item = Item(eventId: eventId, token: token, takenAt: takenAt, printCount: printCount, photoCount: photos.count)
        if let meta = try? JSONEncoder().encode(item) {
            try? meta.write(to: dir.appendingPathComponent("meta.json"))
        }

        // Archiefkopie (tijdelijk: wordt na het event opgeruimd als alles op de server staat)
        let stamp = Self.stampFormatter.string(from: takenAt)
        let archive = archiveDir(eventId: eventId, eventName: eventName)
        remember(token: token, eventId: eventId, eventDate: eventDate, in: archive)
        try? strip.write(to: archive.appendingPathComponent("\(stamp)-print.jpg"))
        for (i, p) in photos.enumerated() {
            try? p.write(to: archive.appendingPathComponent("\(stamp)-\(i + 1).jpg"))
        }

        refreshCount()
        kick()
    }

    /// GIF, boomerang of video bewaren (archief + wachtrij) en uploaden
    func addMotion(eventId: Int, eventName: String, eventDate: String? = nil, token: String, takenAt: Date, kind: String, media: Data, ext: String, poster: Data) {
        let dir = queueDir.appendingPathComponent(token, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? media.write(to: dir.appendingPathComponent("media.\(ext)"))
        try? poster.write(to: dir.appendingPathComponent("poster.jpg"))
        let item = Item(eventId: eventId, token: token, takenAt: takenAt, printCount: 0, photoCount: 0, kind: kind, mediaExt: ext)
        if let meta = try? JSONEncoder().encode(item) {
            try? meta.write(to: dir.appendingPathComponent("meta.json"))
        }
        let stamp = Self.stampFormatter.string(from: takenAt)
        let archive = archiveDir(eventId: eventId, eventName: eventName)
        remember(token: token, eventId: eventId, eventDate: eventDate, in: archive)
        try? media.write(to: archive.appendingPathComponent("\(stamp)-\(kind).\(ext)"))
        refreshCount()
        kick()
    }

    /// Aantal prints van een sessie bijwerken (gast drukte later op Print).
    /// Staat de sessie nog in de wachtrij, dan gaat het mee; anders volgt een kleine extra upload.
    func updatePrintCount(eventId: Int, token: String, takenAt: Date, printCount: Int) {
        let dir = queueDir.appendingPathComponent(token, isDirectory: true)
        let metaURL = dir.appendingPathComponent("meta.json")
        var item = (try? Data(contentsOf: metaURL)).flatMap { try? JSONDecoder().decode(Item.self, from: $0) }
            ?? Item(eventId: eventId, token: token, takenAt: takenAt, printCount: printCount, photoCount: 0)
        item.printCount = printCount
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let meta = try? JSONEncoder().encode(item) { try? meta.write(to: metaURL) }
        refreshCount()
        kick()
    }

    /// Gast wil de foto niet digitaal bewaren: overal weghalen (wachtrij, archief op de iPad en de server).
    func delete(eventId: Int, eventName: String, token: String, takenAt: Date) {
        let dir = queueDir.appendingPathComponent(token, isDirectory: true)
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var item = Item(eventId: eventId, token: token, takenAt: takenAt, printCount: 0, photoCount: 0)
        item.deleted = true
        if let meta = try? JSONEncoder().encode(item) {
            try? meta.write(to: dir.appendingPathComponent("meta.json"))
        }
        // Archiefkopie op de iPad weghalen
        let stamp = Self.stampFormatter.string(from: takenAt)
        let archive = archiveDir(eventId: eventId, eventName: eventName)
        for f in (try? fm.contentsOfDirectory(atPath: archive.path)) ?? [] where f.hasPrefix(stamp + "-") {
            try? fm.removeItem(at: archive.appendingPathComponent(f))
        }
        PrintLog.shared.add("booth", "sessie \(token.prefix(6)) verwijderd op verzoek van de gast")
        refreshCount()
        kick()
    }

    // MARK: Opruimen op de iPad

    /// Gegevens per eventmap in het archief: welke sessies erin staan en wanneer het event was
    private struct ArchiveInfo: Codable {
        var eventId: Int
        var eventDate: String?
        var tokens: [String]
    }

    private func remember(token: String, eventId: Int, eventDate: String?, in dir: URL) {
        let url = dir.appendingPathComponent(".sessies.json")
        var info = (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(ArchiveInfo.self, from: $0) }
            ?? ArchiveInfo(eventId: eventId, eventDate: eventDate, tokens: [])
        if let eventDate { info.eventDate = eventDate }
        if !info.tokens.contains(token) { info.tokens.append(token) }
        if let data = try? JSONEncoder().encode(info) { try? data.write(to: url) }
    }

    private var cleanupTask: Task<Void, Never>?

    /// Elke 6 uur (en bij het opstarten) kijken of er oude foto's van de iPad af kunnen.
    func startCleanup() {
        guard cleanupTask == nil else { return }
        cleanupTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)      // eerst rustig opstarten
            while !Task.isCancelled {
                await self?.cleanupArchives()
                try? await Task.sleep(nanoseconds: 6 * 3600 * 1_000_000_000)
            }
        }
    }

    /// Foto's van een event worden van de iPad verwijderd als:
    ///  1. het event langer dan een dag geleden is,
    ///  2. er voor dat event niets meer in de uploadwachtrij staat, en
    ///  3. de server bevestigt dat álle sessies er echt (met bestand) staan.
    /// Twijfel = niet verwijderen.
    @discardableResult
    func cleanupArchives(force: Bool = false) async -> String {
        let log = PrintLog.shared
        guard let api = APIClient(settings: settings) else { return "Geen server ingesteld." }
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dirs = (try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey])) ?? []
        let pendingEvents = Set(pendingItems().map { $0.1.eventId })
        var removed = 0, kept = 0
        var freed: Int64 = 0
        for dir in dirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let eventId = Int(dir.lastPathComponent.split(separator: "-").first ?? "") else { continue }
            let infoURL = dir.appendingPathComponent(".sessies.json")
            let info = (try? Data(contentsOf: infoURL)).flatMap { try? JSONDecoder().decode(ArchiveInfo.self, from: $0) }
            let files = ((try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey])) ?? [])
                .filter { !$0.lastPathComponent.hasPrefix(".") }

            // 1. Wanneer mag het weg? Eventdatum + 1 dag (12:00), anders laatste foto + 1 dag
            let lastFile = files.compactMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }.max() ?? Date()
            var base = Calendar.current.startOfDay(for: lastFile)
            if let d = info?.eventDate, let parsed = Self.dayFormatter.date(from: d) { base = max(base, parsed) }
            let deadline = base.addingTimeInterval(36 * 3600)
            guard force || Date() >= deadline else { kept += 1; continue }

            // 2. Nog iets in de wachtrij voor dit event? Dan niet.
            guard !pendingEvents.contains(eventId) else {
                log.add("opruimen", "\(dir.lastPathComponent): nog niet alles geüpload, blijft staan")
                kept += 1; continue
            }

            // 3. Server laten bevestigen
            let localCount = files.filter { $0.lastPathComponent.hasSuffix("-print.jpg") || ["gif", "mp4"].contains($0.pathExtension) }.count
            do {
                let r = try await api.verifySessions(eventId: eventId, tokens: info?.tokens ?? [])
                let ok: Bool
                if r.photosDeleted {
                    ok = true                                   // al na de bewaartermijn van de server af
                } else if let tokens = info?.tokens, !tokens.isEmpty {
                    ok = r.missing.isEmpty
                } else {
                    ok = r.count >= localCount                  // oud archief zonder tokenlijst: op aantal
                }
                guard ok else {
                    log.add("opruimen", "\(dir.lastPathComponent): server mist \(r.missing.count) sessie(s), blijft staan")
                    kept += 1; continue
                }
            } catch {
                log.add("opruimen", "\(dir.lastPathComponent): controle mislukt (\(error.localizedDescription)), blijft staan")
                kept += 1; continue
            }
            let size = files.reduce(Int64(0)) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
            do {
                try fm.removeItem(at: dir)
                removed += 1
                freed += size
                log.add("opruimen", "\(dir.lastPathComponent): \(files.count) bestanden (\(size / 1_048_576) MB) verwijderd, alles staat op de server")
            } catch {
                kept += 1
            }
        }
        let text = removed == 0 ? "Niets op te ruimen (\(kept) event(s) nog bewaard)."
            : "\(removed) event(s) opgeruimd, \(freed / 1_048_576) MB vrijgemaakt."
        lastCleanup = text
        return text
    }

    @Published private(set) var lastCleanup: String?

    /// Hoeveel ruimte de foto's op deze iPad innemen
    func localUsage() -> (events: Int, megabytes: Int) {
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
        var total: Int64 = 0, events = 0
        for dir in (try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: [.isDirectoryKey])) ?? [] {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true, Int(dir.lastPathComponent.split(separator: "-").first ?? "") != nil else { continue }
            events += 1
            let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey])
            while let f = en?.nextObject() as? URL { total += Int64((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        }
        return (events, Int(total / 1_048_576))
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    func refreshCount() {
        pendingCount = pendingItems().count
    }

    private func pendingItems() -> [(URL, Item)] {
        let dirs = (try? fm.contentsOfDirectory(at: queueDir, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { dir in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("meta.json")),
                  let item = try? JSONDecoder().decode(Item.self, from: data) else { return nil }
            return (dir, item)
        }.sorted { $0.1.takenAt < $1.1.takenAt }
    }

    /// Probeer de wachtrij af te werken (veilig om vaak aan te roepen).
    func kick() {
        guard !running else { return }
        running = true
        Task { @MainActor in
            defer { running = false }
            while let next = pendingItems().first {
                let (dir, item) = next
                guard let api = APIClient(settings: settings) else {
                    lastError = "Server niet ingesteld"
                    return
                }
                do {
                    if item.deleted == true {
                        try await api.deleteSession(eventId: item.eventId, token: item.token)
                        try? fm.removeItem(at: dir)
                        lastError = nil
                        retryDelay = 5
                        refreshCount()
                        continue
                    }
                    let strip = dir.appendingPathComponent("strip.jpg")
                    let photos = (0..<item.photoCount).map { dir.appendingPathComponent("photo_\($0 + 1).jpg") }
                        .filter { fm.fileExists(atPath: $0.path) }
                    let media = item.mediaExt.map { dir.appendingPathComponent("media.\($0)") }
                    let poster = dir.appendingPathComponent("poster.jpg")
                    try await api.uploadSession(eventId: item.eventId, token: item.token, takenAt: item.takenAt,
                                                printCount: item.printCount,
                                                strip: fm.fileExists(atPath: strip.path) ? strip : nil,
                                                photos: photos,
                                                kind: item.kind,
                                                media: media.flatMap { fm.fileExists(atPath: $0.path) ? $0 : nil },
                                                poster: fm.fileExists(atPath: poster.path) ? poster : nil)
                    // Is de printteller tijdens het uploaden veranderd? Dan alleen die nog versturen.
                    let metaURL = dir.appendingPathComponent("meta.json")
                    if let latest = (try? Data(contentsOf: metaURL)).flatMap({ try? JSONDecoder().decode(Item.self, from: $0) }),
                       latest.deleted == true {
                        // Tijdens het uploaden verwijderd: de verwijderopdracht blijft in de wachtrij staan
                    } else if var latest = (try? Data(contentsOf: metaURL)).flatMap({ try? JSONDecoder().decode(Item.self, from: $0) }),
                       latest.printCount != item.printCount {
                        for f in (try? fm.contentsOfDirectory(atPath: dir.path)) ?? [] where f.hasSuffix(".jpg") || f.hasPrefix("media.") {
                            try? fm.removeItem(at: dir.appendingPathComponent(f))
                        }
                        latest = Item(eventId: latest.eventId, token: latest.token, takenAt: latest.takenAt,
                                      printCount: latest.printCount, photoCount: 0)
                        if let meta = try? JSONEncoder().encode(latest) { try? meta.write(to: metaURL) }
                    } else {
                        try? fm.removeItem(at: dir)
                    }
                    lastError = nil
                    retryDelay = 5
                    refreshCount()
                } catch {
                    if lastError != error.localizedDescription {
                        PrintLog.shared.add("upload", "mislukt: \(error.localizedDescription)")
                    }
                    lastError = error.localizedDescription
                    let wait = retryDelay
                    retryDelay = min(retryDelay * 2, 120)
                    // Later opnieuw proberen
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                        self?.kick()
                    }
                    return
                }
            }
        }
    }
}
