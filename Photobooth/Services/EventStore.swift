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
    /// Status van het automatisch bijwerken, voor het beheermenu
    @Published private(set) var autoSyncText: String?
    @Published private(set) var autoSyncOK = false

    /// Zolang dit true geeft (sessie bezig) worden online wijzigingen nog niet doorgevoerd
    var isBusy: () -> Bool = { false }
    private var refreshTask: Task<Void, Never>?
    private var checking = false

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
    /// Geen internet? Dan de opgeslagen versie (als die er is), zodat je ook offline een event kunt kiezen.
    func sync(id: Int, settings: AppSettings) async {
        guard let api = APIClient(settings: settings) else {
            lastError = "Stel eerst het server-adres en de apparaatsleutel in."
            return
        }
        syncing = true
        defer { syncing = false }
        do {
            let (cfg, failed) = try await download(id: id, api: api)
            settings.selectedEventId = id
            activate(cfg)
            assetsIncomplete = !failed.isEmpty
            lastSync = Date()
            if failed.isEmpty {
                lastError = nil
            } else {
                lastError = "Instellingen bijgewerkt, maar \(failed.count) \(failed.count == 1 ? "bestand kon" : "bestanden konden") niet worden opgehaald (wordt later opnieuw geprobeerd)."
                PrintLog.shared.add("sync", "Bestanden niet opgehaald: " + failed.joined(separator: "; "))
            }
        } catch {
            if current?.id != id, isCached(id), loadCached(id: id) {
                settings.selectedEventId = id
                lastError = "Geen verbinding met de website: de op deze iPad opgeslagen versie wordt gebruikt."
                PrintLog.shared.add("sync", "offline: opgeslagen versie van event \(id) geopend")
            } else {
                lastError = "Synchroniseren mislukt: \(error.localizedDescription)"
                PrintLog.shared.add("sync", lastError ?? "")
            }
        }
    }

    /// Event + gewijzigde bestanden naar de iPad halen (zonder het te activeren)
    private func download(id: Int, api: APIClient) async throws -> (EventConfig, [String]) {
        let data = try await api.eventData(id: id)
        let cfg = try EventConfig.decode(data)
        let dir = eventDir(id)
        var versions = (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: dir.appendingPathComponent("versions.json")))) ?? [:]

        // Bestanden ophalen. Lukt er één niet, dan toch de rest en de instellingen bewaren
        // (anders blijven aangepaste instellingen hangen op de oude versie).
        var failed: [String] = []
        for asset in cfg.assets {
            let dest = assetURL(asset, in: dir)
            if versions[String(asset.id)] == asset.version, fm.fileExists(atPath: dest.path) { continue }
            do {
                try await api.download(asset.url, to: dest)
                versions[String(asset.id)] = asset.version
            } catch {
                failed.append("\(asset.kind) \(asset.id): \(error.localizedDescription)")
            }
        }
        // Bestanden opruimen die niet meer bij het event horen
        let keep = Set(cfg.assets.map { assetURL($0, in: dir).lastPathComponent })
        for f in (try? fm.contentsOfDirectory(atPath: dir.appendingPathComponent("assets").path)) ?? [] where !keep.contains(f) {
            try? fm.removeItem(at: dir.appendingPathComponent("assets").appendingPathComponent(f))
        }
        try JSONEncoder().encode(versions).write(to: dir.appendingPathComponent("versions.json"))
        try data.write(to: dir.appendingPathComponent("config.json"), options: .atomic)
        return (cfg, failed)
    }

    // MARK: Offline klaarzetten

    /// Staat dit event (instellingen + bestanden) op de iPad?
    func isCached(_ id: Int) -> Bool {
        fm.fileExists(atPath: root.appendingPathComponent(String(id)).appendingPathComponent("config.json").path)
    }

    @Published private(set) var prefetchText: String?
    private var prefetchTask: Task<Void, Never>?
    private static let day: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Elk half uur (en kort na het opstarten): events van de komende week alvast downloaden en
    /// events die al meer dan een week voorbij zijn van de iPad halen.
    func startPrefetch(settings: AppSettings) {
        prefetchTask?.cancel()
        prefetchTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            while !Task.isCancelled {
                await self?.prefetch(settings: settings)
                try? await Task.sleep(nanoseconds: 30 * 60 * 1_000_000_000)
            }
        }
    }

    func prefetch(settings: AppSettings) async {
        guard !settings.isDemo, let api = APIClient(settings: settings) else { return }
        let today = Calendar.current.startOfDay(for: Date())
        let weekAhead = Calendar.current.date(byAdding: .day, value: 7, to: today)!
        let weekAgo = Calendar.current.date(byAdding: .day, value: -7, to: today)!
        func d(_ s: String?) -> Date? { s.flatMap { Self.day.date(from: $0) } }

        // 1. Opruimen: een week na de (laatste) eventdag weg (nooit het gekozen event)
        var removed = 0
        for name in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            guard let id = Int(name), id != current?.id, id != settings.selectedEventId else { continue }
            let url = root.appendingPathComponent(name).appendingPathComponent("config.json")
            guard let data = try? Data(contentsOf: url), let cfg = try? EventConfig.decode(data),
                  let last = d(cfg.eventEndDate) ?? d(cfg.eventDate), last < weekAgo else { continue }
            try? fm.removeItem(at: root.appendingPathComponent(name))
            removed += 1
        }

        // 2. De komende week (en wat nu bezig is) downloaden
        guard let list = try? await api.events() else {
            if removed > 0 { PrintLog.shared.add("offline", "\(removed) oud(e) event(s) van de iPad gehaald") }
            return
        }
        saveEventList(list)
        let upcoming = list.filter { e in
            guard (e.boothType ?? "ipad") != "dslr", let start = d(e.eventDate) else { return false }
            let end = d(e.eventEndDate) ?? start
            return start <= weekAhead && end >= today
        }
        var ok = 0, fail = 0
        for e in upcoming where e.id != current?.id {
            if Task.isCancelled || isBusy() { break }
            do {
                let (_, failed) = try await download(id: e.id, api: api)
                if failed.isEmpty { ok += 1 } else { fail += 1 }
            } catch {
                fail += 1
            }
        }
        prefetchText = "\(ok + (upcoming.contains { $0.id == current?.id } ? 1 : 0)) event(s) van de komende week offline beschikbaar" + (fail > 0 ? ", \(fail) nog niet compleet" : "")
        PrintLog.shared.add("offline", "komende week: \(ok) klaargezet" + (fail > 0 ? ", \(fail) niet compleet" : "") + (removed > 0 ? "; \(removed) oud(e) event(s) verwijderd" : ""))
    }

    /// Lijst met events bewaren, zodat je ook zonder internet een event kunt kiezen
    func saveEventList(_ list: [EventSummary]) {
        if let data = try? JSONEncoder().encode(list) {
            try? data.write(to: root.appendingPathComponent("events.json"), options: .atomic)
        }
    }

    /// Opgeslagen lijst, alleen de events die ook echt op de iPad staan
    func cachedEventList() -> [EventSummary] {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("events.json")),
              let list = try? JSONDecoder().decode([EventSummary].self, from: data) else { return [] }
        return list.filter { isCached($0.id) }
    }

    // MARK: Demo

    /// Ingebouwd demo-event (zonder code): alles werkt, maar printen en delen staan uit
    func activateDemo() {
        guard let url = Bundle.main.url(forResource: "DemoEvent", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            current = nil
            return
        }
        // Bestanden zoeken: eigen keuze > van de website > ingebouwd
        var startFile = Bundle.main.url(forResource: "DemoStart", withExtension: "jpg")
        var startMime = "image/jpeg"
        var stripFile = Bundle.main.url(forResource: "DemoStrip", withExtension: "png")
        var settingsObj = obj["settings"] as? [String: Any] ?? [:]
        var startObj = settingsObj["start"] as? [String: Any] ?? [:]
        var layoutObj = obj["layout"] as? [String: Any] ?? [:]
        for source in [DemoDesign.Source.server, .own] {
            let info = DemoDesign.info(source)
            if let st = info["start"] as? [String: Any], let f = st["file"] as? String {
                let u = DemoDesign.dir(source).appendingPathComponent(f)
                if fm.fileExists(atPath: u.path) {
                    startFile = u
                    startMime = st["mime"] as? String ?? "image/jpeg"
                    startObj["text_color"] = st["text_color"] as? String ?? "#ffffff"
                    startObj["show_overlay"] = st["show_overlay"] as? Bool ?? true
                }
            }
            if let sp = info["strip"] as? [String: Any], let f = sp["file"] as? String, let lay = sp["layout"] as? [String: Any],
               let photos = lay["photos"] as? [[String: Any]], !photos.isEmpty {
                let u = DemoDesign.dir(source).appendingPathComponent(f)
                if fm.fileExists(atPath: u.path) {
                    stripFile = u
                    for k in ["format", "orientation", "width", "height", "photos"] { layoutObj[k] = lay[k] }
                    obj["shots"] = photos.compactMap { $0["shot"] as? Int }.max() ?? photos.count
                }
            }
        }
        settingsObj["start"] = startObj
        obj["settings"] = settingsObj
        obj["layout"] = layoutObj
        // Bestanden klaarzetten waar de app eventbestanden zoekt
        let dir = eventDir(0).appendingPathComponent("assets")
        for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] { try? fm.removeItem(at: f) }
        var assets: [[String: Any]] = []
        var stamp = ""
        for (id, file, mime) in [(900001, startFile, startMime), (900002, stripFile, "image/png")] {
            guard let file else { continue }
            let ext = mime == "video/mp4" ? "mp4" : mime == "image/png" ? "png" : "jpg"
            try? fm.copyItem(at: file, to: dir.appendingPathComponent("\(id).\(ext)"))
            let size = (try? fm.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            stamp += file.lastPathComponent
            assets.append(["id": id, "kind": id == 900001 ? "startscreen" : "overlay", "mime": mime, "width": 0, "height": 0,
                           "size": size, "version": file.lastPathComponent, "url": ""])
        }
        obj["assets"] = assets
        obj["version"] = "demo-" + String(stamp.hashValue, radix: 36)
        guard let patched = try? JSONSerialization.data(withJSONObject: obj), let cfg = try? EventConfig.decode(patched) else {
            current = nil
            return
        }
        activate(cfg)
    }

    /// Demo-ontwerp van de website ophalen en meteen tonen (alleen in de demostand)
    func refreshDemoDesign(settings: AppSettings) async {
        guard isDemoEvent || current == nil, settings.isDemo else { return }
        if await DemoDesign.refreshFromServer(serverURL: settings.serverURL), settings.isDemo {
            activateDemo()
        }
    }

    var isDemoEvent: Bool { current?.id == 0 }

    // MARK: Live bijwerken

    /// Kijkt elke paar seconden of het event online is aangepast (LED-ring, layout, startscherm...)
    /// en werkt de photobooth dan meteen bij. Kost bijna niets: alleen een korte vingerafdruk.
    func startAutoRefresh(settings: AppSettings, every seconds: Double = 4) {
        guard refreshTask == nil else { return }
        refreshTask = Task { @MainActor [weak self] in
            var tick = 0
            while !Task.isCancelled {
                if tick % 15 == 0 { await self?.refreshDemoDesign(settings: settings) }   // ± elke minuut
                tick += 1
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                await self?.checkForChanges(settings: settings)
            }
        }
    }

    /// Bij de vorige synchronisatie mislukten bestanden: bij de volgende controle opnieuw proberen
    private var assetsIncomplete = false

    func checkForChanges(settings: AppSettings) async {
        guard !checking, !syncing, !isBusy(), let cfg = current, cfg.id != 0, !settings.codeRejected, let api = APIClient(settings: settings) else { return }
        checking = true
        defer { checking = false }
        let remote: String
        do {
            remote = try await api.eventVersion(id: cfg.id)
        } catch {
            autoSyncOK = false
            let msg = error.localizedDescription
            autoSyncText = msg.contains("404") ? "Uit: werk eerst de website bij" : "Geen verbinding (\(msg))"
            return
        }
        autoSyncOK = true
        guard remote != cfg.version || assetsIncomplete else {
            autoSyncText = "Aan · alles up-to-date (\(Date().formatted(date: .omitted, time: .standard)))"
            // Weer verbinding en alles is bij: een oude melding (bijv. "internetverbinding is offline") opruimen
            if lastError != nil {
                lastError = nil
                lastSync = Date()
            }
            return
        }
        guard !isBusy(), current?.id == cfg.id else { return }
        await sync(id: cfg.id, settings: settings)
        autoSyncText = "Aan · bijgewerkt om \(Date().formatted(date: .omitted, time: .shortened))"
    }

    /// LED-instellingen aanpassen vanaf de iPad: meteen lokaal toepassen én online opslaan.
    func saveLED(_ led: LEDSettings, settings: AppSettings) async throws {
        guard let cfg = current else { return }
        var updated = cfg
        updated.settings.led = led
        if updated != cfg { activate(updated) }
        guard let api = APIClient(settings: settings) else {
            throw APIError(message: "Geen server ingesteld; alleen op deze iPad toegepast.")
        }
        try await api.saveLED(eventId: cfg.id, led)
        await sync(id: cfg.id, settings: settings)   // nieuwe vingerafdruk + bewaren in de cache
        if let err = lastError, err.hasPrefix("Synchroniseren mislukt") {
            throw APIError(message: "op de website bewaard, maar de iPad kon het niet ophalen (\(err))")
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
