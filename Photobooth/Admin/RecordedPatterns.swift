import UIKit

/// Echte opnames van de ingebouwde loopjes (gefilmd van de ring, zelfde als op de website):
/// LEDPatterns.png heeft per beeld één rij van 96 LEDs, LEDPatterns.json zegt per loopje [eerste rij, aantal rijen].
final class RecordedPatterns {
    static let shared = RecordedPatterns()
    static let fps = 10.0
    static let width = 96

    private(set) var index: [Int: (start: Int, count: Int)] = [:]
    private var pixels: [UInt8] = []      // RGBA

    private init() {
        if let url = Bundle.main.url(forResource: "LEDPatterns", withExtension: "json"),
           let data = try? Data(contentsOf: url),
           let raw = try? JSONSerialization.jsonObject(with: data) as? [String: [Int]] {
            for (k, v) in raw where v.count == 2 { if let n = Int(k) { index[n] = (v[0], v[1]) } }
        }
        if let url = Bundle.main.url(forResource: "LEDPatterns", withExtension: "png"),
           let img = UIImage(contentsOfFile: url.path)?.cgImage {
            let w = img.width, h = img.height
            var buf = [UInt8](repeating: 0, count: w * h * 4)
            let ok = buf.withUnsafeMutableBytes { p -> Bool in
                guard let ctx = CGContext(data: p.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                return true
            }
            if ok && w == Self.width { pixels = buf }
        }
    }

    var numbers: [Int] { index.keys.sorted() }
    func has(_ n: Int) -> Bool { index[n] != nil && !pixels.isEmpty }

    /// Kleuren van `n` LEDs op tijd t; snelheid 3 = de snelheid tijdens het filmen
    func leds(_ pattern: Int, t: Double, speed: Int, n N: Int) -> [RingColor?]? {
        guard let e = index[pattern], !pixels.isEmpty else { return nil }
        let rate = pow(1.35, Double(speed - 3))
        let f = (t * Self.fps * rate).truncatingRemainder(dividingBy: Double(e.count))
        let f0 = Int(f), f1 = (f0 + 1) % e.count, u = f - Double(f0)
        return (0..<N).map { k in
            let x = min(Self.width - 1, k * Self.width / N)
            let a = ((e.start + f0) * Self.width + x) * 4, b = ((e.start + f1) * Self.width + x) * 4
            guard b + 2 < pixels.count, a + 2 < pixels.count else { return nil }
            func ch(_ i: Int) -> Double { Double(pixels[a + i]) + (Double(pixels[b + i]) - Double(pixels[a + i])) * u }
            let r = ch(0), g = ch(1), bl = ch(2)
            return r + g + bl < 18 ? nil : RingColor(r: r, g: g, b: bl)
        }
    }
}
