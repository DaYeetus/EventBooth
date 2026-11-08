import Foundation

/// Onthoudt waarom de app de vorige keer is afgesloten, zodat je het in Beheer kunt zien en doorsturen.
enum CrashLog {
    static let key = "lastCrash"

    static func install() {
        NSSetUncaughtExceptionHandler { e in
            let text = "\(Date())\n\(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.prefix(25).joined(separator: "\n")
            UserDefaults.standard.set(text, forKey: CrashLog.key)
            UserDefaults.standard.synchronize()
        }
    }

    static var last: String? { UserDefaults.standard.string(forKey: key) }
    static func clear() { UserDefaults.standard.removeObject(forKey: key) }
}
