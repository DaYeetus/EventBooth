import SwiftUI

/// Hoe de virtuele ring eruit moet zien. Zelfde regels als booth-ring.js op de website.
struct RingConfig: Equatable {
    var mode: String = "cycle"          // cycle | static | off | preview
    var colors: [String] = ["#ff2d75", "#ffb000", "#00c2ff"]   // "off" = gat/pauze (alleen bij preview)
    var cycleSeconds: Int = 2
    var brightness: Int = 5             // 0–6
    var effect: String = "rainbow"
    var speed: Int = 5                  // 1–10
    var pattern: Int? = nil             // ingebouwd loopje met echte opname
    var patternSpeed: Int = 3           // snelheid op de ring (0–6)

    /// Echte opname van een ingebouwd loopje
    static func recorded(_ n: Int, speed: Int, brightness: Int = 6) -> RingConfig {
        RingConfig(mode: "preview", brightness: brightness, pattern: n, patternSpeed: speed)
    }

    /// Voorbeeld van een ingebouwd loopje
    static func preview(_ p: LEDPreview, brightness: Int) -> RingConfig {
        RingConfig(mode: "preview", colors: p.colors, cycleSeconds: 2, brightness: brightness, effect: p.effect, speed: p.speed)
    }

    /// Wat de ring van een event op het startscherm doet
    static func event(_ s: LEDSettings, favorites: [APIClient.LEDFavorite]) -> RingConfig {
        if s.idleMode == "animation" {
            if RecordedPatterns.shared.has(s.animation) {
                return recorded(s.animation, speed: s.animationSpeed, brightness: s.idleBrightness)
            }
            let p = favorites.first { $0.number == s.animation }?.preview ?? LEDPreview()
            return preview(p, brightness: s.idleBrightness)
        }
        return RingConfig(mode: s.idleMode, colors: s.idleColors, cycleSeconds: s.cycleSeconds, brightness: s.idleBrightness)
    }
}

/// Voorbeeld van een ingebouwd loopje, zoals bewaard bij een favoriet
struct LEDPreview: Codable, Equatable, Hashable {
    var effect: String = "rainbow"
    var colors: [String] = ["#ff2d75", "#ffb000", "#00c2ff"]
    var speed: Int = 5

    static let effects: [(id: String, title: String)] = [
        ("rainbow", "Regenboog die rondloopt"),
        ("chase", "Looplicht (kleurvakken lopen rond)"),
        ("comet", "Komeet met staart"),
        ("fill", "Vullen (ring kleurt rond)"),
        ("fade", "Vervagen (hele ring)"),
        ("jump", "Wisselen (hele ring springt)"),
        ("breathe", "Ademen (aan-uit pulseren)"),
        ("twinkle", "Twinkelen (losse sterretjes)"),
    ]
}

