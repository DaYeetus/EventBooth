import CoreImage
import CoreMedia
import UIKit

/// Instellingen van het event (tab Greenscreen op de website)
struct GreenScreenSettings: Codable, Equatable {
    var enabled: Bool = false
    var keyColor: String = ""        // leeg = automatisch uit de bovenrand
    var sensitivity: Int = 50
    var softness: Int = 40
    var spill: Int = 70
    var title: String = "Kies je achtergrond"

    // JSON gebruikt key_color; de app decodeert met .convertFromSnakeCase → keyColor
    enum CodingKeys: String, CodingKey {
        case enabled, sensitivity, softness, spill, title, keyColor
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
        keyColor = (try? c.decode(String.self, forKey: .keyColor)) ?? ""
        sensitivity = (try? c.decode(Int.self, forKey: .sensitivity)) ?? 50
        softness = (try? c.decode(Int.self, forKey: .softness)) ?? 40
        spill = (try? c.decode(Int.self, forKey: .spill)) ?? 70
        title = (try? c.decode(String.self, forKey: .title)) ?? "Kies je achtergrond"
    }
}

/// Groen vervangen door een achtergrond. Zelfde rekenregels als de website en de DSLR-app (chroma.js):
///   dominantie = g − max(r, b); x = dominantie / dominantie van de sleutelkleur
///   x ≤ t0 → blijft staan, x ≥ t1 → achtergrond, daartussen zachte overgang; groene gloed: g −= spill × dominantie
enum GreenScreen {
    static let context = CIContext(options: [.cacheIntermediates: false])
    static let defaultKey = SIMD3<Float>(0, 177, 64) / 255

    // MARK: Sleutelkleur

    static func key(from hex: String) -> SIMD3<Float>? {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
        return SIMD3(Float((v >> 16) & 0xff), Float((v >> 8) & 0xff), Float(v & 0xff)) / 255
    }

    /// Gemiddelde kleur van de bovenste 12% (daar zit bijna altijd alleen het doek)
    static func autoKey(_ image: CIImage) -> SIMD3<Float> {
        let e = image.extent
        let band = CGRect(x: e.minX, y: e.maxY - e.height * 0.12, width: e.width, height: e.height * 0.12)  // CI: y omhoog
        guard let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: image, kCIInputExtentKey: CIVector(cgRect: band)])?.outputImage
        else { return defaultKey }
        var px = [UInt8](repeating: 0, count: 4)
        context.render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
        let k = SIMD3(Float(px[0]), Float(px[1]), Float(px[2])) / 255
        return (k.y > k.x + 0.06 && k.y > k.z + 0.06) ? k : defaultKey
    }

    // MARK: Kleurtabel (CIColorCube) — wordt per sleutelkleur + instellingen één keer gemaakt

    private static let cubeSize = 48
    private static var cubeCache: (String, Data)?
    private static let cubeLock = NSLock()

    private static func cube(key: SIMD3<Float>, settings gs: GreenScreenSettings) -> Data {
        let id = "\(Int(key.x * 255))-\(Int(key.y * 255))-\(Int(key.z * 255))-\(gs.sensitivity)-\(gs.softness)-\(gs.spill)"
        cubeLock.lock(); defer { cubeLock.unlock() }
        if let c = cubeCache, c.0 == id { return c.1 }
        let k = max(0.12, key.y - max(key.x, key.z))
        let t1 = 0.75 - Float(gs.sensitivity) * 0.005
        let t0 = max(0.02, t1 - 0.02 - Float(gs.softness) * 0.005)
        let span = max(0.001, t1 - t0)
        let spill = Float(gs.spill) / 100
        let n = cubeSize
        var values = [Float](repeating: 0, count: n * n * n * 4)
        var i = 0
        for bi in 0..<n {
            let b = Float(bi) / Float(n - 1)
            for gi in 0..<n {
                let g = Float(gi) / Float(n - 1)
                for ri in 0..<n {
                    let r = Float(ri) / Float(n - 1)
                    let dom = g - max(r, b)
                    var a: Float = 1
                    var gg = g
                    if dom > 0 {
                        let x = dom / k
                        if x >= t1 { a = 0 } else if x > t0 { let t = (x - t0) / span; a = 1 - t * t * (3 - 2 * t) }
                        gg = g - spill * dom
                    }
                    values[i] = r * a; values[i + 1] = gg * a; values[i + 2] = b * a; values[i + 3] = a   // voorvermenigvuldigd
                    i += 4
                }
            }
        }
        let data = values.withUnsafeBufferPointer { Data(buffer: $0) }
        cubeCache = (id, data)
        return data
    }

    // MARK: Samenvoegen

    /// Foto (CIImage) met de achtergrond eronder; `key` nil = sleutelkleur uit instelling of automatisch
    static func composite(_ photo: CIImage, background: CIImage, settings gs: GreenScreenSettings, key: SIMD3<Float>?) -> (CIImage, SIMD3<Float>) {
        let k = key ?? Self.key(from: gs.keyColor) ?? autoKey(photo)
        let f = CIFilter(name: "CIColorCubeWithColorSpace")!
        f.setValue(cubeSize, forKey: "inputCubeDimension")
        f.setValue(cube(key: k, settings: gs), forKey: "inputCubeData")
        f.setValue(CGColorSpace(name: CGColorSpace.sRGB), forKey: "inputColorSpace")
        f.setValue(photo, forKey: kCIInputImageKey)
        let keyed = (f.outputImage ?? photo).cropped(to: photo.extent)
        return (keyed.composited(over: cover(background, in: photo.extent)), k)
    }

    /// Achtergrond vullend (cover) in een rechthoek
    static func cover(_ bg: CIImage, in rect: CGRect) -> CIImage {
        let e = bg.extent
        guard e.width > 0, e.height > 0 else { return CIImage(color: .black).cropped(to: rect) }
        let s = max(rect.width / e.width, rect.height / e.height)
        let scaled = bg.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY).scaledBy(x: s, y: s))
        let dx = rect.minX + (rect.width - e.width * s) / 2, dy = rect.minY + (rect.height - e.height * s) / 2
        return scaled.transformed(by: CGAffineTransform(translationX: dx, y: dy)).cropped(to: rect)
    }

    /// UIImage → CIImage met de juiste stand (camera-foto's hebben vaak een draai-vlag)
    static func ciImage(_ image: UIImage) -> CIImage? {
        if let ci = image.ciImage { return ci }
        guard let cg = image.cgImage else { return nil }
        let o: CGImagePropertyOrientation
        switch image.imageOrientation {
        case .up: o = .up
        case .down: o = .down
        case .left: o = .left
        case .right: o = .right
        case .upMirrored: o = .upMirrored
        case .downMirrored: o = .downMirrored
        case .leftMirrored: o = .leftMirrored
        case .rightMirrored: o = .rightMirrored
        @unknown default: o = .up
        }
        let ci = CIImage(cgImage: cg).oriented(o)
        return ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
    }

    /// Foto bewerken; geeft de nieuwe foto en de gebruikte sleutelkleur terug
    static func apply(_ photo: UIImage, background: UIImage, settings gs: GreenScreenSettings, key: SIMD3<Float>?) -> (UIImage, SIMD3<Float>?) {
        guard let p = ciImage(photo), let b = ciImage(background) else { return (photo, key) }
        let (out, k) = composite(p, background: b, settings: gs, key: key)
        guard let cg = context.createCGImage(out, from: p.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) else { return (photo, key) }
        return (UIImage(cgImage: cg), k)
    }

    /// Beelden van GIF/boomerang bewerken (zelfde sleutelkleur voor alle beelden)
    static func apply(frames: [CGImage], background: UIImage, settings gs: GreenScreenSettings) -> [CGImage] {
        guard let b = ciImage(background) else { return frames }
        var key: SIMD3<Float>?
        return frames.map { frame in
            let p = CIImage(cgImage: frame)
            let (out, k) = composite(p, background: b, settings: gs, key: key)
            key = k
            return context.createCGImage(out, from: p.extent, format: .RGBA8, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)) ?? frame
        }
    }
}

