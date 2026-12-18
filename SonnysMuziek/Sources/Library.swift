import Foundation
import PDFKit
import PencilKit
import SwiftUI
import ZIPFoundation

struct SearchHit: Identifiable {
    var song: Song
    var snippet: String?
    var id: UUID { song.id }
}

@MainActor
final class Library: ObservableObject {
    static let shared = Library(root: URL.applicationSupportDirectory.appendingPathComponent("Bibliotheek"))

    @Published private(set) var songs: [Song] = []      // altijd op alfabet
    @Published private(set) var setlists: [Setlist] = []
    @Published var saveError: String?
    /// Net aangemaakte setlist: daar opent meteen het kiezen van nummers
    @Published var pendingAdd: UUID?

    let root: URL
    let songsDir: URL
    private var index: [UUID: Song] = [:]
    private var texts: [UUID: String] = [:]
    private var textKeys: [UUID: String] = [:]
    private var titleKeys: [UUID: String] = [:]
    private var textsDir: URL { root.appendingPathComponent("Teksten") }
    private var drawingsDir: URL { root.appendingPathComponent("Tekeningen") }
    private var file: URL { root.appendingPathComponent("bibliotheek.json") }

    init(root: URL) {
        self.root = root
        songsDir = root.appendingPathComponent("Nummers")
        let fm = FileManager.default
        for d in [songsDir, root.appendingPathComponent("Teksten"), root.appendingPathComponent("Tekeningen")] {
            try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        }
        load()
    }

    // MARK: Opslaan

    private func load() {
        let fm = FileManager.default
        guard fm.fileExists(atPath: file.path) else { return }
        do {
            let lib = try JSONDecoder().decode(LibraryFile.self, from: Data(contentsOf: file))
            songs = lib.songs
            setlists = lib.setlists
            sortSongs()
        } catch {
            // Nooit overschrijven wat niet gelezen kon worden
            let keep = root.appendingPathComponent("bibliotheek-onleesbaar-\(Int(Date().timeIntervalSince1970)).json")
            try? fm.moveItem(at: file, to: keep)
            saveError = "De bibliotheek kon niet worden gelezen. Het oude bestand is bewaard."
        }
        for s in songs {
            let t = (try? String(contentsOf: textURL(s.id), encoding: .utf8)) ?? ""
            texts[s.id] = t
            textKeys[s.id] = Names.key(t)
        }
    }

    private func save() {
        do {
            try JSONEncoder().encode(LibraryFile(songs: songs, setlists: setlists)).write(to: file, options: .atomic)
        } catch { saveError = "Opslaan is niet gelukt: \(error.localizedDescription)" }
    }

