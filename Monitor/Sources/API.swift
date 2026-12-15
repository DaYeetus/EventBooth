import Foundation
import Security

// MARK: - Modellen (zoals de website ze teruggeeft onder /mapi/)

struct Issue: Codable, Identifiable, Hashable {
    let id: Int
    let code: String
    let level: String
    let message: String
    let since: String
    /// Verbindingsmeldingen (geen internet, printserver onbereikbaar): gebeurt na elk event, telt niet als storing
    var isConnection: Bool { ["offline", "sync", "uploads", "printer_offline"].contains(code) }
    var isError: Bool { level == "error" && !isConnection }
}

struct PrinterInfo: Codable, Hashable {
    let name: String
    let profiles: [String]
    let contact_age: Int?
    let remaining: Int?
    let media: String?
    let counter: Int?
    let busy: Bool
}

struct EventRef: Codable, Hashable {
    let id: Int
    let name: String
}

struct DeviceSummary: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let app: String
    let version: String
    let online: Bool
    let age: Int?
    let has_status: Bool
    let event: EventRef?
    let battery: Int?
    let charging: Bool
    let wifi: String
    let issues: [Issue]
    let printer: PrinterInfo?
    let shared: Bool
    let owner: String?

    var errorCount: Int { issues.filter { $0.isError }.count }
    var otherIssues: [Issue] { issues.filter { !$0.isError } }
}

struct Row: Codable, Hashable {
    let label: String
    let value: String
    let tone: String
    let sub: String
}

struct InfoSection: Codable, Hashable {
    let title: String
    let rows: [Row]
}

struct HistoryItem: Codable, Hashable {
    let message: String
    let level: String
    let since: String
    let resolved: String
}

struct DeviceDetail: Codable, Hashable {
    let id: Int
    let name: String
    let app: String
    let version: String
    let online: Bool
    let age: Int?
    let has_status: Bool
    let event: EventRef?
    let battery: Int?
    let charging: Bool
    let issues: [Issue]
    let printer: PrinterInfo?
    let shared: Bool
    let owner: String?
    let sections: [InfoSection]
    let history: [HistoryItem]
    let log_days: [String]
    let can_control: Bool
}

struct PushPrefs: Codable, Equatable {
    var codes: [String]
    var sound: Bool
    var resolved: Bool
    var delay: Int
}

struct PushCategory: Codable, Hashable, Identifiable {
    let code: String
    let label: String
    var id: String { code }
}

struct APIError: LocalizedError {
    let message: String
    let status: Int
    var errorDescription: String? { message }
}

// MARK: - Opslag van inlog (sleutelhanger)

enum Keychain {
    static let service = "nl.eventvrienden.boothmonitor"

    static func set(_ value: String?, for key: String) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(q as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = q
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}

// MARK: - Verbinding met de website

final class API {
    static let defaultServer = "https://www.eventvrienden.nl/Photobooth"

    var server: String
    var token: String?

    init(server: String, token: String?) {
        self.server = server
        self.token = token
    }

    private func url(_ path: String) throws -> URL {
        var base = server.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        guard let u = URL(string: base + "/mapi" + path), u.scheme == "https" || u.host == "localhost" else {
            throw APIError(message: "Ongeldig serveradres (moet met https:// beginnen)", status: 0)
        }
        return u
    }

    func request<T: Decodable>(_ method: String, _ path: String, body: [String: Any]? = nil, as type: T.Type) async throws -> T {
        var r = URLRequest(url: try url(path), timeoutInterval: 20)
        r.httpMethod = method
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { r.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, resp) = try await URLSession.shared.data(for: r)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if !(200..<300).contains(status) {
            let msg = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
            throw APIError(message: msg ?? "Server gaf foutcode \(status)", status: status)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw APIError(message: "Onverwacht antwoord van de server", status: status)
        }
    }
}

// Antwoorden
struct LoginResponse: Decodable { let token: String; let user: UserInfo; let account: String }
struct UserInfo: Decodable { let name: String; let email: String }
struct MeResponse: Decodable { let user: UserInfo; let account: String; let push: Bool }
struct DevicesResponse: Decodable { let devices: [DeviceSummary] }
struct DeviceResponse: Decodable { let device: DeviceDetail }
struct LogResponse: Decodable { let day: String; let log: String }
struct OkResponse: Decodable { let ok: Bool? }
struct PushResponse: Decodable { let prefs: PushPrefs; let categories: [PushCategory]?; let configured: Bool? }

// MARK: - Datum/tijd

enum Fmt {
    static let iso: ISO8601DateFormatter = ISO8601DateFormatter()

    static func date(_ s: String) -> Date? { iso.date(from: s) }

    static func ago(_ seconds: Int?) -> String {
        guard let s = seconds else { return "onbekend" }
        if s < 60 { return "\(s) s geleden" }
        if s < 3600 { return "\(s / 60) min geleden" }
        if s < 86400 { return "\(s / 3600) uur geleden" }
        return "\(s / 86400) dagen geleden"
    }

    static func since(_ iso: String) -> String {
        guard let d = date(iso) else { return "" }
        return ago(Int(Date().timeIntervalSince(d)))
    }

    static func dateTime(_ iso: String) -> String {
        guard let d = date(iso) else { return iso }
        let f = DateFormatter()
        f.locale = Locale(identifier: "nl_NL")
        f.dateFormat = Calendar.current.isDateInToday(d) ? "HH:mm" : "d MMM HH:mm"
        return f.string(from: d)
    }

    static func day(_ ymd: String) -> String {
        let p = DateFormatter()
        p.dateFormat = "yyyy-MM-dd"
        guard let d = p.date(from: ymd) else { return ymd }
        if Calendar.current.isDateInToday(d) { return "Vandaag" }
        if Calendar.current.isDateInYesterday(d) { return "Gisteren" }
        let f = DateFormatter()
        f.locale = Locale(identifier: "nl_NL")
        f.dateFormat = "EEEE d MMM"
        return f.string(from: d).capitalized
    }
}
