import Combine
import PencilKit
import SwiftUI

/// Scrollbare songtekst. Op en neer vegen = scrollen, links/rechts vegen of aan de zijkant tikken = ander nummer,
/// in het midden tikken = balken tonen of verbergen.
struct SongScroller: UIViewRepresentable {
    var document: SongDocument
    var showsDrawings: Bool
    var drawing: Bool
    var tvAspect: CGFloat?
    var onTap: () -> Void

    func makeUIView(context: Context) -> SongScrollView { SongScrollView(document: document, drawings: showsDrawings) }
    func updateUIView(_ v: SongScrollView, context: Context) {
        v.onTap = onTap
        v.tvAspect = tvAspect
        v.setDrawing(drawing)
    }
    static func dismantleUIView(_ v: SongScrollView, coordinator: ()) { v.setDrawing(false); v.stop() }
}

final class SongScrollView: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private let pages: SongPagesView
    private let picker = PKToolPicker()
    private var lastSize = CGSize.zero
    private var relayouting = false
    private var isDrawing = false
    private var stopped = false
    private var bag = Set<AnyCancellable>()
    private var gestures: [UIGestureRecognizer] = []
    var onTap: () -> Void = {}
    var tvAspect: CGFloat? { didSet { if tvAspect != oldValue { updateInset() } } }

    init(document: SongDocument, drawings: Bool) {
        pages = SongPagesView(document: document, drawings: drawings)
        super.init(frame: .zero)
        picker.overrideUserInterfaceStyle = .light; picker.colorUserInterfaceStyle = .light      // papier is altijd wit
        addSubview(pages)
        delegate = self
        backgroundColor = .black
        contentInsetAdjustmentBehavior = .never
        minimumZoomScale = 1; maximumZoomScale = 3
        alwaysBounceVertical = true
        indicatorStyle = .black
        accessibilityIdentifier = "songtekst"

        for d in [UISwipeGestureRecognizer.Direction.left, .right] {
            let g = UISwipeGestureRecognizer(target: self, action: #selector(swiped))
            g.direction = d; g.delegate = self
            addGestureRecognizer(g); gestures.append(g)
        }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        addGestureRecognizer(tap); gestures.append(tap)

        PlaySession.shared.scroll.sink { [weak self] dir in self?.step(dir) }.store(in: &bag)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Tijdens de wisselanimatie bestaat het oude nummer nog even; dat mag de tv niet meer aansturen.
    func stop() { stopped = true; bag.removeAll() }

    @objc private func swiped(_ g: UISwipeGestureRecognizer) {
        guard zoomScale < 1.05 else { return }
        if g.direction == .left { PlaySession.shared.next() } else { PlaySession.shared.previous() }
    }
    @objc private func tapped(_ g: UITapGestureRecognizer) {
        // Positie op het scherm, niet in de gescrolde tekst
        let x = (g.location(in: self).x - bounds.minX) / max(1, bounds.width)
        // Ingezoomd tik je makkelijk per ongeluk aan de rand, dan alleen de balken
        if zoomScale < 1.05 && x < Self.edge { PlaySession.shared.previous() }
        else if zoomScale < 1.05 && x > 1 - Self.edge { PlaySession.shared.next() }
        else { onTap() }
    }
    /// Deel van de breedte dat aan beide kanten als bladerknop werkt
    private static let edge: CGFloat = 0.2
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g is UISwipeGestureRecognizer && other === panGestureRecognizer
    }

    func setDrawing(_ on: Bool) {
        guard on != isDrawing else { return }
        isDrawing = on
        // Met één vinger tekenen, met twee vingers scrollen
        panGestureRecognizer.minimumNumberOfTouches = on ? 2 : 1
        gestures.forEach { $0.isEnabled = !on }
        pages.setEditing(on, picker: picker)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.size != lastSize, bounds.width > 0, bounds.height > 0 else { return }
        let first = lastSize == .zero
        let keep = first ? Viewport() : current(width: lastSize.width)
        lastSize = bounds.size
        relayouting = true
        zoomScale = 1
        let h = pages.layoutPages(width: bounds.width)
        pages.frame = CGRect(x: 0, y: 0, width: bounds.width, height: h)
        contentSize = pages.frame.size
        updateInset()
        zoomScale = keep.zoom
        let w = bounds.width * keep.zoom
        contentOffset = CGPoint(x: keep.x * w, y: min(keep.y * w, maxY))
        relayouting = false
        changed(rerender: true)
    }

    private func current(width: CGFloat) -> Viewport {
        let w = width * zoomScale
        return Viewport(x: max(0, contentOffset.x / w), y: max(0, contentOffset.y / w), zoom: zoomScale)
    }

    /// De tv is minder hoog dan de iPad. Extra ruimte onderaan zorgt dat ook het einde
    /// van de tekst op de tv te halen is, zelfs als de hele pagina al op de iPad past.
    private func updateInset() {
        guard bounds.width > 0 else { return }
        let tvHeight = tvAspect.map { $0 * bounds.width } ?? bounds.height
        contentInset.bottom = max(0, bounds.height - tvHeight)
        if !relayouting { changed(rerender: false) }
    }

    private var maxY: CGFloat { max(0, contentSize.height + contentInset.bottom - bounds.height) }

    private func step(_ direction: Int) {
        let visible = min(bounds.height, tvAspect.map { $0 * bounds.width } ?? .infinity)
        let y = min(maxY, max(0, contentOffset.y + CGFloat(direction) * visible * 0.75))
        setContentOffset(CGPoint(x: contentOffset.x, y: y), animated: true)
    }

    private func changed(rerender: Bool) {
        guard !stopped, bounds.width > 0 else { return }
        PlaySession.shared.viewport.send(current(width: bounds.width))
        let scale = traitCollection.displayScale * (rerender ? zoomScale : 1)
        pages.update(visible: convert(bounds, to: pages), scale: scale)
    }

    func scrollViewWillBeginDragging(_ s: UIScrollView) { PlaySession.shared.touched() }
    func scrollViewDidEndDragging(_ s: UIScrollView, willDecelerate: Bool) { PlaySession.shared.touched() }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { pages }
    func scrollViewDidScroll(_ s: UIScrollView) { if !relayouting { changed(rerender: false) } }
    func scrollViewDidZoom(_ s: UIScrollView) { if !relayouting { changed(rerender: false) } }
    func scrollViewDidEndZooming(_ s: UIScrollView, with view: UIView?, atScale scale: CGFloat) { changed(rerender: true) }
}
