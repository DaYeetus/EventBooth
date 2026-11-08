import SwiftUI
import UIKit

struct RGB: Equatable {
    var r: UInt8
    var g: UInt8
    var b: UInt8

    init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r; self.g = g; self.b = b
    }

    /// Leest "#rrggbb"; ongeldige invoer wordt wit.
    init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else {
            self.init(r: 255, g: 255, b: 255)
            return
        }
        self.init(r: UInt8((v >> 16) & 0xFF), g: UInt8((v >> 8) & 0xFF), b: UInt8(v & 0xFF))
    }

    /// Lineaire overgang tussen twee kleuren (t = 0...1)
    func mix(_ other: RGB, _ t: Double) -> RGB {
        let t = max(0, min(1, t))
        func m(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) + (Double(b) - Double(a)) * t).rounded()) }
        return RGB(r: m(r, other.r), g: m(g, other.g), b: m(b, other.b))
    }
}

extension UIColor {
    convenience init(hex: String) {
        let c = RGB(hex: hex)
        self.init(red: CGFloat(c.r) / 255, green: CGFloat(c.g) / 255, blue: CGFloat(c.b) / 255, alpha: 1)
    }
}

extension Color {
    init(hex: String) {
        self.init(uiColor: UIColor(hex: hex))
    }
}

enum DateText {
    private static let months = ["januari", "februari", "maart", "april", "mei", "juni", "juli",
                                 "augustus", "september", "oktober", "november", "december"]

    /// "2026-12-12" -> "12 december 2026" (zelfde als op de website)
    static func long(_ iso: String?) -> String {
        guard let iso else { return "" }
        let p = iso.split(separator: "-")
        guard p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]), (1...12).contains(m) else { return iso }
        return "\(d) \(months[m - 1]) \(y)"
    }
}
