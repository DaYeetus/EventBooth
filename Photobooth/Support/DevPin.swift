import CommonCrypto
import Foundation

/// Ontwikkelaarspin: wordt ingesteld op de website (ontwikkelaarsaccount). De iPad krijgt alleen een
/// PBKDF2-hash en kan de pin daarmee ook offline controleren.
enum DevPin {
    private struct Remote: Decodable { let salt: String; let iter: Int; let hash: String }

    private static var remote: Remote? {
        guard let s = Keychain.get("devPinRemote"), let d = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(Remote.self, from: d)
    }

    /// Is er al een pin ingesteld op de website (en ontvangen)?
    static var isSet: Bool { remote != nil }

    static func verify(_ pin: String) -> Bool {
        guard let r = remote, r.iter > 0, let pw = pin.data(using: .utf8), let salt = r.salt.data(using: .utf8) else { return false }
        var out = [UInt8](repeating: 0, count: 32)
        let status = pw.withUnsafeBytes { p in
            salt.withUnsafeBytes { s in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                                     p.bindMemory(to: Int8.self).baseAddress, pw.count,
                                     s.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(r.iter),
                                     &out, out.count)
            }
        }
        guard status == kCCSuccess else { return false }
        let hex = out.map { String(format: "%02x", $0) }.joined()
        // vergelijken zonder vroeg te stoppen
        guard hex.count == r.hash.count else { return false }
        return zip(hex.utf8, r.hash.lowercased().utf8).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
