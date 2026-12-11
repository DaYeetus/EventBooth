import Foundation
import Network

/// Status van de printer zoals de printserver (DNP WCM+ / CUPS) die via IPP doorgeeft:
/// storingen (papier op, lint op, papierstoring, klep open …) en eventueel het aantal prints dat nog op de rol zit.
struct PrinterHealth: Equatable {
    var state: Int = 0                     // 3 = klaar, 4 = bezig, 5 = gestopt
    var reasons: [String] = []             // printer-state-reasons, bijv. "media-empty-error"
    var message: String = ""               // printer-state-message (tekst van de printserver)
    var markerLevels: [Int] = []           // marker-levels (resterende prints/procent, -1/-2/-3 = onbekend)
    var markerNames: [String] = []
    var markerMessage: String = ""         // bijv. "56 native prints remaining on 6x8 media"
    var alerts: [String] = []              // printer-alert-description
    // Uit de WCM+ zelf (UiHub): de echte printerstatus
    var wcmCode: Int? = nil                // printerStatus-code van DNP
    var wcmText: String = ""               // tekst bij die code (uit de WCM-vertalingen)
    var wcmSeverity: Int = 0               // 0 = in orde
    var media: String = ""                 // bijv. "6x8"
    var mediaRemaining: Int? = nil
    var lifeCounter: Int? = nil
    var at = Date()

    /// Gegevens van de WCM+ erbij zetten (eerste printer in de lijst)
    mutating func merge(wcm p: [String: Any]) {
        func int(_ k: String) -> Int? {
            if let n = p[k] as? Int { return n }
            if let n = p[k] as? Double { return Int(n) }
            if let s = p[k] as? String { return Int(s.filter(\.isNumber)) }
            return nil
        }
        wcmCode = int("printerStatus")
        wcmSeverity = int("severity") ?? 0
        media = (p["media"] as? String) ?? (p["media"].map { "\($0)" } ?? "")
        mediaRemaining = int("mediaRemaining")
        lifeCounter = int("lifeCounter")
        let txt = wcmCode.flatMap { WCMHub.statusTexts[String($0)] } ?? (p["status"] as? String) ?? ""
        wcmText = txt.isEmpty ? (wcmCode.map { "statuscode \($0)" } ?? "") : txt
    }