    private func sortSongs() {
        songs.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        index = Dictionary(songs.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        titleKeys = index.mapValues { Names.key($0.title) }
    }

    // MARK: Nummers

    func song(_ id: UUID) -> Song? { index[id] }
    func pdfURL(_ id: UUID) -> URL { songsDir.appendingPathComponent(id.uuidString + ".pdf") }
    private func textURL(_ id: UUID) -> URL { textsDir.appendingPathComponent(id.uuidString + ".txt") }

    func setlistNames(for id: UUID) -> [String] {
        setlists.filter { $0.entries.contains { $0.songID == id } }.map(\.name)
    }

    func update(_ id: UUID, title: String, note: String) {
        guard let i = songs.firstIndex(where: { $0.id == id }) else { return }
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !t.isEmpty && t != songs[i].title { songs[i].title = uniqueTitle(t, except: id) }
        songs[i].note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        sortSongs(); save()
    }

    func delete(_ id: UUID) {
        songs.removeAll { $0.id == id }
        for i in setlists.indices { setlists[i].entries.removeAll { $0.songID == id } }
        texts[id] = nil; textKeys[id] = nil
        sortSongs(); save()
        let fm = FileManager.default
        try? fm.removeItem(at: pdfURL(id))
        try? fm.removeItem(at: textURL(id))
        clearDrawings(id)
    }

    private func uniqueTitle(_ title: String, except: UUID? = nil) -> String {
        let keys = Set(titleKeys.filter { $0.key != except }.values)
        if !keys.contains(Names.key(title)) { return title }
        var n = 2
        while keys.contains(Names.key("\(title) (\(n))")) { n += 1 }
        return "\(title) (\(n))"
    }

    private func setText(_ text: String, for id: UUID) {
        texts[id] = text
        textKeys[id] = Names.key(text)
        try? text.write(to: textURL(id), atomically: true, encoding: .utf8)
    }

    // MARK: Zoeken

    /// Zoekt in alle nummers tegelijk: titel, notitie, setlist en de songtekst zelf.
    func search(_ query: String, includeNotes: Bool) -> [SearchHit] {
        let q = Names.key(query)
        guard !q.isEmpty else { return songs.map { SearchHit(song: $0) } }
        let words = q.split(separator: " ").map(String.init)
        var ranked: [(Int, SearchHit)] = []
        for song in songs {
            let title = titleKeys[song.id] ?? ""
            if title.hasPrefix(q) { ranked.append((0, SearchHit(song: song))) }
            else if (" " + title).contains(" " + q) { ranked.append((1, SearchHit(song: song))) }
            else if words.allSatisfy(title.contains) { ranked.append((2, SearchHit(song: song))) }
            else if includeNotes, Names.key(song.note).contains(q) { ranked.append((3, SearchHit(song: song))) }
            else if q.count > 2, textKeys[song.id]?.contains(q) == true {
                ranked.append((4, SearchHit(song: song, snippet: snippet(query, in: texts[song.id] ?? ""))))
            }
        }
        // Stabiel sorteren: binnen een groep blijft het op alfabet
        return ranked.enumerated().sorted { ($0.element.0, $0.offset) < ($1.element.0, $1.offset) }.map(\.element.1)
    }

    private func snippet(_ query: String, in text: String) -> String {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard let r = text.range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) else { return String(text.prefix(80)) }
        let start = text.index(r.lowerBound, offsetBy: -30, limitedBy: text.startIndex) ?? text.startIndex
        let end = text.index(r.upperBound, offsetBy: 50, limitedBy: text.endIndex) ?? text.endIndex
        return (start > text.startIndex ? "…" : "") + text[start..<end] + (end < text.endIndex ? "…" : "")
    }

    // MARK: Setlists

    func setlist(_ id: UUID) -> Setlist? { setlists.first { $0.id == id } }

    @discardableResult
    func addSetlist(_ name: String, songIDs: [UUID] = []) -> UUID {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let s = Setlist(name: n.isEmpty ? "Nieuwe setlist" : n, entries: songIDs.map { SetlistEntry(songID: $0) })
        setlists.insert(s, at: 0); save()
        return s.id
    }

    func editSetlist(_ id: UUID, _ change: (inout Setlist) -> Void) {
        guard let i = setlists.firstIndex(where: { $0.id == id }) else { return }
        change(&setlists[i]); save()
    }

    func append(_ songIDs: [UUID], to id: UUID) {
        editSetlist(id) { $0.entries += songIDs.map { SetlistEntry(songID: $0) } }
    }

    func duplicateSetlist(_ id: UUID) {
        guard let s = setlist(id) else { return }
        addSetlist(s.name + " kopie", songIDs: s.entries.map(\.songID))
    }

    func deleteSetlist(_ id: UUID) { setlists.removeAll { $0.id == id }; save() }

    // MARK: Importeren

