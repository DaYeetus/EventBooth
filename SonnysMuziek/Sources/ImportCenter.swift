import Foundation
import SwiftUI

struct ImportReport {
    var added: [String] = []
    var duplicates: [String] = []
    var conflicts: [ImportConflict] = []
    var failed: [String] = []
    var unsupported: [String] = []
    var setlists: [String] = []
    var skippedSetlists: [String] = []
    var updatedSetlists: [String] = []
    var emptySetlists: [String] = []
    var missing: [String] = []
    var consumed: [URL] = []

    /// Is er iets gebeurd dat de gebruiker moet zien?
    var hasNews: Bool { !added.isEmpty || !duplicates.isEmpty || !conflicts.isEmpty || !setlists.isEmpty || !skippedSetlists.isEmpty || !updatedSetlists.isEmpty }
    var hasProblems: Bool { !failed.isEmpty || !unsupported.isEmpty || !emptySetlists.isEmpty }

    mutating func merge(_ o: ImportReport) {
        added += o.added; duplicates += o.duplicates; conflicts += o.conflicts
        failed += o.failed; unsupported += o.unsupported; setlists += o.setlists
        skippedSetlists += o.skippedSetlists; updatedSetlists += o.updatedSetlists; emptySetlists += o.emptySetlists; missing += o.missing
    }
}

/// Eén wachtrij voor alle manieren van importeren: knop, AirDrop, "Openen in" en bestanden via de kabel.
@MainActor
final class ImportCenter: ObservableObject {
    static let shared = ImportCenter()

    @Published var busy = false
    @Published var progress = (done: 0, total: 0)
    @Published var report: ImportReport?

    private var pending: [URL] = []
    private var task: Task<Void, Never>?
    private var announce = false

    /// AirDrop levert meerdere bestanden los aan; even wachten zodat het één import met één overzicht wordt.
    func enqueue(_ urls: [URL], announceProblems: Bool = true) {
        pending += urls.filter { u in !pending.contains { $0.standardizedFileURL == u.standardizedFileURL } }
        announce = announce || announceProblems
        guard task == nil, !pending.isEmpty else { return }
        task = Task {
            while !pending.isEmpty {
                try? await Task.sleep(for: .milliseconds(700))
                await runBatch()
            }
            task = nil
        }
    }

    private func runBatch() async {
        let urls = pending; pending = []
        let showProblems = announce; announce = false
        busy = true; progress = (0, 0)
        var importer = Library.shared.makeImporter()
        importer.progress = { done, total in
            Task { @MainActor in ImportCenter.shared.progress = (done, total) }
        }
        let ready = importer
        let outcome = await Task.detached(priority: .userInitiated) { () -> ImportOutcome in
            var i = ready
            return i.run(urls)
        }.value
        let r = Library.shared.apply(outcome)
        // Alleen onze eigen kopieën opruimen, nooit het origineel van de gebruiker
        let docs = URL.documentsDirectory.standardizedFileURL.resolvingSymlinksInPath().path + "/"
        for u in Set(r.consumed) where u.resolvingSymlinksInPath().path.hasPrefix(docs) {
            try? FileManager.default.removeItem(at: u)
        }
        busy = false
        if r.hasNews || (showProblems && r.hasProblems) {
            if report != nil { report!.merge(r) } else { report = r }
        }
    }

    /// Haalt bestanden binnen die via AirDrop of met de kabel (Finder) in de map van de app zijn gezet.
    func scanDropFolder() {
        let docs = URL.documentsDirectory
        let files = FileManager.default.enumerator(at: docs, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])?
            .compactMap { $0 as? URL }
            .filter { ["pdf", "zip", "stl"].contains($0.pathExtension.lowercased()) }
            // Wordt het bestand misschien nog gekopieerd? Dan de volgende keer.
            .filter { -((try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate?.timeIntervalSinceNow ?? -99) > 2 } ?? []
        if !files.isEmpty { enqueue(files, announceProblems: false) }
    }
}