    /// Nog prints op de rol (uit de tekst van de printserver of het voorraadniveau), nil = onbekend
    var remaining: Int? {
        if let n = mediaRemaining { return n }
        let texts = [markerMessage, message] + alerts
        for t in texts {
            if let r = t.range(of: #"(\d+)\s*(native\s+)?prints?\s+remaining"#, options: [.regularExpression, .caseInsensitive]),
               let n = Int(t[r].components(separatedBy: CharacterSet.decimalDigits.inverted).first { !$0.isEmpty } ?? "") {
                return n
            }
            if let r = t.range(of: #"remaining[^0-9]{0,20}(\d+)"#, options: [.regularExpression, .caseInsensitive]),
               let n = Int(t[r].components(separatedBy: CharacterSet.decimalDigits.inverted).last { !$0.isEmpty } ?? "") {
                return n
            }
        }
        return nil
    }

    struct Problem: Equatable { let code: String; let level: String; let text: String }

    /// Begrijpelijke storingen. Codes volgens IPP (RFC 8011 / PWG 5100.9), plus de teksten van DNP zelf.
    var problems: [Problem] {
        var out: [Problem] = []
        func add(_ code: String, _ level: String, _ text: String) {
            if !out.contains(where: { $0.code == code }) { out.append(Problem(code: code, level: level, text: text)) }
        }
        for raw in reasons {
            let r = raw.lowercased()
            if r == "none" || r.hasSuffix("-report") { continue }
            let warn = r.hasSuffix("-warning")
            let base = r.replacingOccurrences(of: #"-(error|warning|report)$"#, with: "", options: .regularExpression)
            switch base {
            case "media-empty", "media-needed": add("printer_paper_out", "error", "Printpapier op")
            case "media-low": add("printer_paper_low", "warning", "Printpapier bijna op")
            case "media-jam", "jam", "input-tray-missing": add("printer_jam", "error", "Papierstoring in de printer")
            case "marker-supply-empty", "toner-empty", "marker-supply-missing": add("printer_ribbon_out", "error", "Lint (ribbon) op of ontbreekt")
            case "marker-supply-low", "toner-low": add("printer_ribbon_low", "warning", "Lint (ribbon) bijna op")
            case "door-open", "cover-open", "interlock-open": add("printer_door", "error", "Klep van de printer staat open")
            case "output-area-full", "output-tray-missing": add("printer_output", "warning", "Opvangbak vol of niet geplaatst")
            case "offline", "connecting-to-device", "shutdown": add("printer_disconnected", "error", "Printer niet aangesloten of uit (printserver ziet hem niet)")
            case "paused", "stopped", "moving-to-paused": add("printer_paused", "error", "Printer staat op pauze op de printserver")
            case "cups-missing-filter", "cups-insecure-filter": break
            default:
                let t = message.isEmpty ? raw : message
                add("printer_other", warn ? "warning" : "error", "Printer meldt: \(t)")
            }
        }
        // Status van de WCM+ (DNP): op code, precies één melding. Als die er is, geldt alleen die.
        if let c = wcmCode {
            switch c {
            case 1, 17: break                                                   // klaar / bezig met printen
            case 4: add("printer_paper_out", "error", "Printpapier op")
            case 8: add("printer_jam", "error", "Papierfout (rol verkeerd geplaatst of storing)")
            case 9: add("printer_jam", "error", "Papierstoring in de printer")
            case 5, 20: add("printer_ribbon_out", "error", "Lint (ribbon) op")
            case 7: add("printer_ribbon_out", "error", "Lint (ribbon) storing")
            case 6: add("printer_door", "error", "Klep van de printer staat open")
            case 19: add("printer_door", "error", "Papierlade van de printer staat open")
            case 10: add("printer_other", "error", "Snijafvalbakje vol of niet geplaatst")
            case 16: add("printer_disconnected", "error", "Printer uit of niet aangesloten op de printserver")
            case 18: add("printer_other", "error", "Verkeerde rol of lint geplaatst")
            case 13: add("printer_other", "error", "Systeemfout in de printer")
            default: if wcmSeverity != 0 { add("printer_other", "error", "Printer meldt: \(wcmText)") }
            }
            if let n = mediaRemaining, n <= 20, out.isEmpty {
                add("printer_paper_low", "warning", "Nog \(n) prints op de rol")
            }
            return out
        }
        // DNP geeft soms alleen een tekst (bijv. "Paper End", "Ribbon End", "Paper Jam", "Cover Open")
        let m = (message + " " + alerts.joined(separator: " ")).lowercased()
        if m.contains("paper end") || m.contains("media end") || m.contains("paper out") { add("printer_paper_out", "error", "Printpapier op") }
        if m.contains("ribbon end") || m.contains("ribbon out") || m.contains("no ribbon") { add("printer_ribbon_out", "error", "Lint (ribbon) op of ontbreekt") }
        if m.contains("jam") { add("printer_jam", "error", "Papierstoring in de printer") }
        if m.contains("cover open") || m.contains("door open") { add("printer_door", "error", "Klep van de printer staat open") }
        if m.contains("ribbon error") || m.contains("data error") || m.contains("head") && m.contains("error") {
            add("printer_other", "error", "Printer meldt: \(message)")
        }
        if let n = remaining, n <= 20, !out.contains(where: { $0.code == "printer_paper_out" }) {
            add("printer_paper_low", "warning", n == 0 ? "Printpapier op" : "Nog \(n) prints op de rol")
        }
        return out
    }

    /// Korte tekst voor in de app
    var summary: String {
        let p = problems
        if !p.isEmpty { return p.map(\.text).joined(separator: " · ") }
        var s = wcmCode == 17 || state == 4 ? "Bezig met printen" : (state == 5 && wcmCode == nil ? "Gestopt" : "Klaar")
        if let n = remaining { s += " · nog \(n) prints op de rol" }
        return s
    }
}

enum PrinterStatusProbe {
    /// Alles wat over storingen en voorraad gaat
    static let wanted = ["printer-state", "printer-state-reasons", "printer-state-message", "printer-is-accepting-jobs",
                         "queued-job-count", "marker-names", "marker-levels", "marker-low-levels", "marker-high-levels",
                         "marker-message", "marker-types", "marker-colors", "printer-alert", "printer-alert-description",
                         "printer-supply", "printer-supply-description", "media-ready", "printer-make-and-model",
                         "printer-info", "printer-up-time", "printer-state-change-time"]

    /// Get-Printer-Attributes. `all` = alles wat de printserver weet (alleen voor in het logboek).
    static func fetch(_ t: DirectIPP.Target, all: Bool = false, op: UInt16 = 0x000B, attributes: [String]? = nil, timeout: Double = 8) async -> [String: [String]]? {
        let conn = NWConnection(to: t.endpoint, using: DirectIPP.parameters(tls: t.tls))
        let box = Box()
        return await withCheckedContinuation { cont in
            let once = PrintCallbacks.Once()
            func finish(_ r: [String: [String]]?) {
                guard once.fire() else { return }
                conn.cancel()
                cont.resume(returning: r)
            }
            func receive() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data { box.data.append(data) }
                    if let body = httpBody(box.data, complete: isComplete || error != nil) {
                        finish(parse(body))
                        return
                    }
                    if isComplete || error != nil { finish(nil); return }
                    receive()
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    var host = "localhost"
                    var port: UInt16 = 631
                    if case let .hostPort(h, p)? = conn.currentPath?.remoteEndpoint {
                        switch h {
                        case .ipv4(let a): host = "\(a)"
                        case .ipv6(let a): host = "[\("\(a)".split(separator: "%").first ?? "")]"
                        case .name(let n, _): host = n
                        @unknown default: break
                        }
                        port = p.rawValue
                    }
                    let hostField = t.hostHeader ?? "\(host):\(port)"
                    let uriHost = t.hostHeader.map { $0.contains(":") ? $0 : "\($0):\(port)" } ?? "\(host):\(port)"
                    let uri = "\(t.tls ? "ipps" : "ipp")://\(uriHost)/\(t.resource)"
                    let body = request(uri: uri, op: op, attributes: attributes ?? (all ? ["all"] : wanted))
                    var head = "POST /\(t.resource) HTTP/1.1\r\nHost: \(hostField)\r\nContent-Type: application/ipp\r\n"
                    head += "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { err in
                        if err != nil { finish(nil) }
                    })
                    receive()
                case .failed, .cancelled: finish(nil)
                case .waiting: finish(nil)
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    private final class Box: @unchecked Sendable { var data = Data() }

    static func request(uri: String, op: UInt16 = 0x000B, attributes: [String]) -> Data {
        var d = Data([0x02, 0x00, UInt8(op >> 8), UInt8(op & 0xFF), 0x00, 0x00, 0x00, 0x02])   // IPP 2.0, Get-Printer-Attributes
        d.append(0x01)
        func attr(_ tag: UInt8, _ name: String, _ value: String) {
            let n = Data(name.utf8), v = Data(value.utf8)
            d.append(tag)
            d.append(UInt8(n.count >> 8)); d.append(UInt8(n.count & 0xFF)); d.append(n)
            d.append(UInt8(v.count >> 8)); d.append(UInt8(v.count & 0xFF)); d.append(v)
        }
        attr(0x47, "attributes-charset", "utf-8")
        attr(0x48, "attributes-natural-language", "en")
        attr(0x45, "printer-uri", uri)
        attr(0x42, "requesting-user-name", "Photobooth")
        for (i, a) in attributes.enumerated() { attr(0x44, i == 0 ? "requested-attributes" : "", a) }
        d.append(0x03)
        return d
    }

    /// HTTP-antwoord compleet? Dan de IPP-body (zonder chunks), anders nil.
    static func httpBody(_ data: Data, complete: Bool) -> Data? {
        guard let sep = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<sep.lowerBound], as: UTF8.self).lowercased()
        if head.hasPrefix("http/1.1 100") || head.hasPrefix("http/1.0 100") {
            return httpBody(Data(data[sep.upperBound...]), complete: complete)
        }
        guard head.split(separator: " ").dropFirst().first == "200" else { return complete ? Data() : Data() }
        let raw = Data(data[sep.upperBound...])
        if head.contains("transfer-encoding: chunked") {
            var out = Data(), i = raw.startIndex
            while true {
                guard let le = raw[i...].range(of: Data("\r\n".utf8)) else { return complete ? out : nil }
                let sizeText = String(decoding: raw[i..<le.lowerBound], as: UTF8.self).split(separator: ";").first ?? ""
                guard let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else { return complete ? out : nil }
                if size == 0 { return out }
                let start = le.upperBound
                guard raw.distance(from: start, to: raw.endIndex) >= size + 2 else { return complete ? out : nil }
                let end = raw.index(start, offsetBy: size)
                out.append(raw[start..<end])
                i = raw.index(end, offsetBy: 2)
            }
        }
        if let cl = head.split(separator: "\r\n").first(where: { $0.hasPrefix("content-length:") }),
           let n = Int(cl.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) {
            return raw.count >= n ? Data(raw.prefix(n)) : (complete ? raw : nil)
        }
        return complete ? raw : nil
    }

    /// IPP-antwoord → naam: waarden (als tekst). Collecties worden als "{...}" samengevat.
    static func parse(_ body: Data) -> [String: [String]]? {
        let b = [UInt8](body)
        guard b.count >= 8 else { return nil }
        var out: [String: [String]] = [:]
        var i = 8, last = "", depth = 0
        while i < b.count {
            let tag = b[i]; i += 1
            if tag == 0x03 { break }
            if tag < 0x10 { continue }                          // groep-scheiding
            guard i + 2 <= b.count else { break }
            let nl = Int(b[i]) << 8 | Int(b[i + 1]); i += 2
            guard i + nl + 2 <= b.count else { break }
            let name = String(decoding: b[i..<i + nl], as: UTF8.self); i += nl
            let vl = Int(b[i]) << 8 | Int(b[i + 1]); i += 2
            guard i + vl <= b.count else { break }
            let v = Array(b[i..<i + vl]); i += vl
            if tag == 0x34 { if depth == 0 && !name.isEmpty { last = name }; if depth == 0 { out[last, default: []].append("{…}") }; depth += 1; continue }
            if tag == 0x37 { depth = max(0, depth - 1); continue }
            if depth > 0 { continue }
            if !name.isEmpty { last = name }
            let value: String
            switch tag {
            case 0x21, 0x23: value = v.count == 4 ? String(Int32(bitPattern: UInt32(v[0]) << 24 | UInt32(v[1]) << 16 | UInt32(v[2]) << 8 | UInt32(v[3]))) : "?"
            case 0x22: value = (v.first ?? 0) != 0 ? "true" : "false"
            case 0x10, 0x12, 0x13: value = "(geen)"
            case 0x30: value = String(decoding: v, as: UTF8.self).replacingOccurrences(of: "\0", with: "")
            case 0x31: value = "(datum)"
            case 0x33: value = v.count == 8 ? "\(Int32(bitPattern: UInt32(v[0]) << 24 | UInt32(v[1]) << 16 | UInt32(v[2]) << 8 | UInt32(v[3])))-\(Int32(bitPattern: UInt32(v[4]) << 24 | UInt32(v[5]) << 16 | UInt32(v[6]) << 8 | UInt32(v[7])))" : "?"
            case 0x35, 0x36:   // tekst/naam met taal
                if v.count >= 4 {
                    let ll = Int(v[0]) << 8 | Int(v[1])
                    let off = 2 + ll
                    if v.count >= off + 2 {
                        let tl = Int(v[off]) << 8 | Int(v[off + 1])
                        value = String(decoding: v[(off + 2)..<min(v.count, off + 2 + tl)], as: UTF8.self)
                    } else { value = "?" }
                } else { value = "?" }
            default: value = String(decoding: v, as: UTF8.self)
            }
            out[last, default: []].append(value)
        }
        return out
    }

    static func health(from a: [String: [String]]) -> PrinterHealth {
        var h = PrinterHealth()
        h.state = Int(a["printer-state"]?.first ?? "") ?? 0
        h.reasons = a["printer-state-reasons"] ?? []
        h.message = (a["printer-state-message"] ?? []).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        h.markerLevels = (a["marker-levels"] ?? []).compactMap { Int($0) }
        h.markerNames = a["marker-names"] ?? []
        h.markerMessage = (a["marker-message"] ?? []).joined(separator: " ")
        h.alerts = a["printer-alert-description"] ?? []
        return h
    }
}
