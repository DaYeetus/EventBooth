import UIKit
import CoreImage.CIFilterBuiltins

enum QRCode {
    /// Scherpe QR-code als afbeelding (zonder vervaging bij het opschalen).
    /// Met `logo` komt er een klein logo in het midden; de QR-code krijgt dan de hoogste
    /// foutcorrectie (H, 30%), zodat hij met het logo erover gewoon blijft scannen.
    static func image(for string: String, size: CGFloat = 600, logo: UIImage? = nil, logoFraction: CGFloat = 0.22) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = logo == nil ? "M" : "H"
        guard let output = filter.outputImage else { return nil }
        // Hele pixels per module, zodat de code scherp blijft
        let modules = output.extent.width
        let scale = max(1, (size / modules).rounded(.down))
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext().createCGImage(scaled, from: scaled.extent) else { return nil }
        let qr = UIImage(cgImage: cg)
        guard let logo else { return qr }

        let side = qr.size.width
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: qr.size, format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: qr.size))
            ctx.cgContext.interpolationQuality = .none
            qr.draw(in: CGRect(origin: .zero, size: qr.size))
            ctx.cgContext.interpolationQuality = .high

            // Wit vlak (afgerond) in het midden: standaard 22% van de breedte (instelbaar 14–30%)
            let box = (side * min(0.30, max(0.14, logoFraction))).rounded()
            let boxRect = CGRect(x: (side - box) / 2, y: (side - box) / 2, width: box, height: box)
            UIColor.white.setFill()
            UIBezierPath(roundedRect: boxRect, cornerRadius: box * 0.18).fill()

            // Logo passend (verhouding behouden) met een kleine witte rand
            let inner = boxRect.insetBy(dx: box * 0.1, dy: box * 0.1)
            let ls = logo.size
            guard ls.width > 0, ls.height > 0 else { return }
            let f = min(inner.width / ls.width, inner.height / ls.height)
            let w = ls.width * f, h = ls.height * f
            logo.draw(in: CGRect(x: inner.midX - w / 2, y: inner.midY - h / 2, width: w, height: h))
        }
    }
}
