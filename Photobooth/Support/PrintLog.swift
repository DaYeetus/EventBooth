import Foundation

/// Logboek (voor ontwikkelaars) van alles rond printen, met tijden in milliseconden.
/// Thread-safe; wordt bewaard in Bestanden › Op mijn iPad › Photobooth › printlog.txt.
final class PrintLog: @unchecked Sendable {
    static let shared = PrintLog()

    private let lock = NSLock()
    private var lines: [String] = []
    /// Volgnummer van de laatste regel (voor het doorsturen naar de website: alleen nieuwe regels)
    private var seq = 0
    private let maxLines = 1500
    private let fileURL: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return docs.appendingPathComponent("printlog.txt")
    }()
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    var enabled: Bool {
        get { UserDefaults.standard.object(forKey: "printLogEnabled") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "printLogEnabled") }
    }

    private init() {
        if let text = try? String(contentsOf: fileURL, encoding: .utf8) {
            lines = Array(text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init).suffix(maxLines))
        }
    }

    /// Tijdstip voor het meten van een duur
    static func now() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

    /// Milliseconden sinds `since`
    static func ms(_ since: UInt64) -> String {
        let d = Double(DispatchTime.now().uptimeNanoseconds &- since) / 1_000_000
        return String(format: "%.0f ms", d)
    }

    func add(_ tag: String, _ text: String) {
        guard enabled else { return }
        let line = "\(stamp.string(from: Date()))  [\(tag)] \(text)"
        lock.lock()
        lines.append(line)
        seq += 1
        if lines.count > maxLines { lines.removeFirst(lines.count - maxLines) }
        let snapshot = lines.count % 20 == 0 ? lines : nil
        lock.unlock()
        appendToFile(line, rewrite: snapshot)
    }

    /// Regels na volgnummer `after` (max. `limit`), plus het nieuwe volgnummer
    func lines(after: Int, limit: Int = 400) -> (lines: [String], seq: Int) {
        lock.lock(); defer { lock.unlock() }
        let fresh = max(0, min(seq - after, lines.count))
        return (Array(lines.suffix(fresh).suffix(limit)), seq)
    }

    var text: String {
        lock.lock(); defer { lock.unlock() }
        return lines.joined(separator: "\n")
    }

    func clear() {
        lock.lock(); lines.removeAll(); lock.unlock()
        try? "".write(to: fileURL, atomically: true, encoding: .utf8)
    }

    private func appendToFile(_ line: String, rewrite: [String]?) {
        lock.lock(); defer { lock.unlock() }
        if let rewrite {
            // af en toe het bestand inkorten tot het maximum
            try? (rewrite.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
            return
        }
        guard let data = (line + "\n").data(using: .utf8) else { return }
        if let h = try? FileHandle(forWritingTo: fileURL) {
            _ = try? h.seekToEnd()
            try? h.write(contentsOf: data)
            try? h.close()
        } else {
            try? data.write(to: fileURL)
        }
    }
}