/// De ovale LED-ring van de Salsa, op het scherm nagebootst.
struct VirtualRingView: View {
    var config: RingConfig
    var fps: Double = 30
    @State private var start = Date()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / fps)) { tl in
            Canvas { ctx, size in
                draw(ctx, size: size, t: max(0, tl.date.timeIntervalSince(start)))
            }
        }
        .aspectRatio(0.62, contentMode: .fit)
        .onChange(of: config) { _, _ in start = Date() }
        .accessibilityLabel("Voorbeeld van de LED-ring")
    }

    // MARK: Tekenen

    private static let N = 96

    private func stadium(_ r: CGRect) -> Path {
        Path(roundedRect: r, cornerRadius: r.width / 2, style: .circular)
    }

    /// Punt op de middenlijn; s = 0...1 rondom, bovenaan beginnend, met de klok mee
    private func point(_ c: CGPoint, _ w: CGFloat, _ h: CGFloat, _ s: Double) -> CGPoint {
        let r = w / 2, L = h - w, P = 2 * L + 2 * .pi * r
        var d = CGFloat((s.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1)) * P + .pi * r / 2
        d = d.truncatingRemainder(dividingBy: P)
        if d < L { return CGPoint(x: c.x + r, y: c.y - L / 2 + d) }
        d -= L
        if d < .pi * r { let a = d / r; return CGPoint(x: c.x + r * cos(a), y: c.y + L / 2 + r * sin(a)) }
        d -= .pi * r
        if d < L { return CGPoint(x: c.x - r, y: c.y + L / 2 - d) }
        d -= L
        let b = .pi + d / r
        return CGPoint(x: c.x + r * cos(b), y: c.y - L / 2 + r * sin(b))
    }

    private func draw(_ ctx: GraphicsContext, size: CGSize, t: Double) {
        let W = size.width, H = size.height
        let pad = W * 0.08
        let outer = CGRect(x: pad, y: pad, width: W - 2 * pad, height: H - 2 * pad)
        let w = outer.width
        let shell = w * 0.035, band = w * 0.085, gap = w * 0.03
        let bandOuter = outer.insetBy(dx: shell, dy: shell)
        let bandInner = bandOuter.insetBy(dx: band, dy: band)
        let screen = bandInner.insetBy(dx: gap, dy: gap)
        let level = config.mode == "off" ? 0 : Double(max(0, min(6, config.brightness))) / 6
        let alpha = 0.25 + 0.75 * level

        ctx.fill(stadium(outer), with: .color(Color(white: 0.955)))
        ctx.stroke(stadium(outer), with: .color(.black.opacity(0.25)), lineWidth: 1)

        var bandPath = stadium(bandOuter)
        bandPath.addPath(stadium(bandInner))
        ctx.fill(bandPath, with: .color(Color(red: 0.85, green: 0.85, blue: 0.87)), style: FillStyle(eoFill: true))

        let f: RingFrame = level > 0 ? RingFrame.compute(config, t: t, n: Self.N) : .uniform(nil)
        switch f {
        case .uniform(let c):
            if let c, let s = c.split, s.k > 0.01 {
                var g = ctx
                g.addFilter(.shadow(color: s.c.color.opacity(0.9 * level * s.k), radius: W * 0.08))
                g.fill(bandPath, with: .color(s.c.color.opacity(alpha * s.k)), style: FillStyle(eoFill: true))
                var g2 = ctx
                g2.addFilter(.shadow(color: s.c.color.opacity(0.6 * level * s.k), radius: W * 0.02))
                g2.fill(bandPath, with: .color(s.c.mix(.white, 0.35).color.opacity(alpha * 0.55 * s.k)), style: FillStyle(eoFill: true))
            }
        case .leds(let leds):
            let c = CGPoint(x: bandOuter.midX, y: bandOuter.midY)
            let mw = bandOuter.width - band, mh = bandOuter.height - band
            var g = ctx
            g.addFilter(.blur(radius: W * 0.012))
            for k in 0..<leds.count {
                guard let col = leds[k], let s = col.split, s.k >= 0.03 else { continue }
                let p1 = point(c, mw, mh, Double(k) / Double(leds.count))
                let p2 = point(c, mw, mh, (Double(k) + 1.12) / Double(leds.count))
                var seg = Path(); seg.move(to: p1); seg.addLine(to: p2)
                g.stroke(seg, with: .color(s.c.color.opacity(alpha * s.k)), lineWidth: band)
            }
            // scherpe laag eroverheen
            for k in 0..<leds.count {
                guard let col = leds[k], let s = col.split, s.k >= 0.03 else { continue }
                let p1 = point(c, mw, mh, Double(k) / Double(leds.count))
                let p2 = point(c, mw, mh, (Double(k) + 1.12) / Double(leds.count))
                var seg = Path(); seg.move(to: p1); seg.addLine(to: p2)
                ctx.stroke(seg, with: .color(s.c.color.opacity(alpha * s.k * 0.85)), lineWidth: band * 0.8)
            }
        }

        ctx.fill(stadium(screen), with: .linearGradient(
            Gradient(colors: [Color(red: 0.165, green: 0.165, blue: 0.19), Color(red: 0.08, green: 0.08, blue: 0.095)]),
            startPoint: CGPoint(x: 0, y: screen.minY), endPoint: CGPoint(x: 0, y: screen.maxY)))
    }
}

// MARK: Kleuren en effecten (zelfde rekenwerk als booth-ring.js)

struct RingColor: Equatable {
    var r: Double, g: Double, b: Double
    static let white = RingColor(r: 255, g: 255, b: 255)
    static let black = RingColor(r: 0, g: 0, b: 0)

    init(r: Double, g: Double, b: Double) { self.r = r; self.g = g; self.b = b }

    /// "#rrggbb"; "off" geeft nil (gat)
    static func parse(_ s: String) -> RingColor? {
        if s == "off" { return nil }
        let c = RGB(hex: s)
        return RingColor(r: Double(c.r), g: Double(c.g), b: Double(c.b))
    }

    func mix(_ o: RingColor, _ t: Double) -> RingColor {
        RingColor(r: r + (o.r - r) * t, g: g + (o.g - g) * t, b: b + (o.b - b) * t)
    }
    func scaled(_ k: Double) -> RingColor { RingColor(r: r * k, g: g * k, b: b * k) }

