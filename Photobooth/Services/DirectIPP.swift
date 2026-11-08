import Foundation
import Network

/// Snel printen: het printvel (JPEG) rechtstreeks als IPP-opdracht naar de AirPrint-server sturen,
/// zonder de printservice van iOS ertussen. Dat scheelt seconden per print. Lukt het niet,
/// dan valt PrintService terug op de gewone AirPrint-route.
enum DirectIPP {
    struct Target {
        let endpoint: NWEndpoint
        let tls: Bool
        let resource: String          // bijv. "ipp/print" of "printers/DS620"
        let formats: [String]         // ondersteunde bestandsformaten ("pdl"), leeg = onbekend
        let label: String

        var acceptsJPEG: Bool { formats.isEmpty || formats.contains { $0.lowercased() == "image/jpeg" } }
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Printer opzoeken

    /// Leidt uit het AirPrint-adres (van de printerkiezer) af waar we heen moeten.
    static func target(for url: URL) async -> Target? {
        let host = (URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedHost ?? url.host ?? "")
            .removingPercentEncoding ?? ""
        for type in ["._ipps._tcp", "._ipp._tcp"] {
            if let r = host.range(of: type) {
                let name = String(host[..<r.lowerBound])
                return await resolveBonjour(name: name)
            }
        }
        // Gewoon IP-adres of hostnaam
        guard !host.isEmpty else { return nil }
        let tls = url.scheme?.lowercased() == "ipps"
        let port = NWEndpoint.Port(rawValue: UInt16(url.port ?? 631)) ?? 631
        var path = url.path
        if path.hasPrefix("/") { path.removeFirst() }
        return Target(endpoint: .hostPort(host: NWEndpoint.Host(host), port: port), tls: tls,
                      resource: path.isEmpty ? "ipp/print" : path, formats: [], label: host)
    }

