import Combine
import Foundation
import UIKit
import CoreText

/// Houdt het actieve event bij en bewaart alles lokaal, zodat de photobooth
/// ook zonder internet op locatie werkt.
@MainActor
final class EventStore: ObservableObject {
    @Published private(set) var current: EventConfig?
    @Published private(set) var syncing = false
    @Published var lastError: String?
    @Published private(set) var lastSync: Date?

    private let fm = FileManager.default
    private var imageCache: [Int: UIImage] = [:]
    private var fontNames: [Int: String] = [:]

    private var root: URL {
        let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Events", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func eventDir(_ id: Int) -> URL {
        let d = root.appendingPathComponent(String(id), isDirectory: true)
        try? fm.createDirectory(at: d.appendingPathComponent("assets"), withIntermediateDirectories: true)
        return d
    }

    // MARK: Laden

    /// Laad een event uit de lokale cache (zonder internet).
    @discardableResult
    func loadCached(id: Int) -> Bool {
        let url = eventDir(id).appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: url), let cfg = try? EventConfig.decode(data) else { return false }
        activate(cfg)
        return true
    }

    /// Haal het event op van de server, download gewijzigde bestanden en activeer het.
    func sync(id: Int, settings: AppSettings) async {
        guard let api = APIClient(settings: settings) else {
            lastError = "Stel eerst het server-adres en de apparaatsleutel in."
            return
        }
        syncing = true
        defer { syncing = false }
        do {
            let data = try await api.eventData(id: id)
            let cfg = try EventConfig.decode(data)
            let dir = eventDir(id)
            var versions = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: dir.appendingPathComponent("versions.json")))) ?? [:]

            for asset in cfg.assets {
                let dest = assetURL(asset, in: dir)
                if versions[String(asset.id)] == asset.version, fm.fileExists(atPath: dest.path) { continue }
                try await api.download(asset.url, to: dest)
                versions[String(asset.id)] = asset.version
            }
            // Bestanden opruimen die niet meer bij het event horen
            let keep = Set(cfg.assets.map { assetURL($0, in: dir).lastPathComponent })
            for f in (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("assets").path)) ?? [] where !keep.contains(f) {
                try? fm.removeItem(at: dir.appendingPathComponent("assets").appendingPathComponent(f))
            }
            try JSONEncoder().encode(versions).write(to: dir.appendingPathComponent("versions.json"))
            try data.write(to: dir.appendingPathComponent("config.json"), options: .atomic)

            settings.selectedEventId = id
            activate(cfg)
            lastSync = Date()
            lastError = nil
        } catch {
            lastError = "Synchroniseren mislukt: \(error.localizedDescription)"
        }
    }

    private func activate(_ cfg: EventConfig) {
        imageCache.removeAll()
        fontNames.removeAll()
        let dir = eventDir(cfg.id)
        for asset in cfg.assets where asset.kind == "font" {
            if let name = registerFont(at: assetURL(asset, in: dir)) {
                fontNames[asset.id] = name
            }
        }
        current = cfg
    }

    // MARK: Bestanden

    private func assetURL(_ asset: AssetInfo, in dir: URL) -> URL {
        dir.appendingPathComponent("assets").appendingPathComponent("\(asset.id).\(asset.fileExtension)")
    }

    func image(asset id: Int?) -> UIImage? {
        guard let id, let cfg = current, let asset = cfg.assets.first(where: { $0.id == id }) else { return nil }
        if let img = imageCache[id] { return img }
        guard let img = UIImage(contentsOfFile: assetURL(asset, in: eventDir(cfg.id)).path) else { return nil }
        imageCache[id] = img
        return img
    }

    /// Lokaal bestand van een video (startscherm), of nil als het geen video is
    func videoURL(asset id: Int?) -> URL? {
        guard let id, let cfg = current, let asset = cfg.assets.first(where: { $0.id == id }), asset.isVideo else { return nil }
        let url = assetURL(asset, in: eventDir(cfg.id))
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// PostScript-naam van een geüpload lettertype (voor UIFont(name:))
    func fontName(asset id: Int?) -> String? {
        guard let id else { return nil }
        return fontNames[id]
    }

    private func registerFont(at url: URL) -> String? {
        guard let provider = CGDataProvider(url: url as CFURL), let font = CGFont(provider), let cfName = font.postScriptName else {
            return nil
        }
        let ps = cfName as String
        var error: Unmanaged<CFError>?
        // Fout "al geregistreerd" is geen probleem
        CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error)
        return ps
    }
}
