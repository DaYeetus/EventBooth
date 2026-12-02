import UIKit
import Vision

/// Instellingen van het event (tab Gezichtsfilters op de website)
struct FaceFilterSettings: Codable, Equatable {
    var enabled: Bool = false
    var filters: [String] = []        // leeg = allemaal
    var allowNone: Bool = true
    var title: String = "Kies je filter"

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? false
        filters = (try? c.decode([String].self, forKey: .filters)) ?? []
        allowNone = (try? c.decode(Bool.self, forKey: .allowNone)) ?? true
        title = (try? c.decode(String.self, forKey: .title)) ?? "Kies je filter"
    }
}

/// Oortjes, hoedjes, neusjes… op gezichten zetten. Zelfde plaatsing als de website en de DSLR-app (facefilters.js):
///   E = afstand tussen de ogen; omhoog = loodrecht op de lijn tussen de ogen
///   ankers: eyes, nose, mouth, forehead (ogen + 1,1 E omhoog), head (ogen + 1,9 E omhoog)
///   onderdeel: breedte = width × E, draaipunt (pivot) op het anker, verschoven met up × E, gedraaid met het hoofd
enum FaceFilters {
    struct Part: Decodable { let img: String; let anchor: String; let width: CGFloat; let pivot: [CGFloat]; let up: CGFloat? }
    struct Filter: Decodable { let id: String; let name: String; let parts: [Part] }

    /// Ankers van één gezicht, in pixels (oorsprong linksboven)
    struct Face {
        var E: CGFloat
        var angle: CGFloat
        var up: CGPoint
        var points: [String: CGPoint]
    }

    static let all: [Filter] = {
        guard let url = Bundle.main.url(forResource: "facefilters", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let list = try? JSONDecoder().decode([Filter].self, from: data) else { return [] }
        return list
    }()

    private static var imageCache: [String: CGImage] = [:]
    private static let lock = NSLock()

    static func image(_ name: String) -> CGImage? {
        lock.lock(); defer { lock.unlock() }
        if let c = imageCache[name] { return c }
        let base = (name as NSString).deletingPathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: "png"),
              let img = UIImage(contentsOfFile: url.path)?.cgImage else { return nil }
        imageCache[name] = img
        return img
    }

    static func filter(_ id: String) -> Filter? { all.first { $0.id == id } }

    static func thumbnail(_ id: String) -> UIImage? {
        guard let url = Bundle.main.url(forResource: "thumb_\(id.isEmpty ? "geen" : id)", withExtension: "png") else { return nil }
        return UIImage(contentsOfFile: url.path)
    }

    /// Filters die gasten mogen kiezen (in de volgorde van de catalogus)
    /// Gezichtsfilters tijdelijk uit (worden verbeterd). Op true zetten om ze weer te gebruiken.
    static let live = false

    static func choices(_ s: FaceFilterSettings?) -> [Filter] {
        guard live, let s, s.enabled else { return [] }
        return s.filters.isEmpty ? all : all.filter { s.filters.contains($0.id) }
    }

    // MARK: Gezichten zoeken

    static func detect(_ image: CGImage) -> [Face] {
        let req = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: image, orientation: .up, options: [:])
        try? handler.perform([req])
        let size = CGSize(width: image.width, height: image.height)
        return (req.results ?? []).compactMap { face(from: $0, size: size) }
    }

    private static func center(_ r: VNFaceLandmarkRegion2D?, _ size: CGSize) -> CGPoint? {
        guard let r, r.pointCount > 0 else { return nil }
        let pts = r.pointsInImage(imageSize: size)
        var x: CGFloat = 0, y: CGFloat = 0
        for p in pts { x += p.x; y += p.y }
        // Vision: oorsprong linksonder → omzetten naar linksboven
        return CGPoint(x: x / CGFloat(pts.count), y: size.height - y / CGFloat(pts.count))
    }

    private static func face(from obs: VNFaceObservation, size: CGSize) -> Face? {
        guard let lm = obs.landmarks,
              let a = center(lm.leftEye, size), let b = center(lm.rightEye, size) else { return nil }
        let eL = a.x <= b.x ? a : b, eR = a.x <= b.x ? b : a      // links/rechts zoals in het beeld
        let E = hypot(eR.x - eL.x, eR.y - eL.y)
        guard E > 4 else { return nil }
        let angle = atan2(eR.y - eL.y, eR.x - eL.x)
        let up = CGPoint(x: sin(angle), y: -cos(angle))
        let M = CGPoint(x: (eL.x + eR.x) / 2, y: (eL.y + eR.y) / 2)
        let down = CGPoint(x: -up.x, y: -up.y)
        let nose = center(lm.nose, size) ?? CGPoint(x: M.x + down.x * E * 0.75, y: M.y + down.y * E * 0.75)
        let mouth = center(lm.innerLips, size) ?? center(lm.outerLips, size) ?? CGPoint(x: M.x + down.x * E * 1.25, y: M.y + down.y * E * 1.25)
        return Face(E: E, angle: angle, up: up, points: [
            "eyes": M, "nose": nose, "mouth": mouth,
            "forehead": CGPoint(x: M.x + up.x * E * 1.1, y: M.y + up.y * E * 1.1),
            "head": CGPoint(x: M.x + up.x * E * 1.9, y: M.y + up.y * E * 1.9),
        ])
    }

    // MARK: Tekenen

    /// Filter tekenen in een CGContext met de oorsprong linksboven (zoals UIGraphicsImageRenderer)
    static func draw(_ filterId: String, faces: [Face], in ctx: CGContext) {
        guard let f = filter(filterId) else { return }
        for fc in faces {
            for p in f.parts {
                guard let img = image(p.img), let at = fc.points[p.anchor], p.pivot.count == 2 else { continue }
                let w = p.width * fc.E, h = w * CGFloat(img.height) / CGFloat(img.width)
                let x = at.x + fc.up.x * (p.up ?? 0) * fc.E, y = at.y + fc.up.y * (p.up ?? 0) * fc.E
                ctx.saveGState()
                ctx.translateBy(x: x, y: y)
                ctx.rotate(by: fc.angle)
                // CGContext.draw tekent met y omhoog: lokaal omdraaien zodat het plaatje rechtop staat
                ctx.translateBy(x: -p.pivot[0] * w, y: -p.pivot[1] * h + h)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
                ctx.restoreGState()
            }
        }
    }

    /// Filter op een beeld zetten (gezichten zoeken + tekenen)
    static func apply(_ filterId: String, to image: CGImage, faces known: [Face]? = nil) -> CGImage {
        let faces = known ?? detect(image)
        guard !faces.isEmpty else { return image }
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return image }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Oorsprong naar linksboven
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(filterId, faces: faces, in: ctx)
        return ctx.makeImage() ?? image
    }

    static func apply(_ filterId: String, to photo: UIImage) -> UIImage {
        guard let ci = GreenScreen.ciImage(photo),
              let cg = GreenScreen.context.createCGImage(ci, from: ci.extent) else { return photo }
        return UIImage(cgImage: apply(filterId, to: cg))
    }

    static func apply(_ filterId: String, frames: [CGImage]) -> [CGImage] {
        var last: [Face] = []
        return frames.map { f in
            var faces = detect(f)
            if faces.isEmpty { faces = last } else { last = faces }   // even kwijt: vorige plek gebruiken
            return apply(filterId, to: f, faces: faces)
        }
    }
}
