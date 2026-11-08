import UIKit

/// Tekent de printlayout. Zelfde volgorde als de website (layout-render.js):
/// achtergrondkleur → achtergrondafbeelding → foto's → overlay → teksten.
struct StripRenderer {
    let layout: PrintLayout
    let background: UIImage?
    let overlay: UIImage?
    let fontNames: [Int: String]
    let eventName: String
    let eventDate: String?

    private var size: CGSize { CGSize(width: layout.width, height: layout.height) }

    private func format() -> UIGraphicsImageRendererFormat {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1          // 1 punt = 1 pixel = 1/300 inch
        f.opaque = true
        return f
    }

    /// Het ontwerp zoals in de editor (bij 2x6 dus één strip van 600 × 1800 px)
    func renderDesign(photos: [UIImage]) -> UIImage {
        UIGraphicsImageRenderer(size: size, format: format()).image { ctx in
            let full = CGRect(origin: .zero, size: size)
            UIColor(hex: layout.backgroundColor).setFill()
            ctx.fill(full)
            background?.draw(in: full)

            for slot in layout.photos {
                let rect = CGRect(x: slot.x, y: slot.y, width: slot.w, height: slot.h)
                ctx.cgContext.saveGState()
                UIBezierPath(roundedRect: rect, cornerRadius: CGFloat(slot.radius)).addClip()
                if !photos.isEmpty {
                    let img = photos[(slot.shot - 1) % photos.count]
                    img.draw(in: aspectFill(img.size, into: rect))
                } else {
                    UIColor.lightGray.setFill()
                    ctx.fill(rect)
                }
                ctx.cgContext.restoreGState()
            }

            overlay?.draw(in: full)

            for t in layout.texts { draw(text: t) }
        }
    }

    /// Wat er naar de printer gaat: altijd een 4x6 vel.
    /// 2x6: de strip twee keer naast elkaar (de printer snijdt in het midden).
    func printSheet(design: UIImage) -> UIImage {
        guard layout.format == "2x6" else { return design }
        let sheet = CGSize(width: 1200, height: 1800)
        return UIGraphicsImageRenderer(size: sheet, format: format()).image { _ in
            design.draw(in: CGRect(x: 0, y: 0, width: 600, height: 1800))
            design.draw(in: CGRect(x: 600, y: 0, width: 600, height: 1800))
        }
    }

    private func aspectFill(_ img: CGSize, into rect: CGRect) -> CGRect {
        guard img.width > 0, img.height > 0 else { return rect }
        let s = max(rect.width / img.width, rect.height / img.height)
        let w = img.width * s, h = img.height * s
        return CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
    }

    private func draw(text t: TextItem) {
        let content = t.text
            .replacingOccurrences(of: "{event}", with: eventName)
            .replacingOccurrences(of: "{date}", with: DateText.long(eventDate))
            .replacingOccurrences(of: "{datum}", with: DateText.long(eventDate))
        let lines = content.components(separatedBy: "\n")
        let baseSize = CGFloat(t.size)
        let fontName = t.fontAsset.flatMap { fontNames[$0] }
        let color = UIColor(hex: t.color)

        for (i, line) in lines.enumerated() {
            var font = fontName.flatMap { UIFont(name: $0, size: baseSize) } ?? UIFont.systemFont(ofSize: baseSize, weight: .regular)
            var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            var width = (line as NSString).size(withAttributes: attrs).width
            // Net als op de website: te lange regels worden smaller gemaakt zodat ze passen
            if width > CGFloat(t.w), width > 0 {
                font = font.withSize(baseSize * CGFloat(t.w) / width)
                attrs[.font] = font
                width = (line as NSString).size(withAttributes: attrs).width
            }
            let x: CGFloat
            switch t.align {
            case "left": x = CGFloat(t.x)
            case "right": x = CGFloat(t.x + t.w) - width
            default: x = CGFloat(t.x) + (CGFloat(t.w) - width) / 2
            }
            let y = CGFloat(t.y) + CGFloat(i) * baseSize * 1.2
            (line as NSString).draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
        }
    }
}

extension UIImage {
    /// JPEG, met de langste zijde maximaal `maxSide` pixels
    func jpeg(maxSide: CGFloat, quality: CGFloat = 0.88) -> Data? {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return jpegData(compressionQuality: quality) }
        let s = maxSide / longest
        let target = CGSize(width: (size.width * s).rounded(), height: (size.height * s).rounded())
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        f.opaque = true
        return UIGraphicsImageRenderer(size: target, format: f).image { _ in draw(in: CGRect(origin: .zero, size: target)) }
            .jpegData(compressionQuality: quality)
    }
}