    /// Gedimde kleur -> volle kleur + doorzichtigheid
    var split: (c: RingColor, k: Double)? {
        let m = max(r, g, b)
        guard m > 0 else { return nil }
        return (RingColor(r: r * 255 / m, g: g * 255 / m, b: b * 255 / m), m / 255)
    }
    var color: Color { Color(red: r / 255, green: g / 255, blue: b / 255) }

    static func hue(_ h: Double) -> RingColor {
        func f(_ n: Double) -> Double {
            let k = (n + h * 12).truncatingRemainder(dividingBy: 12)
            return 255 * (0.5 - 0.5 * max(-1, min(k - 3, 9 - k, 1)))
        }
        return RingColor(r: f(0), g: f(8), b: f(4))
    }
}

enum RingFrame {
    case uniform(RingColor?)
    case leds([RingColor?])

    private static func hash(_ a: Double, _ b: Double) -> Double {
        let x = sin(a * 127.1 + b * 311.7) * 43758.5453
        return x - floor(x)
    }

    static func compute(_ cfg: RingConfig, t: Double, n N: Int) -> RingFrame {
        if let p = cfg.pattern, let leds = RecordedPatterns.shared.leds(p, t: t, speed: cfg.patternSpeed, n: N) {
            return .leds(leds)
        }
        let parsed = (cfg.colors.isEmpty ? ["#ffffff"] : cfg.colors).map(RingColor.parse)
        var real = parsed.compactMap { $0 }
        if real.isEmpty { real = [.white] }
        let cols = parsed
        let n = cols.count

        switch cfg.mode {
        case "off": return .uniform(nil)
        case "static": return .uniform(real[0])
        case "cycle":
            if cols.count == 1 { return .uniform(cols[0]) }
            let hold = Double(max(1, cfg.cycleSeconds))
            let fade = min(1.5, max(0.3, hold * 0.6))
            let period = max(hold, fade + 0.1)
            let i = Int(t / period) % n, u = t.truncatingRemainder(dividingBy: period)
            let from = cols[i] ?? .black, to = cols[(i + 1) % n] ?? .black
            return .uniform(u < fade ? from.mix(to, u / fade) : to)
        default: break
        }

        let sp = Double(max(1, min(10, cfg.speed)))
        var leds = [RingColor?](repeating: nil, count: N)
        switch cfg.effect {
        case "chase":
            let seg = max(2, Int((Double(N) / Double(n * max(1, Int((6.0 / Double(n)).rounded())))).rounded()))
            let off = t * sp * 4
            for k in 0..<N { leds[k] = cols[Int((Double(k) + off) / Double(seg)) % n] }
            return .leds(leds)
        case "comet":
            let tail = Double(N) / 5
            for j in 0..<real.count {
                let head = (t * sp * 5 + Double(j) * Double(N) / Double(real.count)).truncatingRemainder(dividingBy: Double(N))
                var k = 0.0
                while k < tail {
                    let p = Int(floor((head - k + Double(N)).truncatingRemainder(dividingBy: Double(N))))
                    let c = real[j].scaled(pow(1 - k / tail, 1.6))
                    if let e = leds[p], e.r + e.g + e.b >= c.r + c.g + c.b { } else { leds[p] = c }
                    k += 1
                }
            }
            return .leds(leds)
        case "fill":
            let phase = t * sp * 0.12, idx = Int(floor(phase)), frac = phase - floor(phase)
            let cur = cols[idx % n], prev = cols[(idx - 1 + n) % n]
            for k in 0..<N { leds[k] = Double(k) / Double(N) < frac ? cur : prev }
            return .leds(leds)
        case "fade":
            let per = 6 / sp, q = t / per, a = Int(floor(q)) % n
            return .uniform((cols[a] ?? .black).mix(cols[(a + 1) % n] ?? .black, q - floor(q)))
        case "jump":
            return .uniform(cols[Int(floor(t * sp / 3)) % n])
        case "breathe":
            let bp = 8 / sp, bq = t / bp, b = Int(floor(bq)) % real.count
            let lv = pow(sin(.pi * (bq - floor(bq))), 2)
            return .uniform(real[b].scaled(lv))
        case "twinkle":
            let tick = t * sp * 1.5
            for k in 0..<N {
                let h1 = hash(Double(k), 1) * 7
                let cycle = floor(tick + h1)
                let life = tick + h1 - cycle
                if hash(Double(k), cycle) > 0.72 {
                    leds[k] = real[Int(hash(Double(k), cycle + 3) * Double(real.count)) % real.count].scaled(sin(.pi * life))
                }
            }
            return .leds(leds)
        default:
            for k in 0..<N { leds[k] = .hue((Double(k) / Double(N) + t * sp * 0.025).truncatingRemainder(dividingBy: 1)) }
            return .leds(leds)
        }
    }
}
