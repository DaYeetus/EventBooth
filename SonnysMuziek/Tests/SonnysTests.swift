import PDFKit
import PencilKit
import XCTest
import ZIPFoundation
@testable import SonnysMuziek

@MainActor
final class SonnysTests: XCTestCase {
    var dir: URL!
    var library: Library!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        library = Library(root: dir.appendingPathComponent("lib"))
    }

    private func put(_ name: String, _ title: String, pages: Int = 1, in folder: String = "in") throws -> URL {
        let u = dir.appendingPathComponent(folder).appendingPathComponent(name)
        try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Demo.pdf(title: title, lines: 10, pages: pages).write(to: u)
        return u
    }
    private func copy(_ u: URL, as name: String) throws -> URL {
        let d = u.deletingLastPathComponent().appendingPathComponent(name)
        try FileManager.default.copyItem(at: u, to: d); return d
    }
    private func doImport(_ urls: [URL]) -> ImportReport {
        var i = library.makeImporter()
        return library.apply(i.run(urls))
    }

    func testDuplicatesAreSkipped() throws {
        let a = try put("Lied A.pdf", "A"), b = try put("Lied B.pdf", "B")
        let a2 = try copy(a, as: "Lied A 1.pdf")
        let r = doImport([a, b, a2])
        XCTAssertEqual(r.added.count, 2); XCTAssertEqual(r.duplicates, ["Lied A 1"])
        let again = doImport([a, b])
        XCTAssertEqual(again.added.count, 0); XCTAssertEqual(again.duplicates.count, 2)
        XCTAssertEqual(library.songs.count, 2)
    }

    func testSameTitleOtherContent() throws {
        _ = doImport([try put("Don't Stop.pdf", "oud")])
        let r = doImport([try put("dont_stop.pdf", "nieuw", pages: 2, in: "in2")])
        XCTAssertEqual(r.added.count, 0); XCTAssertEqual(r.conflicts.count, 1)
        library.update(library.songs[0].id, title: "Don't Stop", note: "in G")
        library.replace(with: r.conflicts[0])
        XCTAssertEqual(library.songs.count, 1)
        XCTAssertEqual(library.songs[0].pageCount, 2); XCTAssertEqual(library.songs[0].note, "in G")
        let r3 = doImport([try put("Don't Stop.pdf", "derde", in: "in3")])
        library.keepBoth(r3.conflicts[0])
        XCTAssertEqual(library.songs.count, 2)
    }

    func testZipFolderSetlistAndBroken() throws {
        _ = try put("Één.pdf", "1", in: "map/sub"); _ = try put("Twee.pdf", "2", in: "map")
        try Data("Twee.pdf\nÉén.pdf\nWeg.pdf\n".utf8).write(to: dir.appendingPathComponent("map/Optreden.stl"))
        try Data("geen pdf".utf8).write(to: dir.appendingPathComponent("map/Stuk.pdf"))
        let zip = dir.appendingPathComponent("alles.zip")
        try FileManager.default.zipItem(at: dir.appendingPathComponent("map"), to: zip)
        let r = doImport([zip])
        XCTAssertEqual(r.added.sorted(), ["Twee", "Één"].sorted())
        XCTAssertEqual(r.failed, ["Stuk"]); XCTAssertEqual(r.missing.count, 1)
        XCTAssertEqual(library.setlists.count, 1)
        XCTAssertEqual(library.setlists[0].entries.compactMap { library.song($0.songID)?.title }, ["Twee", "Één"])
        // Map met dezelfde inhoud: alles dubbel, ook de setlist
        let r2 = doImport([dir.appendingPathComponent("map")])
        XCTAssertEqual(r2.duplicates.count, 2); XCTAssertEqual(r2.skippedSetlists, ["Optreden"])
        // Nieuwe volgorde van dezelfde setlist: wordt bijgewerkt, niet dubbel
        try Data("Één.pdf\nTwee.pdf\n".utf8).write(to: dir.appendingPathComponent("map/Optreden.stl"))
        let r3 = doImport([dir.appendingPathComponent("map/Optreden.stl")])
        XCTAssertEqual(r3.updatedSetlists.count, 1); XCTAssertEqual(library.setlists.count, 1)
        XCTAssertEqual(library.setlists[0].entries.compactMap { library.song($0.songID)?.title }, ["Één", "Twee"])
    }

    func testBackupRoundTripAndReload() async throws {
        _ = doImport([try put("AC-DC lied.pdf", "x"), try put("Ander.pdf", "y")])
        library.update(library.songs[0].id, title: "AC/DC lied", note: "")
        library.addSetlist("Zomer 1/2", songIDs: library.songs.map(\.id))
        let zip = try await library.makeBackup()
        let reloaded = Library(root: library.root)
        XCTAssertEqual(reloaded.songs.count, 2); XCTAssertEqual(reloaded.setlists.count, 1)
        library = Library(root: dir.appendingPathComponent("lib2"))
        let r = doImport([zip])
        XCTAssertEqual(r.added.count, 2); XCTAssertEqual(library.setlists.first?.entries.count, 2)
    }

    func testSearch() throws {
        _ = doImport([try put("Café de Hoek.pdf", "Café"), try put("Zomer.pdf", "Zomernacht")])
        XCTAssertEqual(library.search("cafe", includeNotes: true).map(\.song.title), ["Café de Hoek"])
        XCTAssertEqual(library.search("hoek caf", includeNotes: true).count, 1)
        let hit = library.search("regel 3 van zomernacht", includeNotes: true)
        XCTAssertEqual(hit.map(\.song.title), ["Zomer"]); XCTAssertNotNil(hit.first?.snippet)
        XCTAssertTrue(library.search("bestaatniet", includeNotes: true).isEmpty)
    }

    func testSetlistFormats() {
        let a = UUID(), b = UUID(); let look = ["lied een": a, "lied twee": b]
        for text in ["Lied Een.pdf\nLied Twee.pdf", "/Documents/Lied Een.pdf\r\n/Documents/Lied Twee.pdf", "1,Lied Een.pdf,1\n2,Lied Twee.pdf,1",
                     "Titel\nLied Een\nLied Twee", "Lied Een.pdf|3|rood\nLied Twee.pdf|1|"] {
            XCTAssertEqual(SetlistFile.match(SetlistFile.lines(from: Data(text.utf8)), lookup: look).ids, [a, b], text)
        }
        let plist = try! PropertyListSerialization.data(fromPropertyList: ["Lied Een.pdf", "Lied Twee.pdf"], format: .binary, options: 0)
        XCTAssertEqual(SetlistFile.match(SetlistFile.lines(from: plist), lookup: look).ids, [a, b])
    }

    func testTrimAndRender() throws {
        let u = try put("Rand.pdf", "Rand", pages: 2)
        let full = SongDocument.open(u, songID: UUID(), trim: false)!, cut = SongDocument.open(u, songID: UUID(), trim: true)!
        XCTAssertEqual(full.pages[0].crop.size.width, 595, accuracy: 1)
        XCTAssertLessThan(cut.pages[0].crop.width, 400); XCTAssertGreaterThan(cut.pages[0].crop.minX, 50)
        XCTAssertLessThan(cut.pages[0].crop.height, 300)
        XCTAssertEqual(cut.renderNow(1, pixelWidth: 800)!.size.width, 800)
    }

    func testRotatedPage() throws {
        // Een gedraaide scan moet rechtop en volledig in beeld komen
        let doc = PDFKit.PDFDocument(data: Demo.pdf(title: "Scan", lines: 10, pages: 1))!
        doc.page(at: 0)!.rotation = 90
        let u = dir.appendingPathComponent("r.pdf"); XCTAssertTrue(doc.write(to: u))
        let s = SongDocument.open(u, songID: UUID(), trim: true)!
        XCTAssertEqual(s.pages[0].size.width, 842, accuracy: 1)
        // Tekst stond linksboven; na een kwartslag rechtsom staat die rechtsboven
        XCTAssertGreaterThan(s.pages[0].crop.midX, 421); XCTAssertLessThan(s.pages[0].crop.midY, 421)
        let a = XCTAttachment(image: s.renderNow(0, pixelWidth: 800)!); a.name = "gedraaid"; a.lifetime = .keepAlways; add(a)
    }

    func testDrawingStored() {
        let id = UUID()
        let pt = { (x: CGFloat) in PKStrokePoint(location: CGPoint(x: x, y: 50), timeOffset: 0, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: 1) }
        let d = PKDrawing(strokes: [PKStroke(ink: PKInk(.pen, color: .red), path: PKStrokePath(controlPoints: [pt(10), pt(60), pt(90)], creationDate: Date()))])
        library.saveDrawing(d, for: id, page: 0)
        XCTAssertEqual(library.drawing(id, page: 0).strokes.count, 1); XCTAssertTrue(library.hasDrawings(id))
        library.clearDrawings(id)
        XCTAssertFalse(library.hasDrawings(id))
    }
}
