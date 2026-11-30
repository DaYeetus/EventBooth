import Foundation
import UIKit

/// Ontwerp van de demostand (zonder code): startscherm en printje.
/// Volgorde: eigen keuze op deze iPad > van de website (door de developer ingesteld) > ingebouwd.
enum DemoDesign {
    enum Source: String { case own = "demo-own", server = "demo-srv" }

    static func dir(_ source: Source) -> URL {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(source.rawValue, isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func info(_ source: Source) -> [String: Any] {
        guard let data = try? Data(contentsOf: dir(source).appendingPathComponent("info.json")),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return obj
    }

    static func save(_ info: [String: Any], _ source: Source) {
        if let data = try? JSONSerialization.data(withJSONObject: info) {
            try? data.write(to: dir(source).appendingPathComponent("info.json"), options: .atomic)
        }
    }

    static func hasOwn(_ kind: String) -> Bool { info(.own)[kind] != nil }

    // MARK: Eigen ontwerp op deze iPad

    /// Startscherm (foto of mp4) opslaan; geeft een foutmelding terug of nil
    static func setOwnStart(data: Data, isVideo: Bool, textColor: String, showOverlay: Bool) -> String? {
        if !isVideo, UIImage(data: data) == nil { return "Dit bestand is geen foto." }
        var info = info(.own)
        removeFile(info["start"], .own)
        let file = "start-\(Int(Date().timeIntervalSince1970)).\(isVideo ? "mp4" : "jpg")"
        var out = data
        if !isVideo, let img = UIImage(data: data), let jpg = img.jpegData(compressionQuality: 0.9) { out = jpg }
        do { try out.write(to: dir(.own).appendingPathComponent(file)) } catch { return "Opslaan mislukt." }
        info["start"] = ["file": file, "mime": isVideo ? "video/mp4" : "image/jpeg", "size": out.count,
                         "text_color": textColor, "show_overlay": showOverlay]
        save(info, .own)
        return nil
    }

    /// Printje (PNG met doorzichtige vakken) opslaan; geeft (melding, ok) terug
    static func setOwnStrip(data: Data) -> (String, Bool) {
        guard let img = UIImage(data: data), let cg = img.cgImage else { return ("Dit bestand is geen afbeelding.", false) }
        guard let layout = detectLayout(cg) else {
            return ("Geen doorzichtige fotovakken gevonden. Gebruik een PNG waarin de plekken voor de foto's doorzichtig zijn.", false)
        }
        var info = info(.own)
        removeFile(info["strip"], .own)
        let file = "strip-\(Int(Date().timeIntervalSince1970)).png"
        do { try data.write(to: dir(.own).appendingPathComponent(file)) } catch { return ("Opslaan mislukt.", false) }
        info["strip"] = ["file": file, "mime": "image/png", "size": data.count, "width": cg.width, "height": cg.height, "layout": layout]
        save(info, .own)
        let n = (layout["photos"] as? [Any])?.count ?? 0
        return ("Printje ingesteld: \(layout["format"] as? String ?? "") met \(n) \(n == 1 ? "foto" : "foto's") ✓", true)
    }

    static func resetOwn(_ kind: String) {
        var info = info(.own)
        removeFile(info[kind], .own)
        info[kind] = nil
        save(info, .own)
    }

    private static func removeFile(_ part: Any?, _ source: Source) {
        if let p = part as? [String: Any], let f = p["file"] as? String {
            try? FileManager.default.removeItem(at: dir(source).appendingPathComponent(f))
        }
    }

    // MARK: Van de website

    /// Haalt het demo-ontwerp van de website op (werkt zonder code). true = er is iets veranderd.
    static func refreshFromServer(serverURL: String) async -> Bool {
        let base = serverURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: base + "/api/v1/demo"),
              let res = try? await URLSession.shared.data(from: url),
              (res.1 as? HTTPURLResponse)?.statusCode == 200,
              let j = try? JSONSerialization.jsonObject(with: res.0) as? [String: Any] else { return false }
        let version = j["version"] as? String ?? ""
        if (info(.server)["version"] as? String) == version { return false }
        let d = dir(.server)
        for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] {
            try? FileManager.default.removeItem(at: f)
        }
        var info: [String: Any] = ["version": version]
        for kind in ["start", "strip"] {
            guard var part = j[kind] as? [String: Any], let u = (part["url"] as? String).flatMap(URL.init(string:)) else { continue }
            guard let got = try? await URLSession.shared.data(from: u), (got.1 as? HTTPURLResponse)?.statusCode == 200 else { return false }
            let fileData = got.0
            let mime = part["mime"] as? String ?? "image/jpeg"
            let file = "\(kind)-\(version).\(mime == "video/mp4" ? "mp4" : mime == "image/png" ? "png" : "jpg")"
            try? fileData.write(to: d.appendingPathComponent(file))
            part["file"] = file
            part["url"] = nil
            info[kind] = part
        }
        save(info, .server)
        return true
    }

    // MARK: Fotovakken herkennen (zelfde regels als de website)

    static func detectLayout(_ cg: CGImage) -> [String: Any]? {
        let iw = cg.width, ih = cg.height
        let ratio = Double(iw) / Double(ih)
        let formats: [(String, String, Double, Int, Int)] = [
            ("2x6", "portrait", 1.0 / 3.0, 600, 1800), ("4x6", "portrait", 2.0 / 3.0, 1200, 1800), ("4x6", "landscape", 1.5, 1800, 1200)]
        guard let best = formats.min(by: { abs(log(ratio / $0.2)) < abs(log(ratio / $1.2)) }) else { return nil }

        let w = min(400, iw), h = max(1, Int((Double(w) / ratio).rounded()))
        var px = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        let n = w * h
        var mask = [Bool](repeating: false, count: n)
        for i in 0..<n where px[i * 4 + 3] < 128 { mask[i] = true }   // rij 0 = bovenkant (CGContext-buffer)

        var seen = [Bool](repeating: false, count: n)
        var holes: [(x: Double, y: Double, w: Double, h: Double)] = []
        var stack: [Int] = []
        for i in 0..<n where mask[i] && !seen[i] {
            var area = 0, minX = w, minY = h, maxX = 0, maxY = 0
            stack.append(i); seen[i] = true
            while let p = stack.popLast() {
                let x = p % w, y = p / w
                area += 1
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
                for q in [x > 0 ? p - 1 : -1, x < w - 1 ? p + 1 : -1, y > 0 ? p - w : -1, y < h - 1 ? p + w : -1] where q >= 0 && mask[q] && !seen[q] {
                    seen[q] = true; stack.append(q)
                }
            }
            let bw = maxX - minX + 1, bh = maxY - minY + 1
            let fill = Double(area) / Double(bw * bh)
            if Double(area) >= Double(n) * 0.004, Double(area) <= Double(n) * 0.7, fill >= 0.55, Double(bw) >= Double(w) * 0.03, Double(bh) >= Double(h) * 0.03 {
                holes.append((Double(minX) / Double(w), Double(minY) / Double(h), Double(bw) / Double(w), Double(bh) / Double(h)))
            }
        }
        guard !holes.isEmpty else { return nil }

        // Leesvolgorde: rijen van boven naar beneden, binnen een rij van links naar rechts
        let (LW, LH) = (best.3, best.4)
        let bleed = Int((Double(LW) * 0.006).rounded())
        var slots = holes.map { hh -> [String: Int] in
            ["x": Int((hh.x * Double(LW)).rounded()) - bleed, "y": Int((hh.y * Double(LH)).rounded()) - bleed,
             "w": Int((hh.w * Double(LW)).rounded()) + 2 * bleed, "h": Int((hh.h * Double(LH)).rounded()) + 2 * bleed]
        }
        slots.sort { $0["y"]! < $1["y"]! }
        var rows: [[[String: Int]]] = []
        var rowTop = 0, rowH = 0
        for s in slots {
            if !rows.isEmpty, Double(s["y"]! - rowTop) < Double(min(s["h"]!, rowH)) * 0.5 {
                rows[rows.count - 1].append(s)
            } else {
                rows.append([s]); rowTop = s["y"]!; rowH = s["h"]!
            }
        }
        let ordered = rows.flatMap { $0.sorted { $0["x"]! < $1["x"]! } }.prefix(6)
        let photos: [[String: Any]] = ordered.enumerated().map { i, s in
            ["x": s["x"]!, "y": s["y"]!, "w": s["w"]!, "h": s["h"]!, "shot": i + 1, "radius": 0]
        }
        return ["format": best.0, "orientation": best.1, "width": LW, "height": LH, "photos": photos]
    }
}