/// Live-beeld met effecten: vervangen achtergrond en/of gezichtsfilter (verkleind, ± 15 beelden per seconde)
final class LiveKeyer: FrameSink {
    private let background: CIImage?
    private let settings: GreenScreenSettings
    private let filter: String?
    private let onFrame: (CGImage) -> Void
    private var key: SIMD3<Float>?
    private var last = Date.distantPast
    private var cachedBg: (CGRect, CIImage)?
    private var faces: [FaceFilters.Face] = []
    private var frameNo = 0

    init(background: UIImage?, settings: GreenScreenSettings?, filter: String?, onFrame: @escaping (CGImage) -> Void) {
        self.background = background.flatMap { GreenScreen.ciImage($0) }
        self.settings = settings ?? GreenScreenSettings()
        self.filter = (filter?.isEmpty ?? true) ? nil : filter
        self.onFrame = onFrame
    }

    func handle(_ sample: CMSampleBuffer, isAudio: Bool) {
        guard !isAudio, Date().timeIntervalSince(last) > 0.06, let buf = CMSampleBufferGetImageBuffer(sample) else { return }
        last = Date()
        var img = CIImage(cvPixelBuffer: buf)
        let side = max(img.extent.width, img.extent.height)
        if side > 960 {
            let s = 960 / side
            img = img.transformed(by: CGAffineTransform(scaleX: s, y: s))
        }
        img = img.transformed(by: CGAffineTransform(translationX: -img.extent.minX, y: -img.extent.minY))
        var out = img
        if let background {
            // Achtergrond één keer op maat maken (scheelt rekenwerk per beeld)
            let bg: CIImage
            if let c = cachedBg, c.0 == img.extent { bg = c.1 } else {
                let scaled = GreenScreen.cover(background, in: img.extent)
                let cg = GreenScreen.context.createCGImage(scaled, from: img.extent)
                bg = cg.map { CIImage(cgImage: $0) } ?? scaled
                cachedBg = (img.extent, bg)
            }
            let (o, k) = GreenScreen.composite(img, background: bg, settings: settings, key: key)
            key = k
            out = o
        }
        guard var cg = GreenScreen.context.createCGImage(out, from: img.extent) else { return }
        if let filter {
            // Gezichten om het andere beeld zoeken; tussendoor de vorige plek gebruiken
            frameNo += 1
            if frameNo % 2 == 1 { faces = FaceFilters.detect(cg) }
            cg = FaceFilters.apply(filter, to: cg, faces: faces)
        }
        onFrame(cg)
    }
}
