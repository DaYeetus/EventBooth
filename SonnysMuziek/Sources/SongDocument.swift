import PDFKit
import UIKit

/// Een geopende songtekst: de PDF plus per pagina het gebied waar echt iets staat.
/// iPad en tv delen hetzelfde document, zodat beide precies dezelfde indeling hebben.
final class SongDocument: @unchecked Sendable {
    struct Page {
        var size: CGSize
        /// Zichtbaar deel in paginapunten, oorsprong linksboven
        var crop: CGRect
    }

    let songID: UUID
    let pages: [Page]
    private let pdf: PDFDocument
    /// PDFKit wordt altijd vanaf deze ene queue gebruikt
    private static let queue = DispatchQueue(label: "pdf", qos: .userInitiated)
    /// Ruimte tussen pagina's, als deel van de breedte
    private static let gap: CGFloat = 0      // pagina's sluiten aan: één doorlopende tekst

    private init(songID: UUID, pdf: PDFDocument, pages: [Page]) {
        self.songID = songID; self.pdf = pdf; self.pages = pages
    }

    static func load(_ url: URL, songID: UUID, trim: Bool) async -> SongDocument? {
        await withCheckedContinuation { c in
            queue.async { c.resume(returning: open(url, songID: songID, trim: trim)) }
        }
    }

    static func open(_ url: URL, songID: UUID, trim: Bool) -> SongDocument? {
        guard let pdf = PDFDocument(url: url), pdf.pageCount > 0 else { return nil }
        var pages: [Page] = []
        for i in 0..<pdf.pageCount {
            guard let p = pdf.page(at: i) else { return nil }
            let size = displaySize(p)
            let full = CGRect(origin: .zero, size: size)
            pages.append(Page(size: size, crop: trim ? (contentRect(p, size: size) ?? full) : full))
        }
        // Zelfde linker- en rechterkant op alle even grote pagina's, anders verspringt de lettergrootte
        if trim, let first = pages.first, pages.allSatisfy({ abs($0.size.width - first.size.width) < 1 }) {
            let x0 = pages.map(\.crop.minX).min()!, x1 = pages.map(\.crop.maxX).max()!
            for i in pages.indices { pages[i].crop.origin.x = x0; pages[i].crop.size.width = x1 - x0 }
        }
        return SongDocument(songID: songID, pdf: pdf, pages: pages)
    }

    private static func displaySize(_ p: PDFPage) -> CGSize {
        let b = p.bounds(for: .cropBox).size
        return p.rotation % 180 == 0 ? b : CGSize(width: b.height, height: b.width)
    }

    /// Plaats van elke pagina onder elkaar bij deze breedte
    func frames(width: CGFloat) -> [CGRect] {
        var y: CGFloat = 0
        return pages.map { p in
            let h = width * p.crop.height / p.crop.width
            defer { y += h + width * Self.gap }
            return CGRect(x: 0, y: y, width: width, height: h)
        }
    }

    func render(_ index: Int, pixelWidth: CGFloat, completion: @escaping (UIImage) -> Void) {
        Self.queue.async { [self] in
            guard let image = renderNow(index, pixelWidth: pixelWidth) else { return }
            DispatchQueue.main.async { completion(image) }
        }
    }

    func renderNow(_ index: Int, pixelWidth: CGFloat) -> UIImage? {
        guard let page = pdf.page(at: index) else { return nil }
        return Self.draw(page, size: pages[index].size, crop: pages[index].crop, pixelWidth: pixelWidth)
    }

    private static func draw(_ page: PDFPage, size: CGSize, crop: CGRect, pixelWidth: CGFloat) -> UIImage {
        let s = pixelWidth / crop.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1; format.opaque = true; format.preferredRange = .standard
        let px = CGSize(width: pixelWidth.rounded(), height: max(1, (crop.height * s).rounded()))
        return UIGraphicsImageRenderer(size: px, format: format).image { r in
            let c = r.cgContext
            c.setFillColor(UIColor.white.cgColor)
            c.fill(CGRect(origin: .zero, size: px))
            c.translateBy(x: -crop.minX * s, y: (size.height - crop.minY) * s)
            c.scaleBy(x: s, y: -s)
            page.draw(with: .cropBox, to: c)
        }
    }

    /// Zoekt waar op de pagina iets staat, zodat witte randen weg kunnen en de tekst groter wordt.
    private static func contentRect(_ page: PDFPage, size: CGSize) -> CGRect? {
        let full = CGRect(origin: .zero, size: size)
        guard let cg = draw(page, size: size, crop: full, pixelWidth: 300).cgImage else { return nil }
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 255, count: w * h)
        let ok = px.withUnsafeMutableBytes { buf -> Bool in
            guard let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            c.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        var x0 = w, x1 = -1, y0 = h, y1 = -1
        for y in 0..<h { for x in 0..<w where px[y * w + x] < 225 {
            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
        } }
        guard x1 >= x0 else { return nil }
        let k = size.width / CGFloat(w), pad = size.width * 0.025
        let r = CGRect(x: CGFloat(x0) * k, y: CGFloat(y0) * k, width: CGFloat(x1 - x0 + 1) * k, height: CGFloat(y1 - y0 + 1) * k)
            .insetBy(dx: -pad, dy: -pad).intersection(full)
        // Korte regels niet opblazen: minstens 55% van de paginabreedte laten zien, en nooit minder dan een strook hoog
        var out = r
        let minW = size.width * 0.55
        if out.width < minW { out.size.width = minW; out.origin.x = min(out.origin.x, size.width - minW) }
        return out.height < 10 ? nil : out
    }
}
