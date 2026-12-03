import Foundation
import MetricKit

/// Onthoudt waarom de app de vorige keer is afgesloten en stuurt dat bij de volgende start naar het
/// crashlogboek van de developer op de website (Crashes). Vangt:
/// - Objective-C-uitzonderingen (NSException)
/// - harde crashes (signalen zoals SIGSEGV/SIGTRAP; o.a. Swift-fouten zoals index buiten bereik)
/// - crashrapporten van iOS zelf (MetricKit, komen een volgende keer binnen)
enum CrashLog {
    static let key = "lastCrash"
    static let sentKey = "lastCrashSent"

    /// Bestand waar de signaal-handler in schrijft (vooraf als C-string klaargezet: in een
    /// signaal-handler mag geen geheugen worden aangevraagd)
    private static let signalFile: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("crash-signal.txt")
    nonisolated(unsafe) private static var signalPath: UnsafeMutablePointer<CChar>? = nil

    static func install() {
        // Melding van een signaal-crash van de vorige keer overnemen
        if let txt = try? String(contentsOf: signalFile, encoding: .utf8), !txt.isEmpty {
            save("Crash (signaal) bij vorige start\n" + txt)
            try? FileManager.default.removeItem(at: signalFile)
        }
        NSSetUncaughtExceptionHandler { e in
            let text = "\(Date())\n\(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.prefix(25).joined(separator: "\n")
            CrashLog.save(text)
            UserDefaults.standard.synchronize()
        }
        signalPath = strdup(signalFile.path)
        for sig in [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE] {
            signal(sig, crashSignalHandler)
        }
        MXMetricManager.shared.add(MetricKitReceiver.shared)
    }

    static func save(_ text: String) {
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        UserDefaults.standard.set("App \(version)\n" + text, forKey: key)
    }

    static var last: String? { UserDefaults.standard.string(forKey: key) }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }

    /// Nog niet verstuurde crash naar de website sturen
    @MainActor static func sendIfNeeded(settings: AppSettings) {
        guard let text = last, text != UserDefaults.standard.string(forKey: sentKey),
              let api = APIClient(settings: settings) else { return }
        Task {
            if (try? await api.sendCrash(text)) != nil {
                UserDefaults.standard.set(text, forKey: sentKey)
            }
        }
    }

    /// Alleen async-signal-safe aanroepen: open/write/backtrace_symbols_fd
    fileprivate static func writeSignal(_ sig: Int32) {
        guard let path = signalPath else { return }
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        guard fd >= 0 else { return }
        var msg: StaticString = "Signaal "
        switch sig {
        case SIGSEGV: msg = "SIGSEGV (geheugenfout)\n"
        case SIGBUS: msg = "SIGBUS (geheugenfout)\n"
        case SIGILL: msg = "SIGILL\n"
        case SIGTRAP: msg = "SIGTRAP (Swift-fout, bijv. index buiten bereik of nil)\n"
        case SIGFPE: msg = "SIGFPE (rekenfout)\n"
        default: msg = "SIGABRT (afgebroken)\n"
        }
        _ = write(fd, msg.utf8Start, msg.utf8CodeUnitCount)
        var frames = [UnsafeMutableRawPointer?](repeating: nil, count: 64)
        let n = backtrace(&frames, 64)
        backtrace_symbols_fd(&frames, n, fd)
        close(fd)
    }
}

private func crashSignalHandler(_ sig: Int32) {
    CrashLog.writeSignal(sig)
    signal(sig, SIG_DFL)
    raise(sig)
}

/// Crashrapporten die iOS zelf maakt (komen meestal bij de volgende start binnen)
final class MetricKitReceiver: NSObject, MXMetricManagerSubscriber {
    static let shared = MetricKitReceiver()
    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            for c in p.crashDiagnostics ?? [] {
                let head = "Crashrapport van iOS (\(p.timeStampEnd))\n"
                    + "type: \(c.exceptionType?.stringValue ?? "?") code: \(c.exceptionCode?.stringValue ?? "?") signaal: \(c.signal?.stringValue ?? "?")\n"
                    + (c.terminationReason.map { "reden: \($0)\n" } ?? "")
                let json = String(data: c.jsonRepresentation(), encoding: .utf8) ?? ""
                CrashLog.save(head + String(json.prefix(150_000)))
            }
        }
    }
}
