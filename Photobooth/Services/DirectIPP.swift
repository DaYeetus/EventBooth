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
        /// Naam/adres voor de Host-header en printer-uri (nil = het IP-adres waarmee verbonden is).
        /// Sommige printservers (CUPS) weigeren met HTTP 400 als dit niet klopt.
        var hostHeader: String? = nil

        var acceptsJPEG: Bool { formats.isEmpty || formats.contains { $0.lowercased() == "image/jpeg" } }

        /// Zelfde printserver, met of zonder versleuteling
        func with(tls: Bool) -> Target {
            Target(endpoint: endpoint, tls: tls, resource: resource, formats: formats, label: label, hostHeader: hostHeader)
        }
    }

    struct Failure: LocalizedError {
        let message: String
        /// true = de printserver heeft de opdracht echt geweigerd (dus zeker niet geprint)
        var rejected = false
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
        // Pad zoals het in de URL staat (met %20 e.d.); een spatie in het verzoek geeft HTTP 400
        var path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? url.path
        if path.hasPrefix("/") { path.removeFirst() }
        return Target(endpoint: .hostPort(host: NWEndpoint.Host(host), port: port), tls: tls,
                      resource: path.isEmpty ? "ipp/print" : path, formats: [], label: host)
    }

    /// Zoek de printer op het netwerk (Bonjour), het liefst zonder versleuteling (sneller).
    private static func resolveBonjour(name: String, timeout: Double = 3) async -> Target? {
        let t0 = PrintLog.now()
        let r = await resolveBonjourInner(name: name, timeout: timeout)
        PrintLog.shared.add("bonjour", r.map { "\(name) gevonden in \(PrintLog.ms(t0)) (\($0.tls ? "ipps" : "ipp"), /\($0.resource), formaten: \($0.formats.joined(separator: ",")))" }
                            ?? "\(name) NIET gevonden na \(PrintLog.ms(t0))")
        return r
    }

    private static func resolveBonjourInner(name: String, timeout: Double) async -> Target? {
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

    /// Stuur één JPEG als printopdracht.
    /// - waitForReply: false = klaar zodra alle data verstuurd is (niet wachten tot de printserver
    ///   antwoordt); het antwoord komt later via `onReply`, zodat we bij een weigering alsnog anders kunnen printen.
    static func send(_ jpeg: Data, to t: Target, jobName: String, timeout: Double = 8,
                     waitForReply: Bool = true, onReply: (@Sendable (Result<Void, Failure>) -> Void)? = nil) async throws {
        try await exchange(t, op: 0x0002, jobName: jobName, document: jpeg, timeout: timeout,
                           waitForReply: waitForReply, onReply: onReply)
    }

    /// Kort "ben je er nog?" (Get-Printer-Attributes). Houdt wifi, verbinding en printserver wakker.
    static func ping(_ t: Target, timeout: Double = 5) async -> Bool {
        let t0 = PrintLog.now()
        do {
            try await exchange(t, op: 0x000B, jobName: "", document: nil, timeout: timeout, waitForReply: true, onReply: nil)
            PrintLog.shared.add("ping", "\(t.endpoint) ok in \(PrintLog.ms(t0))")
            return true
        } catch {
            PrintLog.shared.add("ping", "\(t.endpoint) MISLUKT na \(PrintLog.ms(t0)): \(error.localizedDescription)")
            return false
        }
    }

    /// Zet een Bonjour-adres om naar een vast IP-adres + poort. Bonjour (mDNS) is op veel wifi-netwerken
    /// traag, en iOS vergeet het antwoord na een tijdje weer: dat gaf de 15 seconden vertraging.
    static func pin(_ t: Target, timeout: Double = 10) async -> Target? {
        if case let .hostPort(h, _) = t.endpoint, case .ipv4 = h { return t }
        // Hostnaam (bijv. Airkon.local.): alle IPv4-adressen opvragen en kijken welke echt antwoordt.
        // Sommige printservers (Airkon) melden via Bonjour ook het adres van hun eigen wifi (172.24.1.1),
        // dat via de router niet bereikbaar is. Dan bleef de verbinding hangen.
        if case let .hostPort(h, port) = t.endpoint, case let .name(name, _) = h {
            let t0 = PrintLog.now()
            let addrs = await ipv4Addresses(of: name)
            if !addrs.isEmpty {
                let ok = await firstReachable(addrs, port: port)
                PrintLog.shared.add("adres", "\(name) → \(addrs.joined(separator: ", ")); bereikbaar: \(ok ?? "geen") (\(PrintLog.ms(t0)))")
                if let ok {
                    return Target(endpoint: .hostPort(host: NWEndpoint.Host(ok), port: port), tls: t.tls, resource: t.resource,
                                  formats: t.formats, label: t.label, hostHeader: t.hostHeader)
                }
                return nil
            }
            // Naam geeft geen adres, maar de printer is wel te vinden in de printerlijst (Bonjour-service).
            // Dan via die service verbinden en het adres overnemen dat daarbij hoort.
            let base = name.replacingOccurrences(of: ".local.", with: "").replacingOccurrences(of: ".local", with: "")
            let queue = t.resource.split(separator: "/").last.map(String.init) ?? ""
            if let ep = await serviceAddress(matching: [queue, base].filter { !$0.isEmpty }) {
                PrintLog.shared.add("adres", "\(name): geen adres via de naam, wel via de printerlijst: \(ep) (\(PrintLog.ms(t0)))")
                return Target(endpoint: ep, tls: t.tls, resource: t.resource, formats: t.formats, label: t.label,
                              hostHeader: t.hostHeader)
            }
            PrintLog.shared.add("adres", "\(name): geen IP-adres gevonden op dit netwerk (\(PrintLog.ms(t0))). Staat de printserver op hetzelfde netwerk? Anders: Printer › Zelfde printer via IP-adres")
            return nil
        }
        let t0 = PrintLog.now()
        defer { PrintLog.shared.add("adres", "Bonjour-naam \(t.label) omzetten naar IP duurde \(PrintLog.ms(t0))") }
        let conn = NWConnection(to: t.endpoint, using: parameters(tls: false))
        let ep: NWEndpoint? = await withCheckedContinuation { cont in
            let once = PrintCallbacks.Once()
            func done(_ e: NWEndpoint?) {
                guard once.fire() else { return }
                conn.cancel()
                cont.resume(returning: e)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if case let .hostPort(h, p)? = conn.currentPath?.remoteEndpoint {
                        if case .ipv4 = h { done(.hostPort(host: h, port: p)) } else { done(conn.currentPath?.remoteEndpoint) }
                    } else { done(nil) }
                case .failed, .waiting, .cancelled: done(nil)
                default: break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { done(nil) }
        }
        guard let ep else { return nil }
        return Target(endpoint: ep, tls: t.tls, resource: t.resource, formats: t.formats, label: t.label, hostHeader: t.hostHeader)
    }

    /// Zoekt in de Bonjour-printerlijst (_ipp/_ipps) een service waarvan de naam een van `keys` bevat,
    /// verbindt ermee en geeft het echte adres (IPv4 of IPv6) + poort terug.
    static func serviceAddress(matching keys: [String], browseFor: Double = 4, connectFor: Double = 5) async -> NWEndpoint? {
        let lowered = keys.map { $0.lowercased() }
        let services: [NWEndpoint] = await withCheckedContinuation { cont in
            let once = PrintCallbacks.Once()
            let lock = NSLock()
            var found: [NWEndpoint] = []
            var browsers: [NWBrowser] = []
            for type in ["_ipp._tcp", "_ipps._tcp"] {
                let b = NWBrowser(for: .bonjour(type: type, domain: nil), using: .tcp)
                b.browseResultsChangedHandler = { results, _ in
                    for r in results {
                        guard case let .service(n, _, _, _) = r.endpoint else { continue }
                        let ln = n.lowercased()
                        guard lowered.contains(where: { ln.contains($0) }) else { continue }
                        lock.lock(); if !found.contains(r.endpoint) { found.append(r.endpoint) }; lock.unlock()
                    }
                }
                b.start(queue: .global())
                browsers.append(b)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + browseFor) {
                guard once.fire() else { return }
                browsers.forEach { $0.cancel() }
                lock.lock(); let f = found; lock.unlock()
                cont.resume(returning: f)
            }
        }
        PrintLog.shared.add("adres", "printerlijst: \(services.count) passende service(s) gevonden")
        guard !services.isEmpty else { return nil }
        return await withTaskGroup(of: NWEndpoint?.self) { group in
            for svc in services {
                group.addTask {
                    let conn = NWConnection(to: svc, using: parameters(tls: false))
                    return await withCheckedContinuation { (c: CheckedContinuation<NWEndpoint?, Never>) in
                        let once = PrintCallbacks.Once()
                        func done(_ e: NWEndpoint?) { guard once.fire() else { return }; conn.cancel(); c.resume(returning: e) }
                        conn.stateUpdateHandler = { st in
                            switch st {
                            case .ready: done(conn.currentPath?.remoteEndpoint)
                            case .failed, .cancelled: done(nil)
                            default: break
                            }
                        }
                        conn.start(queue: .global(qos: .userInitiated))
                        DispatchQueue.global().asyncAfter(deadline: .now() + connectFor) { done(nil) }
                    }
                }
            }
            for await r in group { if let r { group.cancelAll(); return r } }
            return nil
        }
    }

    /// Alle IPv4-adressen van een hostnaam (ook .local via Bonjour/mDNS), hooguit `timeout` seconden.
    static func ipv4Addresses(of host: String, timeout: Double = 6) async -> [String] {
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        return await withCheckedContinuation { (cont: CheckedContinuation<[String], Never>) in
            let once = PrintCallbacks.Once()
            DispatchQueue.global(qos: .userInitiated).async {
                var hints = addrinfo(ai_flags: 0, ai_family: AF_INET, ai_socktype: SOCK_STREAM, ai_protocol: IPPROTO_TCP,
                                     ai_addrlen: 0, ai_canonname: nil, ai_addr: nil, ai_next: nil)
                var res: UnsafeMutablePointer<addrinfo>?
                var out: [String] = []
                if getaddrinfo(name, nil, &hints, &res) == 0 {
                    var p = res
                    while let ai = p {
                        if let sa = ai.pointee.ai_addr, ai.pointee.ai_family == AF_INET {
                            var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                            sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { sin in
                                var a = sin.pointee.sin_addr
                                _ = inet_ntop(AF_INET, &a, &buf, socklen_t(INET_ADDRSTRLEN))
                            }
                            let ip = String(cString: buf)
                            if !ip.isEmpty, !out.contains(ip) { out.append(ip) }
                        }
                        p = ai.pointee.ai_next
                    }
                    freeaddrinfo(res)
                }
                if once.fire() { cont.resume(returning: out) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { if once.fire() { cont.resume(returning: []) } }
        }
    }

    /// Probeert alle adressen tegelijk (kale TCP-verbinding) en geeft het eerste dat antwoordt.
    static func firstReachable(_ addrs: [String], port: NWEndpoint.Port, timeout: Double = 3) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            for a in addrs { group.addTask { await tcpReachable(a, port: port, timeout: timeout) ? a : nil } }
            for await r in group { if let r { group.cancelAll(); return r } }
            return nil
        }
    }

    static func tcpReachable(_ ip: String, port: NWEndpoint.Port, timeout: Double = 3) async -> Bool {
        let conn = NWConnection(to: .hostPort(host: NWEndpoint.Host(ip), port: port), using: parameters(tls: false))
        return await withCheckedContinuation { cont in
            let once = PrintCallbacks.Once()
            func done(_ v: Bool) { guard once.fire() else { return }; conn.cancel(); cont.resume(returning: v) }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: done(true)
                case .failed, .cancelled: done(false)
                default: break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { done(false) }
        }
    }

    /// Zoekt uit welke combinatie (Host-header, met/zonder versleuteling) de printserver accepteert,
    /// door een paar korte pings te doen. Geeft de werkende variant terug, of nil.
    static func calibrate(_ t: Target, originalHost: String?) async -> Target? {
        let port: UInt16 = { if case let .hostPort(_, p) = t.endpoint { return p.rawValue }; return 631 }()
        var hosts: [String?] = [nil]
        if let h = originalHost?.trimmingCharacters(in: CharacterSet(charactersIn: ".")), !h.isEmpty {
            hosts.append("\(h):\(port)")
            hosts.append(h)
        }
        hosts.append("localhost:\(port)")
        hosts.append("localhost")
        // Eerst zonder versleuteling: op het eigen netwerk is ipp genoeg en veel lichter voor een kleine printserver
        for tls in [false, true] {
            for h in hosts {
                let v = Target(endpoint: t.endpoint, tls: tls, resource: t.resource, formats: t.formats, label: t.label, hostHeader: h)
                if await ping(v, timeout: 4) {
                    PrintLog.shared.add("kalibratie", "werkt: \(tls ? "ipps" : "ipp"), Host \(h ?? "IP-adres"), /\(t.resource)")
                    return v
                }
            }
        }
        PrintLog.shared.add("kalibratie", "geen enkele variant geaccepteerd voor /\(t.resource)")
        return nil
    }

    /// Opslaan/teruglezen van een vastgepind adres ("1.2.3.4|631|0|ipp/print|image/jpeg,image/urf|naam")
    static func encode(_ t: Target) -> String? {
        guard case let .hostPort(h, p) = t.endpoint, case let .ipv4(a) = h else { return nil }
        return ["\(a)", "\(p.rawValue)", t.tls ? "1" : "0", t.resource, t.formats.joined(separator: ","), t.label, t.hostHeader ?? ""].joined(separator: "|")
    }

    static func decode(_ s: String) -> Target? {
        let f = s.components(separatedBy: "|")
        guard f.count >= 6, let port = UInt16(f[1]).flatMap(NWEndpoint.Port.init(rawValue:)) else { return nil }
        return Target(endpoint: .hostPort(host: NWEndpoint.Host(f[0]), port: port), tls: f[2] == "1", resource: f[3],
                      formats: f[4].isEmpty ? [] : f[4].components(separatedBy: ","), label: f[5],
                      hostHeader: f.count > 6 && !f[6].isEmpty ? f[6] : nil)
    }

    private static func parameters(tls useTLS: Bool) -> NWParameters {
        let params: NWParameters
        if useTLS {
            let tls = NWProtocolTLS.Options()
            // Lokale printserver met eigen certificaat: niet controleren (zoals iOS zelf ook doet bij AirPrint)
            sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, complete in complete(true) }, .global())
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            params = NWParameters(tls: tls, tcp: tcp)
        } else {
            let tcp = NWProtocolTCP.Options()
            tcp.noDelay = true
            params = NWParameters(tls: nil, tcp: tcp)
        }
        if let ip = params.defaultProtocolStack.internetProtocol as? NWProtocolIP.Options {
            ip.version = .v4      // IPv4: eenvoudig adres voor de Host-header
        }
        params.prohibitedInterfaceTypes = [.cellular]
        return params
    }

    private static func exchange(_ t: Target, op: UInt16, jobName: String, document: Data?, timeout: Double,
                                 waitForReply: Bool, onReply: (@Sendable (Result<Void, Failure>) -> Void)?) async throws {
        let conn = NWConnection(to: t.endpoint, using: parameters(tls: t.tls))
        let t0 = PrintLog.now()
        let isJob = document != nil
        func log(_ text: String) { if isJob { PrintLog.shared.add("ipp", text) } }
        log("verbinden met \(t.endpoint) (\(t.tls ? "ipps" : "ipp")), \(document.map { "\($0.count / 1024) KB" } ?? "")")
        let result: Result<Void, Failure> = await withCheckedContinuation { cont in
            let once = PrintCallbacks.Once()        // terugmelden aan de aanroeper
            let replyOnce = PrintCallbacks.Once()   // antwoord van de printserver (bij niet wachten)
            @discardableResult
            func done(_ r: Result<Void, Failure>) -> Bool {
                guard once.fire() else { return false }
                cont.resume(returning: r)
                return true
            }
            /// Eindantwoord. Was de aanroeper al (met succes) teruggemeld, dan gaat het antwoord naar onReply.
            func finish(_ r: Result<Void, Failure>) {
                let first = done(r)
                if replyOnce.fire() {
                    conn.cancel()
                    if !waitForReply && !first { onReply?(r) }
                }
            }
            var received = Data()

            func receive() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let data { received.append(data) }
                    if let status = parse(received) {
                        switch status {
                        case .success: log("antwoord printserver: OK na \(PrintLog.ms(t0))")
                        case .failure(let f): log("antwoord printserver: FOUT \(f.message) na \(PrintLog.ms(t0))")
                        }
                        finish(status)
                        return
                    }
                    if isComplete || error != nil {
                        finish(.failure(Failure(message: error?.localizedDescription ?? "Geen geldig antwoord van de printserver")))
                        return
                    }
                    receive()
                }
            }

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    log("verbonden na \(PrintLog.ms(t0)) met \(conn.currentPath?.remoteEndpoint.map { "\($0)" } ?? "?")")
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
                    var hostField = "\(host):\(port)"
                    if let hh = t.hostHeader { hostField = hh }
                    let uriHost = t.hostHeader.map { $0.contains(":") ? $0 : "\($0):\(port)" } ?? "\(host):\(port)"
                    let uri = "\(t.tls ? "ipps" : "ipp")://\(uriHost)/\(t.resource)"
                    let body = request(op: op, printerURI: uri, jobName: jobName, withDocument: document != nil) + (document ?? Data())
                    var head = "POST /\(t.resource) HTTP/1.1\r\n"
                    head += "Host: \(hostField)\r\n"
                    head += "Content-Type: application/ipp\r\n"
                    head += "Content-Length: \(body.count)\r\n"
                    head += "Connection: close\r\n\r\n"
                    conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { err in
                        log(err == nil ? "alles verstuurd na \(PrintLog.ms(t0))" : "versturen MISLUKT na \(PrintLog.ms(t0))")
                        if let err {
                            finish(.failure(Failure(message: err.localizedDescription)))
                        } else if !waitForReply {
                            done(.success(()))     // alles is onderweg: niet op het antwoord wachten
                        }
                    })
                    receive()
                case .failed(let err):
                    log("verbinding mislukt na \(PrintLog.ms(t0)): \(err.localizedDescription)")
                    finish(.failure(Failure(message: err.localizedDescription)))
                case .waiting(let err):
                    log("verbinding wacht/mislukt na \(PrintLog.ms(t0)): \(err.localizedDescription)")
                    finish(.failure(Failure(message: "Printserver niet bereikbaar: \(err.localizedDescription)")))
                default:
                    break
                }
            }
            conn.start(queue: .global(qos: .userInitiated))
            // Tijdslimiet voor verbinden + versturen; het antwoord mag (bij niet wachten) langer duren
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
                // Nog niets teruggemeld (niet verbonden/verstuurd of geen antwoord): mislukt, verbinding dicht
                if done(.failure(Failure(message: "Printserver antwoordt niet"))), replyOnce.fire() { conn.cancel() }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
                finish(.failure(Failure(message: "Geen antwoord van de printserver binnen 60 s")))
            }
        }
        if case let .failure(f) = result { throw f }
    }

    /// IPP Print-Job (versie 2.0) met document-format image/jpeg.
    static func request(op: UInt16 = 0x0002, printerURI: String, jobName: String, withDocument: Bool = true) -> Data {
        var d = Data([0x02, 0x00, UInt8(op >> 8), UInt8(op & 0xFF), 0x00, 0x00, 0x00, 0x01])   // versie, operatie, request-id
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
        if withDocument {
            attr(0x42, "job-name", String(jobName.prefix(60)))
            attr(0x49, "document-format", "image/jpeg")
        } else {
            attr(0x44, "requested-attributes", "printer-state")
        }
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
            // Even de uitleg van de printserver meenemen (voor de printlog)
            let raw = String(decoding: data[sep.upperBound...].prefix(400), as: UTF8.self)
            let text = raw.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
                .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            let why = text.isEmpty ? "" : " – \(text.prefix(140))"
            return .failure(Failure(message: http == 401 ? "Printserver vraagt om een wachtwoord" : "Printserver gaf HTTP \(http)\(why)", rejected: true))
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
        return .failure(Failure(message: String(format: "Printserver weigerde de opdracht (IPP-status 0x%04X)", status), rejected: true))
    }
}
