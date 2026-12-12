import Foundation
import UIKit

/// Diagnose op afstand: stuurt elke minuut de status van deze iPad naar de website
/// (event, printer, uploads, camera, LED-ring, batterij, opslag), de storingen die de app ziet
/// en de nieuwe regels uit het logboek. Op de website: Apparaten › Diagnose.
@MainActor
final class DiagnosticsReporter {
    struct Issue: Equatable {
        let code: String
        let level: String      // "error" of "warning"
        let text: String
    }

    private let settings: AppSettings
    private let store: EventStore
    private let camera: CameraController
    private let led: LEDController
    private let printer: PrintService
    private let uploads: UploadQueue
    private var task: Task<Void, Never>?
    private var sentSeq = 0
    private var lastSent = Date.distantPast
    private var lastIssues: [Issue] = []
    private var sendFull = false
    private var crashSent: String?
    private let started = Date()

    init(settings: AppSettings, store: EventStore, camera: CameraController, led: LEDController,
         printer: PrintService, uploads: UploadQueue) {
        self.settings = settings
        self.store = store
        self.camera = camera
        self.led = led
        self.printer = printer
        self.uploads = uploads
        crashSent = UserDefaults.standard.string(forKey: "diagCrashSent")
    }

    func start() {
        guard task == nil else { return }
        UIDevice.current.isBatteryMonitoringEnabled = true
        PrintLog.shared.add("app", "gestart, versie \(Self.version)")
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            while !Task.isCancelled {
                guard let self else { return }
                // Elke minuut, en meteen als er een storing bijkomt of verdwijnt
                let issues = self.issues()
                if issues != self.lastIssues || Date().timeIntervalSince(self.lastSent) >= 60 {
                    await self.send(issues)
                }
                try? await Task.sleep(nanoseconds: 10_000_000_000)
            }
        }
    }

    static var version: String {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }

    // MARK: Storingen

    func issues() -> [Issue] {
        var out: [Issue] = []
        let station = settings.isStation
        let ev = store.current
        if ev == nil {
            out.append(Issue(code: "no_event", level: "warning", text: "Geen event gekozen"))
        }
        if let e = store.lastError {
            out.append(Issue(code: "sync", level: "warning", text: e))
        }
        // Printer
        if let ev, ev.settings.print.enabled {
            let profile = ev.layout.printerProfile
            if printer.printerName(profile) == nil {
                out.append(Issue(code: "printer_missing", level: "error", text: "Geen printer ingesteld voor \(profile.title)"))
            } else if printer.directEnabled {
                let age = printer.contactAge(profile)
                if (age.map { $0 > 120 } ?? (Date().timeIntervalSince(started) > 90)) {
                    let name = printer.printerName(profile) ?? "printer"
                    out.append(Issue(code: "printer_offline", level: "error",
                                     text: "\(name) reageert niet" + (age.map { " (al \(Int($0 / 60)) min)" } ?? "")))
                }
            }
            // Storingen die de printserver doorgeeft (papier op, lint op, papierstoring, klep open …)
            if let h = printer.health[profile], Date().timeIntervalSince(h.at) < 300 {
                let name = printer.printerName(profile) ?? "Printer"
                for p in h.problems { out.append(Issue(code: p.code, level: p.level, text: "\(name): \(p.text)")) }
            }
            if let lp = printer.lastPrint, !lp.ok, Date().timeIntervalSince(lp.at) < 1800 {
                out.append(Issue(code: "print_failed", level: "error", text: lp.text))
            }
        }
        // Uploads
        if uploads.pendingCount > 0, let err = uploads.lastError {
            out.append(Issue(code: "uploads", level: "warning", text: "\(uploads.pendingCount) wachten op upload: \(err)"))
        } else if uploads.pendingCount >= 15 {
            out.append(Issue(code: "uploads", level: "warning", text: "\(uploads.pendingCount) foto's wachten op upload"))
        }
        // Camera en LED (niet in de deelstation-stand)
        if !station {
            if camera.authorized == false {
                out.append(Issue(code: "camera", level: "error", text: "Geen toegang tot de camera"))
            } else if let err = camera.errorText {
                out.append(Issue(code: "camera", level: "error", text: err))
            }
            if settings.ledEnabled, led.state != .connected {
                out.append(Issue(code: "led", level: "warning", text: "LED-ring: " + led.state.text))
            }
        }
        // Batterij
        let dev = UIDevice.current
        if dev.batteryLevel >= 0, dev.batteryState == .unplugged {
            let pct = Int(dev.batteryLevel * 100)
            if pct <= 10 {
                out.append(Issue(code: "battery", level: "error", text: "Batterij bijna leeg (\(pct)%), niet aan de lader"))
            } else if pct <= 25 {
                out.append(Issue(code: "battery", level: "warning", text: "Batterij \(pct)%, niet aan de lader"))
            }
        }
        // Opslag
        if let free = Self.freeSpace(), free < 2_000_000_000 {
            out.append(Issue(code: "storage", level: free < 500_000_000 ? "error" : "warning",
                             text: "Bijna vol: nog \(ByteCountFormatter.string(fromByteCount: free, countStyle: .file)) vrij"))
        }
        if let crash = CrashLog.last, crash != crashSent {
            out.append(Issue(code: "crash", level: "warning", text: "App is vastgelopen (crashmelding meegestuurd)"))
        }
        return out
    }

    private static func freeSpace() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return v?.volumeAvailableCapacityForImportantUsage
    }

    // MARK: Versturen

    private func payload(_ issues: [Issue]) -> ([String: Any], Int) {
        let dev = UIDevice.current
        WiFiInfo.shared.refresh()          // voor de volgende keer (antwoord komt asynchroon)
        var p: [String: Any] = [
            "app": "ipad",
            "version": Self.version,
            "os": "\(dev.systemName) \(dev.systemVersion)",
            "model": Self.modelName,
            "mode": settings.isStation ? "station" : "booth",
            "battery": dev.batteryLevel >= 0 ? Int(dev.batteryLevel * 100) : -1,
            "charging": dev.batteryState == .charging || dev.batteryState == .full,
            "storage_free": Self.freeSpace() ?? -1,
            "wifi": WiFiInfo.shared.ssid ?? (WiFiInfo.shared.needsPermission ? "(geen toegang tot locatie)" : ""),
            "issues": issues.map { ["code": $0.code, "level": $0.level, "text": $0.text] },
        ]
        if let ev = store.current {
            p["event"] = ["id": ev.id, "name": ev.name]
        }
        p["printers"] = PrinterProfile.allCases.compactMap { prof -> [String: Any]? in
            guard let name = printer.printerName(prof) else { return nil }
            var d: [String: Any] = ["profile": prof.rawValue, "name": name,
                                    "url": printer.printerURL(prof) ?? ""]
            if let age = printer.contactAge(prof) { d["contact_age"] = Int(age) }
            if let h = printer.health[prof] {
                var st: [String: Any] = ["state": h.state, "reasons": h.reasons, "message": h.message, "summary": h.summary,
                                         "age": Int(Date().timeIntervalSince(h.at))]
                if let n = h.remaining { st["remaining"] = n }
                if !h.markerLevels.isEmpty { st["marker_levels"] = h.markerLevels }
                if let c = h.wcmCode { st["wcm_code"] = c; st["wcm_text"] = h.wcmText; st["severity"] = h.wcmSeverity }
                if !h.media.isEmpty { st["media"] = h.media }
                if let n = h.lifeCounter { st["life_counter"] = n }
                d["status"] = st
            }
            return d
        }
        if let lp = printer.lastPrint {
            p["last_print"] = ["ok": lp.ok, "ago": Int(Date().timeIntervalSince(lp.at)), "text": lp.text]
        }
        p["uploads"] = ["pending": uploads.pendingCount, "error": uploads.lastError ?? "", "online": uploads.online]
        p["camera"] = ["authorized": camera.authorized ?? false, "running": camera.running, "error": camera.errorText ?? ""]
        p["led"] = ["enabled": settings.ledEnabled, "state": led.state.text, "name": led.deviceName ?? ""]
        if let s = store.lastSync { p["last_sync_ago"] = Int(Date().timeIntervalSince(s)) }

        let log = PrintLog.shared
        let next: Int
        if sendFull {
            let all = log.text
            p["log_full"] = all
            next = log.lines(after: Int.max).seq
        } else {
            let fresh = log.lines(after: sentSeq)
            p["log"] = fresh.lines
            next = fresh.seq
        }
        if let crash = CrashLog.last, crash != crashSent { p["crash"] = crash }
        return (p, next)
    }

    private func send(_ issues: [Issue]) async {
        guard let api = APIClient(settings: settings) else { return }
        let (body, next) = payload(issues)
        do {
            let resp = try await api.sendStatus(body)
            BoothAccount.received(resp["booth"])     // pincodes e.d. van de website, elke minuut bijgewerkt
            sentSeq = next
            lastSent = Date()
            lastIssues = issues
            if body["log_full"] != nil { sendFull = false }
            if let crash = body["crash"] as? String {
                crashSent = crash
                UserDefaults.standard.set(crash, forKey: "diagCrashSent")
            }
            if let cmd = resp["command"] as? String, cmd == "full_log" {
                sendFull = true
                lastSent = .distantPast    // meteen opnieuw, nu met het hele logboek
            }
            // Prints die op de website zijn aangevraagd (Foto's › selecteren › Printen)
            if let jobs = resp["print_jobs"] as? [[String: Any]], !jobs.isEmpty {
                let profile = store.current?.layout.printerProfile ?? .strip
                Task { @MainActor in
                    for job in jobs {
                        guard let s = job["url"] as? String, let url = URL(string: s) else { continue }
                        let copies = max(1, min(5, job["copies"] as? Int ?? 1))
                        let name = job["name"] as? String ?? "Website"
                        do {
                            let (data, resp) = try await URLSession.shared.data(from: url)
                            guard (resp as? HTTPURLResponse)?.statusCode == 200, let img = UIImage(data: data) else {
                                PrintLog.shared.add("print", "print van de website kon niet worden opgehaald (\(name))")
                                continue
                            }
                            PrintLog.shared.add("print", "print via de website: \(copies)× \(name)")
                            _ = await printer.print(sheet: img, copies: copies, profile: profile, jobName: name)
                        } catch {
                            PrintLog.shared.add("print", "print van de website ophalen mislukt: \(error.localizedDescription)")
                        }
                    }
                }
            }
            if let cmd = resp["command"] as? String, cmd == "sync" {
                // Synchronisatie op afstand (website › Apparaten): event opnieuw ophalen, komende week klaarzetten
                PrintLog.shared.add("sync", "synchronisatie op afstand gevraagd via de website")
                let id = store.current?.id ?? settings.selectedEventId
                Task { @MainActor in
                    var waited = 0
                    while store.isBusy() && waited < 600 { try? await Task.sleep(nanoseconds: 5_000_000_000); waited += 5 }
                    if let id { await store.sync(id: id, settings: settings) }
                    await store.prefetch(settings: settings)
                }
            }
        } catch {
            // Geen verbinding: volgende keer opnieuw (de regels blijven bewaard)
            lastSent = Date()
        }
    }

    static let modelName: String = {
        var info = utsname()
        uname(&info)
        let id = withUnsafePointer(to: &info.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
        }
        return id   // bijv. iPad13,18; de website zet dit om naar een leesbare naam
    }()
}
