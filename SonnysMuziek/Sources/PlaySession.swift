import Combine
import PencilKit
import SwiftUI

/// Wat de iPad laat zien, in delen van de paginabreedte. De tv gebruikt dezelfde linkerbovenhoek.
struct Viewport: Equatable {
    var x: CGFloat = 0
    var y: CGFloat = 0
    var zoom: CGFloat = 1
}

struct DrawingChange {
    var song: UUID
    var page: Int
    var drawing: PKDrawing
    weak var source: UIView?
}

/// Wat er nu gespeeld wordt. Gedeeld door het iPad-scherm en de tv.
@MainActor
final class PlaySession: ObservableObject {
    static let shared = PlaySession()

    @Published private(set) var isActive = false
    @Published private(set) var entries: [SetlistEntry] = []
    @Published private(set) var index = 0
    /// Nummer dat tussendoor is opgezocht, buiten de setlist om
    @Published private(set) var detour: UUID?
    @Published private(set) var listName: String?
    @Published private(set) var document: SongDocument?
    @Published private(set) var loadFailed = false
    @Published var drawingMode = false
    /// Telt aanrakingen van de tekst, om het verbergen van de balken uit te stellen
    @Published private(set) var touches = 0
    /// Richting van de laatste wissel, voor de animatie
    @Published private(set) var forward = true
    /// Hoogte gedeeld door breedte van het tekstvlak op de tv; nil als er geen tv is
    @Published var tvAspect: CGFloat? { didSet { updateIdleTimer() } }

    let viewport = CurrentValueSubject<Viewport, Never>(Viewport())
    let scroll = PassthroughSubject<Int, Never>()
    let drawingChanged = PassthroughSubject<DrawingChange, Never>()
    private var loading: Task<Void, Never>?

    var currentSongID: UUID? { detour ?? listSongID }
    var listSongID: UUID? { entries.indices.contains(index) ? entries[index].songID : nil }
    var previousID: UUID? { entries.indices.contains(index - 1) ? entries[index - 1].songID : nil }
    var nextID: UUID? { entries.indices.contains(index + 1) ? entries[index + 1].songID : nil }

    func play(_ list: [SetlistEntry], at start: Int, name: String?) {
        guard list.indices.contains(start) else { return }
        entries = list; index = start; listName = name; detour = nil
        isActive = true; forward = true
        open(); updateIdleTimer()
    }

    func touched() { touches += 1 }

    func go(to i: Int) {
        guard entries.indices.contains(i) else { return }
        forward = detour != nil ? false : i >= index
        detour = nil; index = i
        open()
    }

    func next() { if detour != nil { go(to: index) } else { go(to: index + 1) } }
    func previous() { if detour != nil { go(to: index) } else { go(to: index - 1) } }

    /// Speel tussendoor een ander nummer; de plek in de setlist blijft bewaard
    func playDetour(_ id: UUID) {
        if id == listSongID { if detour != nil { go(to: index) }; return }
        detour = id; forward = true
        open()
    }

    func close() {
        loading?.cancel()
        isActive = false; drawingMode = false; document = nil; detour = nil
        updateIdleTimer()
    }

    func reload() { if isActive { open() } }

    private func open() {
        guard let id = currentSongID else { return }
        drawingMode = false
        loadFailed = false
        loading?.cancel()
        loading = Task {
            let doc = await SongDocument.load(Library.shared.pdfURL(id), songID: id, trim: UserDefaults.standard.bool(forKey: Pref.trim))
            guard !Task.isCancelled, id == currentSongID, isActive else { return }
            viewport.send(Viewport())
            document = doc
            loadFailed = doc == nil
        }
    }

    private func updateIdleTimer() {
        UIApplication.shared.isIdleTimerDisabled = isActive || tvAspect != nil
    }
}
