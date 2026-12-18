import CryptoKit
import Foundation
import PDFKit
import ZIPFoundation

/// Nummer met een titel die al bestaat, maar met een andere inhoud. De gebruiker kiest wat ermee gebeurt.
struct ImportConflict: Identifiable {
    var id = UUID()
    var title: String
    var staged: URL
    var hash: String
    var pageCount: Int
    var text: String
    var existing: UUID
}

struct ImportOutcome {
    var songs: [(song: Song, text: String)] = []
    var duplicates: [String] = []
    var conflicts: [ImportConflict] = []
    var failed: [String] = []
    var unsupported: [String] = []
    var setlists: [(name: String, lines: [String], source: URL)] = []
    /// bestandsnaam -> nummer, ook voor overgeslagen dubbele bestanden (nodig om setlists te koppelen)
    var aliases: [String: UUID] = [:]
    /// Bestanden die volledig verwerkt zijn
    var consumed: [URL] = []
}

/// Verwerkt losse PDF's, mappen en zips. Draait buiten de main thread.
struct Importer {
    var songsDir: URL
    var byHash: [String: UUID]
    var byKey: [String: UUID]
    var progress: @Sendable (Int, Int) -> Void = { _, _ in }

    private struct Item { var name: String; var url: URL; var source: URL }

    mutating func run(_ urls: [URL]) -> ImportOutcome {
        var out = ImportOutcome()
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent("import-" + UUID().uuidString)
        try? fm.createDirectory(at: temp, withIntermediateDirectories: true)

        let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
        defer { scoped.forEach { $0.stopAccessingSecurityScopedResource() } }

        var items: [Item] = []
        for url in urls { collect(url, source: url, temp: temp, into: &items, &out) }

        var troubled = Set<URL>(), handled = Set<URL>()
        for (i, item) in items.enumerated() {
            progress(i, items.count)
            autoreleasepool { () -> Void in
                if importPDF(item, temp: temp, &out) { _ = handled.insert(item.source) } else { _ = troubled.insert(item.source) }
            }
            if item.url.path.hasPrefix(temp.path) { try? fm.removeItem(at: item.url) }
        }
        progress(items.count, items.count)
        out.consumed = Array(handled.subtracting(troubled))
        return out
    }

    private func collect(_ url: URL, source: URL, temp: URL, into items: inout [Item], _ out: inout ImportOutcome) {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        // Al verwerkt door een eerdere import (bijv. via AirDrop én het scannen van de map)
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return }
        if isDir.boolValue {
            let files = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])?
                .compactMap { $0 as? URL }
                .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true } ?? []
            for f in files.sorted(by: { $0.path < $1.path }) { collect(f, source: source, temp: temp, into: &items, &out) }
            return
        }
        let name = url.lastPathComponent
        switch url.pathExtension.lowercased() {
        case "pdf": items.append(Item(name: name, url: url, source: source))
        case "stl": addSetlist(url, name: name, source: source, &out)
        case "zip": unzip(url, temp: temp, into: &items, &out)
        default: out.unsupported.append(name)
        }
    }

    private func addSetlist(_ url: URL, name: String, source: URL, _ out: inout ImportOutcome) {
        guard let data = try? coordinatedRead(url) else { out.failed.append(name); return }
        out.setlists.append((Names.title(fromFile: name), SetlistFile.lines(from: data), source))
    }

    private func unzip(_ url: URL, temp: URL, into items: inout [Item], _ out: inout ImportOutcome) {
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else {
            out.failed.append(url.lastPathComponent); return
        }
        for entry in archive where entry.type == .file {
            let name = (entry.path as NSString).lastPathComponent
            let ext = (name as NSString).pathExtension.lowercased()
            // ._-bestanden en __MACOSX zijn hulpbestanden van de Mac
            if name.hasPrefix(".") || entry.path.hasPrefix("__MACOSX") || !["pdf", "stl"].contains(ext) { continue }
            // Altijd onder een eigen naam uitpakken, zodat een pad in de zip nooit buiten de map kan schrijven
            let dest = temp.appendingPathComponent(UUID().uuidString + "." + ext)
            do { _ = try archive.extract(entry, to: dest) } catch { out.failed.append(name); continue }
            if ext == "stl" { addSetlist(dest, name: name, source: url, &out) }
            else { items.append(Item(name: name, url: dest, source: url)) }
        }
    }

    /// true = klaar met dit bestand (toegevoegd, dubbel of klaargezet als conflict)
    private mutating func importPDF(_ item: Item, temp: URL, _ out: inout ImportOutcome) -> Bool {
        let title = Names.title(fromFile: item.name)
        let key = Names.key(title)
        guard let data = try? coordinatedRead(item.url) else { out.failed.append(title); return false }
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

        if let known = byHash[hash] {
            out.duplicates.append(title)
            out.aliases[key] = known
            return true
        }
        guard let pdf = PDFDocument(data: data), pdf.pageCount > 0, !pdf.isLocked else {
            out.failed.append(title); return false
        }
        let text = (pdf.string ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")

        do {
            if let existing = byKey[key] {
                let staged = FileManager.default.temporaryDirectory.appendingPathComponent("conflict-" + UUID().uuidString + ".pdf")
                try data.write(to: staged)
                out.conflicts.append(ImportConflict(title: title, staged: staged, hash: hash, pageCount: pdf.pageCount, text: text, existing: existing))
                out.aliases[key] = existing
                return true
            }
            let song = Song(title: title, hash: hash, pageCount: pdf.pageCount)
            try data.write(to: songsDir.appendingPathComponent(song.id.uuidString + ".pdf"), options: .atomic)
            out.songs.append((song, text))
            byHash[hash] = song.id
            byKey[key] = song.id
            return true
        } catch {
            out.failed.append(title); return false
        }
    }

    /// Via NSFileCoordinator, zodat bestanden die nog in iCloud staan eerst worden opgehaald
    private func coordinatedRead(_ url: URL) throws -> Data {
        var coordError: NSError?
        var result: Result<Data, Error> = .failure(CocoaError(.fileReadUnknown))
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordError) { u in
            result = Result { try Data(contentsOf: u) }
        }
        if let coordError { throw coordError }
        return try result.get()
    }
}
