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
    func add(eventId: Int, eventName: String, token: String, takenAt: Date, printCount: Int, strip: Data, photos: [Data]) {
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

        // Archiefkopie
        let stamp = Self.stampFormatter.string(from: takenAt)
        let archive = archiveDir(eventId: eventId, eventName: eventName)
        try? strip.write(to: archive.appendingPathComponent("\(stamp)-print.jpg"))
        for (i, p) in photos.enumerated() {
            try? p.write(to: archive.appendingPathComponent("\(stamp)-\(i + 1).jpg"))
        }

        refreshCount()
        kick()
    }

    /// GIF, boomerang of video bewaren (archief + wachtrij) en uploaden
    func addMotion(eventId: Int, eventName: String, token: String, takenAt: Date, kind: String, media: Data, ext: String, poster: Data) {
        let dir = queueDir.appendingPathComponent(token, isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? media.write(to: dir.appendingPathComponent("media.\(ext)"))
        try? poster.write(to: dir.appendingPathComponent("poster.jpg"))
        let item = Item(eventId: eventId, token: token, takenAt: takenAt, printCount: 0, photoCount: 0, kind: kind, mediaExt: ext)
        if let meta = try? JSONEncoder().encode(item) {
            try? meta.write(to: dir.appendingPathComponent("meta.json"))
        }
        let stamp = Self.stampFormatter.string(from: takenAt)
        try? media.write(to: archiveDir(eventId: eventId, eventName: eventName).appendingPathComponent("\(stamp)-\(kind).\(ext)"))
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
                    if var latest = (try? Data(contentsOf: metaURL)).flatMap({ try? JSONDecoder().decode(Item.self, from: $0) }),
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
