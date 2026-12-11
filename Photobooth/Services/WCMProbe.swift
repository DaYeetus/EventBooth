import Foundation
import Network

/// Verkenning van de webinterface van de DNP WCM+ (poort 80). De printerstatus (papier, lint, storingen)
/// zit niet in CUPS (dat is bij de WCM+ alleen een doorgeefluik naar /dev/null) maar in de eigen WCM-software.
/// Hier zoeken we uit welke adressen die webinterface gebruikt. Alleen lezen (GET), niets aanpassen.
enum WCMProbe {
    private final class Box: @unchecked Sendable { var data = Data() }

    /// Eenvoudige HTTP GET (poort 80). Geeft (statuscode, body) of nil.
    static func get(host: String, path: String, port: UInt16 = 80, timeout: Double = 8, maxBytes: Int = 3_000_000) async -> (Int, Data)? {
        guard let p = NWEndpoint.Port(rawValue: port) else { return nil }
        let tcp = NWProtocolTCP.Options()
        let params = NWParameters(tls: nil, tcp: tcp)
        params.prohibitedInterfaceTypes = [.cellular]
        let conn = NWConnection(host: NWEndpoint.Host(host), port: p, using: params)
        let box = Box()
        return await withCheckedContinuation { cont in
            let once = PrintCallbacks.Once()
            func finish(_ r: (Int, Data)?) {
                guard once.fire() else { return }
                conn.cancel()
                cont.resume(returning: r)
            }
            func parsed(complete: Bool) -> (Int, Data)? {
                guard let sep = box.data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
                let head = String(decoding: box.data[..<sep.lowerBound], as: UTF8.self)
                let code = Int(head.split(separator: " ").dropFirst().first ?? "") ?? 0
                let lower = head.lowercased()
                let raw = Data(box.data[sep.upperBound...])
                if lower.contains("transfer-encoding: chunked") {
                    // Zelfde logica als bij IPP: alleen klaar als de laatste chunk binnen is
                    var fake = Data("HTTP/1.1 200 OK\r\n".utf8)
                    fake.append(Data(head.split(separator: "\r\n").dropFirst().joined(separator: "\r\n").utf8))
                    fake.append(Data("\r\n\r\n".utf8)); fake.append(raw)
                    if let b = PrinterStatusProbe.httpBody(fake, complete: complete) { return (code, b) }
                    return nil
                }
                if let cl = lower.split(separator: "\r\n").first(where: { $0.hasPrefix("content-length:") }),
                   let n = Int(cl.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) {
                    return raw.count >= n ? (code, Data(raw.prefix(n))) : (complete ? (code, raw) : nil)
                }
                return complete ? (code, raw) : nil
            }
            func receive() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data { box.data.append(data) }
                    let done = isComplete || error != nil || box.data.count > maxBytes
                    if let r = parsed(complete: done) { finish(r); return }
                    if done { finish(nil); return }
                    receive()
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let req = "GET \(path) HTTP/1.1\r\nHost: \(host)\r\nAccept: */*\r\nUser-Agent: Photobooth\r\nConnection: close\r\n\r\n"
                    conn.send(content: Data(req.utf8), completion: .contentProcessed { if $0 != nil { finish(nil) } })
                    receive()
                case .failed, .cancelled, .waiting: finish(nil)
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish(nil) }
        }
    }

    private static func text(_ d: Data, max: Int) -> String {
        let s = String(decoding: d.prefix(max), as: UTF8.self)
        return s.replacingOccurrences(of: "\r", with: "")
    }

    private static func matches(_ pattern: String, in s: String, group: Int = 1) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { m in
            Range(m.range(at: group), in: s).map { String(s[$0]) }
        }
    }

    /// Eén keer per app-start: kijk wat de WCM-webinterface aanbiedt en zet dat in het printlog.
    static func explore(host: String) async {
        let log = PrintLog.shared
        guard let (code, body) = await get(host: host, path: "/") else {
            log.add("wcm", "webinterface \(host):80 niet bereikbaar")
            return
        }
        let html = text(body, max: 400_000)
        log.add("wcm", "GET / → HTTP \(code), \(body.count) bytes:\n" + text(body, max: 2500))

        // Scripts van de pagina doorzoeken op API-adressen
        var scripts = matches(#"<script[^>]+src=["']([^"']+)["']"#, in: html)
        scripts += matches(#"<link[^>]+href=["']([^"']+\.js[^"']*)["']"#, in: html)
        var found = Set<String>()
        for src in scripts.prefix(8) {
            let path = src.hasPrefix("http") ? (URL(string: src)?.path ?? src) : (src.hasPrefix("/") ? src : "/" + src)
            guard let (c, js) = await get(host: host, path: path, timeout: 12) else { log.add("wcm", "script \(path) niet op te halen"); continue }
            let s = text(js, max: 3_000_000)
            let apis = Set(matches(#"["'`](/?(?:api|hub|hubs|signalr|status|printer|printers|device|devices)[A-Za-z0-9/_\-.?=&{}$]*)["'`]"#, in: s))
            log.add("wcm", "script \(path) → HTTP \(c), \(js.count) bytes, \(apis.count) adressen")
            found.formUnion(apis)
            // Ook woorden rond papier/lint/storing (namen van velden in de antwoorden)
            let words = Set(matches(#"["']([A-Za-z]*(?:[Rr]ibbon|[Mm]edia|[Pp]aper|[Rr]emain|[Ee]rror|[Ss]tatus|[Cc]ounter|[Jj]am|[Cc]over)[A-Za-z]*)["']"#, in: s)).sorted()
            if !words.isEmpty { log.add("wcm", "velden in \(path): " + words.prefix(120).joined(separator: ", ")) }
        }
        if !found.isEmpty { log.add("wcm", "gevonden adressen:\n" + found.sorted().joined(separator: "\n")) }

        // Stukjes code rond de interessante plekken (SignalR-hub, printerstatus, tellers)
        if let main = scripts.first(where: { $0.contains("main") }) {
            let path = main.hasPrefix("/") ? main : "/" + main
            if let (_, js) = await get(host: host, path: path, timeout: 15) {
                let s = text(js, max: 4_000_000)
                let keys = ["withUrl(", ".on(\"", "invoke(\"", "stream(\"", "baseUrl", "apiUrl", "/api/", "/hub",
                            "printerStatus", "lifeCounter", "emaining", "ibbon", "ediaCount", "rintQueueStatus", "GetPrinters", "PrinterInfo"]
                for k in keys {
                    var from = s.startIndex
                    var n = 0
                    while n < 6, let r = s.range(of: k, range: from..<s.endIndex) {
                        let a = s.index(r.lowerBound, offsetBy: -160, limitedBy: s.startIndex) ?? s.startIndex
                        let b = s.index(r.upperBound, offsetBy: 220, limitedBy: s.endIndex) ?? s.endIndex
                        log.add("wcm", "[\(k)] …" + String(s[a..<b]).replacingOccurrences(of: "\n", with: " ") + "…")
                        from = r.upperBound
                        n += 1
                    }
                }
            }
        }
        // Echte API-adressen die we al kennen (alleen lezen)
        for p in ["/api/Metrics/GetPrintReport"] {
            if let (c, b) = await get(host: host, path: p) {
                log.add("wcm", "GET \(p) → HTTP \(c): " + text(b, max: 3000).replacingOccurrences(of: "\n", with: " "))
            }
        }
    }
}
