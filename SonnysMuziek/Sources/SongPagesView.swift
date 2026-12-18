import Combine
import PencilKit
import UIKit

/// Alle pagina's van een nummer onder elkaar. Gebruikt op de iPad én op de tv.
final class SongPagesView: UIView {
    let document: SongDocument
    private(set) var pageViews: [PageView] = []
    private var bag = Set<AnyCancellable>()

    init(document: SongDocument, drawings: Bool) {
        self.document = document
        super.init(frame: .zero)
        backgroundColor = .white      // geen donkere naad tussen de pagina's
        for (i, p) in document.pages.enumerated() {
            let v = PageView(document: document, index: i, page: p)
            v.showsDrawing = drawings
            if drawings { v.drawing = Library.shared.drawing(document.songID, page: i) }
            pageViews.append(v); addSubview(v)
        }
        // Tekenen op de iPad is direct op de tv te zien
        PlaySession.shared.drawingChanged
            .filter { $0.song == document.songID }
            .sink { [weak self] change in
                guard let self, change.page < pageViews.count, change.source !== pageViews[change.page] else { return }
                pageViews[change.page].drawing = change.drawing
            }
            .store(in: &bag)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Geeft de totale hoogte terug
    func layoutPages(width: CGFloat) -> CGFloat {
        let frames = document.frames(width: width)
        for (v, f) in zip(pageViews, frames) where v.frame != f { v.frame = f }
        return frames.last?.maxY ?? 0
    }

    /// Laat alleen pagina's in de buurt van het zichtbare deel in het geheugen
    func update(visible: CGRect, scale: CGFloat) {
        let near = visible.insetBy(dx: 0, dy: -visible.height * 0.75)
        for v in pageViews {
            if v.frame.intersects(near) { v.activate(pixelWidth: min(3000, v.bounds.width * scale)) } else { v.deactivate() }
        }
    }

    func setEditing(_ on: Bool, picker: PKToolPicker) {
        pageViews.forEach { $0.setEditing(on, picker: picker) }
    }
}

final class PageView: UIView, PKCanvasViewDelegate {
    private let document: SongDocument
    private let index: Int
    private let page: SongDocument.Page
    private let imageView = UIImageView()
    private let inkView = UIImageView()
    private var canvas: PKCanvasView?
    private var rendered: CGFloat = 0
    private var loadingCanvas = false
    var showsDrawing = true

    /// In paginapunten, los van schermgrootte en weggesneden randen
    var drawing = PKDrawing() { didSet { if canvas == nil { renderInk() } } }

    init(document: SongDocument, index: Int, page: SongDocument.Page) {
        self.document = document; self.index = index; self.page = page
        super.init(frame: .zero)
        backgroundColor = .white
        clipsToBounds = true
        overrideUserInterfaceStyle = .light
        for v in [imageView, inkView] {
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(v)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    private var toView: CGAffineTransform {
        let s = bounds.width / page.crop.width
        return CGAffineTransform(scaleX: s, y: s).translatedBy(x: -page.crop.minX, y: -page.crop.minY)
    }

    func activate(pixelWidth: CGFloat) {
        guard pixelWidth > 0, pixelWidth > rendered * 1.05 else { return }
        rendered = pixelWidth
        document.render(index, pixelWidth: pixelWidth) { [weak self] image in
            guard let self, rendered == pixelWidth else { return }
            imageView.image = image
        }
        renderInk()
    }

    func deactivate() {
        guard rendered > 0 else { return }
        rendered = 0
        imageView.image = nil; inkView.image = nil
    }

    private func renderInk() {
        guard showsDrawing, rendered > 0, canvas == nil, !drawing.strokes.isEmpty else { inkView.image = nil; return }
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            inkView.image = drawing.image(from: page.crop, scale: rendered / page.crop.width)
        }
    }

    func setEditing(_ on: Bool, picker: PKToolPicker) {
        if on, canvas == nil {
            let c = PKCanvasView(frame: bounds)
            c.backgroundColor = .clear; c.isOpaque = false
            c.drawingPolicy = .anyInput
            c.isScrollEnabled = false
            c.overrideUserInterfaceStyle = .light
            c.delegate = self
            picker.addObserver(c)
            picker.setVisible(true, forFirstResponder: c)
            canvas = c
            addSubview(c)
            inkView.image = nil
            fillCanvas()
            if index == 0 { c.becomeFirstResponder() }
        } else if !on, let c = canvas {
            picker.setVisible(false, forFirstResponder: c)
            picker.removeObserver(c)
            c.resignFirstResponder()
            c.removeFromSuperview()
            canvas = nil
            renderInk()
        }
    }

    private func fillCanvas() {
        guard let canvas, bounds.width > 0 else { return }
        loadingCanvas = true
        canvas.frame = bounds
        canvas.drawing = drawing.transformed(using: toView)
        loadingCanvas = false
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let canvas, canvas.frame.size != bounds.size { fillCanvas() }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !loadingCanvas, canvasView.frame.size == bounds.size, bounds.width > 0 else { return }
        let d = canvasView.drawing.transformed(using: toView.inverted())
        // Een net gevulde, lege pagina hoeft niet opgeslagen te worden
        if d.strokes.isEmpty && drawing.strokes.isEmpty { return }
        drawing = d
        Library.shared.saveDrawing(d, for: document.songID, page: index)
        PlaySession.shared.drawingChanged.send(.init(song: document.songID, page: index, drawing: d, source: self))
    }
}