    func makeImporter() -> Importer {
        Importer(songsDir: songsDir,
                 byHash: Dictionary(songs.map { ($0.hash, $0.id) }, uniquingKeysWith: { a, _ in a }),
                 byKey: Dictionary(titleKeys.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a }))
    }

    func apply(_ outcome: ImportOutcome) -> ImportReport {
        var report = ImportReport()
        for (song, text) in outcome.songs {
            songs.append(song)
            setText(text, for: song.id)
            report.added.append(song.title)
        }
        sortSongs()
        report.duplicates = outcome.duplicates
        report.conflicts = outcome.conflicts
        report.failed = outcome.failed
        report.unsupported = outcome.unsupported
        report.consumed = outcome.consumed

        var lookup = Dictionary(titleKeys.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        lookup.merge(outcome.aliases) { current, _ in current }
        for list in outcome.setlists {
            let m = SetlistFile.match(list.lines, lookup: lookup)
            if m.ids.isEmpty { report.emptySetlists.append(list.name); continue }
            // Setlist met dezelfde naam: bijwerken naar de nieuwe volgorde (bijv. de lijst van de artiest)
            if let i = setlists.firstIndex(where: { Names.key($0.name) == Names.key(list.name) }) {
                if setlists[i].entries.map(\.songID) == m.ids {
                    report.skippedSetlists.append(list.name)
                } else {
                    setlists[i].entries = m.ids.map { SetlistEntry(songID: $0) }
                    report.updatedSetlists.append(list.name + " (\(m.ids.count) nummers)")
                    report.missing += m.missing.map { "\(list.name): \($0)" }
                }
                report.consumed.append(list.source)
                continue
            }
            setlists.append(Setlist(name: list.name, entries: m.ids.map { SetlistEntry(songID: $0) }))
            report.setlists.append(list.name + " (\(m.ids.count) nummers)")
            report.missing += m.missing.map { "\(list.name): \($0)" }
            report.consumed.append(list.source)
        }
        save()
        return report
    }

    /// Vervangt de PDF van een bestaand nummer; titel, notitie en plek in setlists blijven.
    func replace(with c: ImportConflict) {
        guard let i = songs.firstIndex(where: { $0.id == c.existing }) else { keepBoth(c); return }
        do {
            try Data(contentsOf: c.staged).write(to: pdfURL(c.existing), options: .atomic)
        } catch { saveError = "Vervangen is niet gelukt: \(error.localizedDescription)"; return }
        songs[i].hash = c.hash
        songs[i].pageCount = c.pageCount
        setText(c.text, for: c.existing)
        sortSongs(); save()
        discard(c)
    }

    func keepBoth(_ c: ImportConflict) {
        let song = Song(title: uniqueTitle(c.title), hash: c.hash, pageCount: c.pageCount)
        do { try FileManager.default.copyItem(at: c.staged, to: pdfURL(song.id)) }
        catch { saveError = "Toevoegen is niet gelukt: \(error.localizedDescription)"; return }
        songs.append(song)
        setText(c.text, for: song.id)
        sortSongs(); save()
        discard(c)
    }

    func discard(_ c: ImportConflict) { try? FileManager.default.removeItem(at: c.staged) }

    // MARK: Back-up

    /// Zip met alle PDF's en setlists. Is zo weer te importeren, hier of op een andere iPad.
    func makeBackup() async throws -> URL {
        let files = songs.map { (pdfURL($0.id), Names.fileName($0.title) + ".pdf") }
        let lists = setlists.map { s in
            (Names.fileName(s.name) + ".stl", SetlistFile.data(titles: s.entries.compactMap { song($0.songID)?.title }))
        }
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HHmm"
            let name = "Sonnys back-up " + f.string(from: Date())
            let base = fm.temporaryDirectory.appendingPathComponent("backup")
            try? fm.removeItem(at: base)
            let dir = base.appendingPathComponent(name)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for (src, n) in files { try fm.copyItem(at: src, to: dir.appendingPathComponent(n)) }
            for (n, data) in lists {
                var dest = dir.appendingPathComponent(n), i = 2
                while fm.fileExists(atPath: dest.path) {
                    dest = dir.appendingPathComponent((n as NSString).deletingPathExtension + " (\(i)).stl"); i += 1
                }
                try data.write(to: dest)
            }
            let zip = base.appendingPathComponent(name + ".zip")
            try fm.zipItem(at: dir, to: zip)
            try? fm.removeItem(at: dir)
            return zip
        }.value
    }

    // MARK: Tekeningen (per pagina, in de maat van de PDF-pagina)

    private func drawingURL(_ id: UUID, _ page: Int) -> URL {
        drawingsDir.appendingPathComponent(id.uuidString).appendingPathComponent("\(page).drawing")
    }

    func drawing(_ id: UUID, page: Int) -> PKDrawing {
        (try? Data(contentsOf: drawingURL(id, page))).flatMap { try? PKDrawing(data: $0) } ?? PKDrawing()
    }

    func saveDrawing(_ d: PKDrawing, for id: UUID, page: Int) {
        let url = drawingURL(id, page)
        if d.strokes.isEmpty { try? FileManager.default.removeItem(at: url); return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try d.dataRepresentation().write(to: url, options: .atomic)
        } catch { saveError = "Tekening opslaan is niet gelukt: \(error.localizedDescription)" }
    }

    func hasDrawings(_ id: UUID) -> Bool {
        let dir = drawingsDir.appendingPathComponent(id.uuidString)
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty == false)
    }

    func clearDrawings(_ id: UUID) {
        try? FileManager.default.removeItem(at: drawingsDir.appendingPathComponent(id.uuidString))
    }
}
