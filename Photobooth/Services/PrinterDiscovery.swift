import Foundation
import Network
import SwiftUI

/// Zoekt na het opstarten of na het kiezen van een event naar printers op het netwerk (AirPrint/IPP)
/// en biedt een lijstje aan als de ingestelde printer er niet is (of er nog geen is).
@MainActor
final class PrinterDiscovery: ObservableObject {
    struct Found: Identifiable, Hashable {
        let id: String        // servicenaam
        let name: String
        let model: String
        let url: String       // ipp(s)://host:poort/pad
    }

    /// Niet nil = popup tonen met deze printers
    @Published var offer: [Found]? = nil
    @Published var searching = false
    private var lastOffer = Date.distantPast

    /// Zoeken en zo nodig de popup tonen. `force` = ook tonen als de huidige printer gewoon werkt.
    func check(printer: PrintService, profile: PrinterProfile, force: Bool = false) {
        guard !searching, force || Date().timeIntervalSince(lastOffer) > 20 else { return }
        searching = true
        Task {
            defer { searching = false }
            let found = await Self.browse(seconds: 6)
            PrintLog.shared.add("printers", "op het netwerk: \(found.count) gevonden" + (found.isEmpty ? "" : " (" + found.map(\.name).joined(separator: ", ") + ")"))
            guard !found.isEmpty else {
                if force { PrintLog.shared.add("printers", "geen printers gevonden op dit netwerk") }
                return
            }
            if !force, let current = printer.printerURL(profile), await Self.reachable(current) {
                return   // ingestelde printer werkt: niets vragen
            }
            lastOffer = Date()
            offer = found
        }
    }

    /// Werkt de ingestelde printer (kale TCP-verbinding naar host:poort)?
    static func reachable(_ urlString: String) async -> Bool {
        guard let u = URL(string: urlString), let host = u.host else { return false }
        let port = NWEndpoint.Port(rawValue: UInt16(u.port ?? 631)) ?? 631
        if host.range(of: #"^\d+\.\d+\.\d+\.\d+$"#, options: .regularExpression) != nil {
            return await DirectIPP.tcpReachable(host, port: port)
        }
        let ips = await DirectIPP.ipv4Addresses(of: host, timeout: 4)
        guard !ips.isEmpty else { return false }
        return await DirectIPP.firstReachable(ips, port: port) != nil
    }

    /// Bonjour: _ipps._tcp en _ipp._tcp, met TXT-gegevens (rp = wachtrij, ty = model) en hostnaam via NetService.
    static func browse(seconds: Double) async -> [Found] {
        let results: [(name: String, type: String, domain: String, txt: [String: String])] = await withCheckedContinuation { cont in
            var out: [String: (String, String, String, [String: String])] = [:]
            let lock = NSLock()
            var browsers: [NWBrowser] = []
            for type in ["_ipps._tcp", "_ipp._tcp"] {
                let b = NWBrowser(for: .bonjourWithTXTRecord(type: type, domain: nil), using: .tcp)
                b.browseResultsChangedHandler = { res, _ in
                    for r in res {
                        guard case let .service(name, t, domain, _) = r.endpoint else { continue }
                        var txt: [String: String] = [:]
                        if case let .bonjour(rec) = r.metadata {
                            for (k, v) in rec.dictionary { txt[k.lowercased()] = v }
                        }
                        lock.lock()
                        // ipps heeft voorrang op ipp voor dezelfde printer
                        if out[name] == nil || t.hasPrefix("_ipps") { out[name] = (name, t, domain, txt) }
                        lock.unlock()
                    }
                }
                b.start(queue: .global())
                browsers.append(b)
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) {
                browsers.forEach { $0.cancel() }
                lock.lock(); let v = Array(out.values); lock.unlock()
                cont.resume(returning: v.map { (name: $0.0, type: $0.1, domain: $0.2, txt: $0.3) })
            }
        }
        var found: [Found] = []
        for r in results {
            guard let (host, port) = await resolveHost(name: r.name, type: r.type, domain: r.domain) else { continue }
            let scheme = r.type.hasPrefix("_ipps") ? "ipps" : "ipp"
            let rp = (r.txt["rp"] ?? "ipp/print").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            var comps = URLComponents()
            comps.scheme = scheme; comps.host = host; comps.port = port
            comps.path = "/" + rp
            guard let url = comps.url?.absoluteString else { continue }
            found.append(Found(id: r.name, name: r.name, model: r.txt["ty"] ?? r.txt["product"] ?? "", url: url))
        }
        return found.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Hostnaam en poort van een Bonjour-service (NetService geeft de .local-naam, die blijft geldig als het IP wisselt)
    private static func resolveHost(name: String, type: String, domain: String) async -> (String, Int)? {
        await withCheckedContinuation { cont in
            DispatchQueue.main.async {
                let svc = NetService(domain: domain.isEmpty ? "local." : domain, type: type + ".", name: name)
                let del = ResolveDelegate { host, port in cont.resume(returning: host.map { ($0, port) }) }
                svc.delegate = del
                objc_setAssociatedObject(svc, &ResolveDelegate.key, del, .OBJC_ASSOCIATION_RETAIN)
                ResolveDelegate.keepAlive.insert(svc)
                svc.resolve(withTimeout: 4)
            }
        }
    }
}

private final class ResolveDelegate: NSObject, NetServiceDelegate {
    nonisolated(unsafe) static var key = 0
    nonisolated(unsafe) static var keepAlive = Set<NetService>()
    private var done: ((String?, Int) -> Void)?
    init(_ done: @escaping (String?, Int) -> Void) { self.done = done }
    func netServiceDidResolveAddress(_ sender: NetService) {
        finish(sender, sender.hostName, sender.port)
    }
    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) { finish(sender, nil, 0) }
    private func finish(_ s: NetService, _ host: String?, _ port: Int) {
        guard let d = done else { return }
        done = nil
        s.stop()
        ResolveDelegate.keepAlive.remove(s)
        d(host, port > 0 ? port : 631)
    }
}

/// De popup met gevonden printers
struct PrinterOfferSheet: View {
    @EnvironmentObject var discovery: PrinterDiscovery
    @EnvironmentObject var printer: PrintService
    @EnvironmentObject var store: EventStore
    let printers: [PrinterDiscovery.Found]

    private var profile: PrinterProfile { store.current?.layout.printerProfile ?? .strip }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(printers) { p in
                        Button {
                            printer.useShared(profile, url: p.url, name: p.name)
                            PrintLog.shared.add("printers", "gekozen vanuit de popup: \(p.name) (\(p.url))")
                            discovery.offer = nil
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: "printer.fill").font(.title2).foregroundStyle(.tint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.name).font(.headline)
                                    if !p.model.isEmpty { Text(p.model).font(.caption).foregroundStyle(.secondary) }
                                }
                                Spacer()
                                if printer.printerURL(profile) == p.url {
                                    Image(systemName: "checkmark").foregroundStyle(.green)
                                }
                            }
                            .padding(.vertical, 6)
                        }
                    }
                } header: {
                    Text("Printers op dit netwerk")
                } footer: {
                    Text(printer.printerName(profile).map { "Ingesteld: \($0) (niet bereikbaar). " } ?? "Nog geen printer ingesteld. ")
                    + Text("Kies de wachtrij met het juiste formaat (bijv. 6x2 voor strips).")
                }
            }
            .navigationTitle("Printer kiezen")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Later") { discovery.offer = nil } }
            }
        }
    }
}