    /// Zoek de printer op het netwerk (Bonjour), het liefst zonder versleuteling (sneller).
    private static func resolveBonjour(name: String, timeout: Double = 3) async -> Target? {
        await withCheckedContinuation { (cont: CheckedContinuation<Target?, Never>) in
            let once = PrintCallbacks.Once()
            let lock = NSLock()
            var found: [String: Target] = [:]   // type -> target
            var browsers: [NWBrowser] = []

            func finish() {
                guard once.fire() else { return }
                browsers.forEach { $0.cancel() }
                lock.lock(); let f = found; lock.unlock()
                cont.resume(returning: f["_ipp._tcp"] ?? f["_ipps._tcp"])
            }

            for type in ["_ipp._tcp", "_ipps._tcp"] {
                let b = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
                b.browseResultsChangedHandler = { results, _ in
                    for r in results {
                        guard case let .service(n, _, _, _) = r.endpoint, n == name else { continue }
                        var rp = "ipp/print"
                        var pdl: [String] = []
                        if case let .bonjour(txt) = r.metadata {
                            if let v = txt["rp"], !v.isEmpty { rp = v }
                            if let v = txt["pdl"] { pdl = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }
                        }
                        let t = Target(endpoint: r.endpoint, tls: type == "_ipps._tcp", resource: rp, formats: pdl, label: n)
                        lock.lock(); found[type] = t; let haveIPP = found["_ipp._tcp"] != nil; lock.unlock()
                        if haveIPP { finish() }
                    }
                }
                b.start(queue: .global())
                browsers.append(b)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { finish() }
        }
    }

    // MARK: Versturen

    /// Stuur één JPEG als printopdracht. Gooit een fout als de server de opdracht niet aanneemt.
    static func send(_ jpeg: Data, to t: Target, jobName: String, timeout: Double = 15) async throws {
        let params: NWParameters
        if t.tls {
            let tls = NWProtocolTLS.Options()
            // Lokale printserver met eigen certificaat: niet controleren (zoals iOS zelf ook doet bij AirPrint)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, .global())
            params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        } else {
            params = NWParameters.tcp
        }
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4      // IPv4: eenvoudig adres voor de Host-header
        }

        let conn = NWConnection(to: t.endpoint, using: params)
        let result: Result<Void, Failure> = await withCheckedContinuation { cont in
            let once = PrintCallbacks.Once()
            func done(_ r: Result<Void, Failure>) {
                guard once.fire() else { return }
                conn.cancel()
                cont.resume(returning: r)
            }
            var received = Data()

            func receive() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data { received.append(data) }
                    if let status = parse(received) {
                        done(status)
                        return
                    }
                    if isComplete || error != nil {
                        done(.failure(Failure(message: error?.localizedDescription ?? "Geen geldig antwoord van de printserver")))
                        return
                    }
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
                    let uri = "\(t.tls ? "ipps" : "ipp")://\(host):\(port)/\(t.resource)"
                    let body = request(printerURI: uri, jobName: jobName) + jpeg
                    var head = "POST /\(t.resource) HTTP/1.1\r\n"
                    head += "Host: \(host):\(port)\r\n"
                    head += "Content-Type: application/ipp\r\n"
                    head += "Content-Length: \(body.count)\r\n"
                    head += "Connection: close\r\n\r\n"
                    conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { err in
                        if let err { done(.failure(Failure(message: err.localizedDescription))) }
                    })
                    receive()
                case .failed(let err):
                    done(.failure(Failure(message: err.localizedDescription)))
                case .waiting(let err):
                    done(.failure(Failure(message: "Printserver niet bereikbaar: \(err.localizedDescription)")))
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                done(.failure(Failure(message: "Printserver antwoordt niet")))
            }
        }
        if case let .failure(f) = result { throw f }
    }

    /// IPP Print-Job (versie 2.0) met document-format image/jpeg.
    static func request(printerURI: String, jobName: String) -> Data {
        var d = Data([0x02, 0x00,  0x00, 0x02,  0x00, 0x00, 0x00, 0x01])   // versie, Print-Job, request-id
        d.append(0x01)                                                       // operation-attributes
        func attr(_ tag: UInt8, _ name: String, _ value: String) {
            let n = Data(name.utf8), v = Data(value.utf8)
            d.append(tag)
            d.append(UInt8(n.count >> 8)); d.append(UInt8(n.count & 0xFF)); d.append(n)
            d.append(UInt8(v.count >> 8)); d.append(UInt8(v.count & 0xFF)); d.append(v)
        }
        attr(0x47, "attributes-charset", "utf-8")
        attr(0x48, "attributes-natural-language", "en")
        attr(0x45, "printer-uri", printerURI)
        attr(0x42, "requesting-user-name", "Photobooth")
        attr(0x42, "job-name", String(jobName.prefix(60)))
        attr(0x49, "document-format", "image/jpeg")
        d.append(0x03)                                                       // einde attributen
        return d
    }

    /// Leest het HTTP- en IPP-antwoord. nil = nog niet compleet.
    static func parse(_ data: Data) -> Result<Void, Failure>? {
        guard let sep = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let head = String(decoding: data[..<sep.lowerBound], as: UTF8.self)
        let statusLine = head.split(separator: "\r\n").first.map(String.init) ?? ""
        let parts = statusLine.split(separator: " ")
        guard parts.count >= 2, let http = Int(parts[1]) else {
            return .failure(Failure(message: "Onbekend antwoord: \(statusLine)"))
        }
        if http == 100 { // "Continue": wacht op het echte antwoord erachter
            return parse(Data(data[sep.upperBound...]))
        }
        guard http == 200 else {
            return .failure(Failure(message: http == 401 ? "Printserver vraagt om een wachtwoord" : "Printserver gaf HTTP \(http)"))
        }
        var body = Data(data[sep.upperBound...])
        if head.lowercased().contains("transfer-encoding: chunked") {
            guard let line = body.range(of: Data("\r\n".utf8)) else { return nil }
            body = Data(body[line.upperBound...])
        }
        guard body.count >= 4 else { return nil }
        let b = [UInt8](body.prefix(4))
        let status = Int(b[2]) << 8 | Int(b[3])
        if status < 0x0100 { return .success(()) }
        return .failure(Failure(message: String(format: "Printserver weigerde de opdracht (IPP-status 0x%04X)", status)))
    }
}
