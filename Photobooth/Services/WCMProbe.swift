import Foundation
import Network

/// Verkenning van de webinterface van de DNP WCM+ (poort 80). De printerstatus (papier, lint, storingen)
/// zit niet in CUPS (dat is bij de WCM+ alleen een doorgeefluik naar /dev/null) maar in de eigen WCM-software.
/// Hier zoeken we uit welke adressen die webinterface gebruikt. Alleen lezen (GET), niets aanpassen.
enum WCMProbe {
    private final class Box: @unchecked Sendable { var data = Data() }

    /// Eenvoudige HTTP GET (poort 80). Geeft (statuscode, body) of nil.
    static func get(host: String, path: String, port: UInt16 = 80, timeout: Double = 8, maxBytes: Int = 3_000_000) async -> (Int, Data)? {
        await request(host: host, method: "GET", path: path, port: port, timeout: timeout, maxBytes: maxBytes)
    }

    static func request(host: String, method: String, path: String, body: Data? = nil, port: UInt16 = 80,
                        timeout: Double = 8, maxBytes: Int = 3_000_000) async -> (Int, Data)? {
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
                    var req = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nAccept: */*\r\nUser-Agent: Photobooth\r\nConnection: close\r\n"
                    if method != "GET" {
                        req += "Content-Type: text/plain;charset=UTF-8\r\nContent-Length: \(body?.count ?? 0)\r\n"
                    }
                    req += "\r\n"
                    conn.send(content: Data(req.utf8) + (body ?? Data()), completion: .contentProcessed { if $0 != nil { finish(nil) } })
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

    /// Eén keer per app-start: de printergegevens van de WCM-hub en de vertalingen van de statuscodes in het log.
    static func explore(host: String) async {
        let log = PrintLog.shared
        if let printers = await WCMHub.printers(host: host, logRaw: true) {
            log.add("wcm", "printers via UiHub: \(printers.count)")
        }
        for p in ["/assets/i18n/en.json", "/assets/i18n/nl.json", "/assets/i18n/en-US.json", "/assets/i18n/en-GB.json"] {
            guard let (c, b) = await get(host: host, path: p), c == 200,
                  let obj = try? JSONSerialization.jsonObject(with: b) else { continue }
            WCMHub.loadTranslations(obj)
            log.add("wcm", "vertalingen \(p): \(WCMHub.statusTexts.count) statuscodes:\n" +
                    WCMHub.statusTexts.keys.sorted { (Int($0) ?? 0) < (Int($1) ?? 0) }.map { "\($0) = \(WCMHub.statusTexts[$0]!)" }.joined(separator: "\n"))
            break
        }
    }
}

/// Minimale SignalR-client (JSON over WebSocket) voor de "UiHub" van de DNP WCM+.
/// Vraagt "GetPrinters" en wacht op het bericht "Printers" met status, media, resterende prints en teller.
enum WCMHub {
    nonisolated(unsafe) static var statusTexts: [String: String] = [:]

    /// Uit het vertaalbestand van de WCM-webpagina: printers.printerStatus.<code> → tekst
    static func loadTranslations(_ obj: Any) {
        var out: [String: String] = [:]
        func walk(_ v: Any, _ path: String) {
            if let d = v as? [String: Any] {
                for (k, x) in d { walk(x, path.isEmpty ? k : path + "." + k) }
            } else if let t = v as? String, path.lowercased().contains("printerstatus.") {
                out[String(path.split(separator: ".").last ?? "")] = t
            }
        }
        walk(obj, "")
        if !out.isEmpty { statusTexts = out }
    }

    private final class State: @unchecked Sendable {
        var buffer = ""
        var handshaken = false
        var result: Any?
        var gotResult = false
        var event: Any?
    }

    /// Printerlijst (status, media, resterende prints …) via "GetPrinters" → bericht "Printers"
    static func printers(host: String, timeout: Double = 8, logRaw: Bool = false) async -> [[String: Any]]? {
        guard let r = await call(host: host, target: "GetPrinters", waitForEvent: "Printers", timeout: timeout, logRaw: logRaw),
              let args = r.event as? [Any] else { return nil }
        return (args.first as? [[String: Any]]) ?? args.compactMap { $0 as? [String: Any] }
    }

    /// Eén aanroep op de UiHub. Wacht op het antwoord (completion) en/of op een bepaald bericht van de server.
    static func call(host: String, target: String, arguments: [Any] = [], waitForEvent: String? = nil,
                     timeout: Double = 8, logRaw: Bool = false) async -> (result: Any?, event: Any?)? {
        let log = PrintLog.shared
        guard let (code, body) = await WCMProbe.request(host: host, method: "POST", path: "/UiHub/negotiate?negotiateVersion=1", body: Data()) else {
            if logRaw { log.add("wcm", "UiHub negotiate: geen antwoord") }
            return nil
        }
        guard code == 200, let neg = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let token = (neg["connectionToken"] as? String) ?? (neg["connectionId"] as? String) else {
            if logRaw { log.add("wcm", "UiHub negotiate HTTP \(code): " + String(decoding: body.prefix(400), as: UTF8.self)) }
            return nil
        }
        var allowed = CharacterSet.alphanumerics; allowed.insert(charactersIn: "-_.~")
        let enc = token.addingPercentEncoding(withAllowedCharacters: allowed) ?? token
        guard let url = URL(string: "ws://\(host)/UiHub?id=\(enc)"),
              let argData = try? JSONSerialization.data(withJSONObject: arguments),
              let argText = String(data: argData, encoding: .utf8) else { return nil }

        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.prohibitedInterfaceTypes = [.cellular]
        let conn = NWConnection(to: .url(url), using: params)
        let st = State()
        let rs = "\u{1e}"
        let targetJSON = String(data: (try? JSONSerialization.data(withJSONObject: [target])) ?? Data(), encoding: .utf8)?.dropFirst().dropLast() ?? "\"\(target)\""

        return await withCheckedContinuation { (cont: CheckedContinuation<(result: Any?, event: Any?)?, Never>) in
            let once = PrintCallbacks.Once()
            func finish(_ ok: Bool) {
                guard once.fire() else { return }
                conn.cancel()
                cont.resume(returning: ok ? (st.result, st.event) : nil)
            }
            func checkDone() {
                let needEvent = waitForEvent != nil
                if (!needEvent || st.event != nil) && (needEvent || st.gotResult) { finish(true) }
            }
            func send(_ text: String) {
                let meta = NWProtocolWebSocket.Metadata(opcode: .text)
                let ctx = NWConnection.ContentContext(identifier: "msg", metadata: [meta])
                conn.send(content: Data(text.utf8), contentContext: ctx, isComplete: true, completion: .contentProcessed { _ in })
            }
            func handle(_ msg: String) {
                if !st.handshaken {
                    st.handshaken = true
                    if msg.contains("error") { if logRaw { log.add("wcm", "UiHub handshake fout: \(msg)") }; finish(false); return }
                    send("{\"type\":1,\"target\":\(targetJSON),\"arguments\":\(argText),\"invocationId\":\"1\"}" + rs)
                    return
                }
                guard let obj = try? JSONSerialization.jsonObject(with: Data(msg.utf8)) as? [String: Any] else { return }
                let type = obj["type"] as? Int ?? 0
                if logRaw, type == 1 || type == 3 { log.add("wcm", "UiHub ← " + String(msg.prefix(4000))) }
                if type == 1, let t = obj["target"] as? String, t == waitForEvent {
                    st.event = obj["arguments"]; checkDone()
                } else if type == 3, (obj["invocationId"] as? String) == "1" {
                    if let e = obj["error"] as? String { log.add("wcm", "UiHub \(target) fout: \(e)") }
                    st.result = obj["result"]; st.gotResult = true; checkDone()
                } else if type == 7 {
                    finish(false)
                }
            }
            func receive() {
                conn.receiveMessage { data, _, _, error in
                    if let data, let text = String(data: data, encoding: .utf8) {
                        st.buffer += text
                        while let r = st.buffer.range(of: rs) {
                            let msg = String(st.buffer[..<r.lowerBound])
                            st.buffer = String(st.buffer[r.upperBound...])
                            handle(msg)
                        }
                    }
                    if error != nil { finish(false); return }
                    receive()
                }
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    send(#"{"protocol":"json","version":1}"# + rs)
                    receive()
                case .failed(let e):
                    if logRaw { log.add("wcm", "UiHub websocket mislukt: \(e)") }
                    finish(false)
                case .waiting(let e):
                    if logRaw { log.add("wcm", "UiHub websocket wacht: \(e)") }
                    finish(false)
                case .cancelled: finish(false)
                default: break
                }
            }
            conn.start(queue: .global(qos: .utility))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                if logRaw { log.add("wcm", "UiHub \(target): geen (volledig) antwoord binnen \(Int(timeout)) s") }
                finish(st.gotResult || st.event != nil)
            }
        }
    }

    /// Welke printrijen (formaten) de printserver nu heeft, via CUPS: bijv. ["DS620-4x6", "DS620-6x2*2"]
    static func queues(host: String) async -> [String]? {
        guard let port = NWEndpoint.Port(rawValue: 631) else { return nil }
        let t = DirectIPP.Target(endpoint: .hostPort(host: NWEndpoint.Host(host), port: port), tls: false, resource: "", formats: [], label: "")
        guard let a = await PrinterStatusProbe.fetch(t, op: 0x4002, attributes: ["printer-name"]) else { return nil }
        return a["printer-name"]
    }
}
