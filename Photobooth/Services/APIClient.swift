import Foundation

struct APIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Praat met de website (zie photobooth-private/src/controllers/api.php).
struct APIClient {
    let baseURL: URL
    let key: String

    init?(settings: AppSettings) {
        let trimmed = settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.isServerConfigured, let url = URL(string: trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed) else { return nil }
        baseURL = url
        key = settings.deviceKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 30
        c.timeoutIntervalForResource = 1800   // ruim, voor grote startscherm-video's
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: c)
    }()

    private func request(_ path: String, method: String = "GET") -> URLRequest {
        var r = URLRequest(url: baseURL.appendingPathComponent(path))
        r.httpMethod = method
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        r.setValue("application/json", forHTTPHeaderField: "Accept")
        Self.addInstallHeaders(&r)
        return r
    }

    /// Eén code werkt op één apparaat: de website herkent dit apparaat aan deze ID
    static func addInstallHeaders(_ r: inout URLRequest) {
        r.setValue(AppSettings.installID, forHTTPHeaderField: "X-Install-Id")
        // Alleen gewone tekens in een HTTP-header (bijv. ’ en é eruit)
        let ascii = String(AppSettings.installName.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: nil)
            .unicodeScalars.filter { $0.isASCII && $0.value >= 32 && $0.value < 127 }.map(Character.init))
        r.setValue(String(ascii.prefix(150)), forHTTPHeaderField: "X-Install-Name")
    }

    /// Antwoord van de website over de code doorgeven aan de app (demostand aan/uit)
    static func reportCode(status: Int, data: Data) {
        if (200..<300).contains(status) {
            NotificationCenter.default.post(name: .pbCodeAccepted, object: nil)
            return
        }
        guard [401, 403, 409].contains(status),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let code = obj["code"] as? String, ["invalid_code", "account_disabled", "in_use"].contains(code) else { return }
        NotificationCenter.default.post(name: .pbCodeRejected, object: obj["error"] as? String)
    }

    private func check(_ data: Data, _ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError(message: "Geen antwoord van de server") }
        Self.reportCode(status: http.statusCode, data: data)
        guard (200..<300).contains(http.statusCode) else {
            if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let msg = obj["error"] as? String {
                throw APIError(message: msg)
            }
            if http.statusCode == 404 { throw APIError(message: "Niet gevonden (404). Klopt het server-adres?") }
            throw APIError(message: "Serverfout (\(http.statusCode))")
        }
    }

    func ping() async throws -> String {
        let (data, resp) = try await Self.session.data(for: request("api/v1/ping"))
        try check(data, resp)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        BoothAccount.received(obj?["booth"])
        let device = obj?["device"] as? String ?? "?"
        let account = obj?["account"] as? String ?? ""
        return account.isEmpty ? device : "\(device) · \(account)"
    }

    func events(all: Bool = false) async throws -> [EventSummary] {
        var r = request("api/v1/events")
        if all, var c = URLComponents(url: r.url!, resolvingAgainstBaseURL: false) {
            c.queryItems = [URLQueryItem(name: "all", value: "1")]
            r.url = c.url
        }
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(EventsResponse.self, from: data).events
    }

    /// Ruwe JSON van één event (wordt zo in de cache bewaard)
    func eventData(id: Int) async throws -> Data {
        let (data, resp) = try await Self.session.data(for: request("api/v1/events/\(id)"))
        try check(data, resp)
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] { BoothAccount.received(obj["booth"]) }
        return data
    }

    private struct VersionResponse: Codable { let version: String }

    /// Korte vingerafdruk van het event; goedkoop genoeg om elke paar seconden op te vragen
    func eventVersion(id: Int) async throws -> String {
        var r = request("api/v1/events/\(id)/version")
        r.timeoutInterval = 8
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
        return try JSONDecoder().decode(VersionResponse.self, from: data).version
    }

    /// LED-instellingen van een event online opslaan (vanaf de iPad)
    func saveLED(eventId: Int, _ led: LEDSettings) async throws {
        var r = request("api/v1/events/\(eventId)/led", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        r.httpBody = try e.encode(led)
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
    }

    struct LEDFavorite: Codable, Identifiable, Hashable {
        let number: Int
        let name: String
        var preview: LEDPreview?
        var has_preview: Bool?
        var id: Int { number }
    }

    private struct FavoritesResponse: Codable { let favorites: [LEDFavorite] }

    /// Favoriete ingebouwde loopjes (gedeeld met de website)
    func ledFavorites() async throws -> [LEDFavorite] {
        let (data, resp) = try await Self.session.data(for: request("api/v1/led-favorites"))
        try check(data, resp)
        return try JSONDecoder().decode(FavoritesResponse.self, from: data).favorites
    }

    /// Naam opslaan; een lege naam verwijdert de favoriet. Geeft de nieuwe lijst terug.
    func saveLEDFavorite(number: Int, name: String, preview: LEDPreview? = nil) async throws -> [LEDFavorite] {
        var r = request("api/v1/led-favorites", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["number": number, "name": name]
        if let preview {
            body["preview"] = ["effect": preview.effect, "colors": preview.colors, "speed": preview.speed]
        }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
        return try JSONDecoder().decode(FavoritesResponse.self, from: data).favorites
    }

    func download(_ urlString: String, to dest: URL) async throws {
        guard let url = URL(string: urlString) else { throw APIError(message: "Ongeldige bestandslink") }
        var r = URLRequest(url: url)
        r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        Self.addInstallHeaders(&r)
        let (tmp, resp) = try await Self.session.download(for: r)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw APIError(message: "Download mislukt (\(http.statusCode))")
        }
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: tmp, to: dest)
    }

    struct VerifyResult { let missing: [String]; let count: Int; let photosDeleted: Bool }

    /// Welke sessies staan echt (met bestand) op de server?
    /// Deelstation: alle foto's van het event (nieuwste eerst) + instellingen
    func station(eventId: Int) async throws -> StationResponse {
        let (data, resp) = try await Self.session.data(for: request("api/v1/events/\(eventId)/station"))
        try check(data, resp)
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(StationResponse.self, from: data)
    }

    struct PrintedResult: Decodable { let printCount: Int; let totalPrints: Int }

    /// Deelstation: geprinte exemplaren bijtellen
    func markPrinted(eventId: Int, token: String, add: Int) async throws -> PrintedResult {
        var r = request("api/v1/events/\(eventId)/sessions/\(token)/printed", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["add": add])
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(PrintedResult.self, from: data)
    }

    func verifySessions(eventId: Int, tokens: [String]) async throws -> VerifyResult {
        var r = request("api/v1/events/\(eventId)/verify", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["tokens": tokens])
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard obj["ok"] as? Bool == true else { throw APIError(message: "Onverwacht antwoord van de server") }
        return VerifyResult(missing: obj["missing"] as? [String] ?? [], count: obj["count"] as? Int ?? 0,
                            photosDeleted: obj["photos_deleted"] as? Bool ?? false)
    }

    /// Printlog en crashmelding online zetten (alleen zichtbaar op de ontwikkelaarspagina)
    /// Diagnose op afstand: status + nieuwe logregels; antwoord kan een opdracht bevatten (bijv. volledig logboek)
    func sendStatus(_ body: [String: Any]) async throws -> [String: Any] {
        var r = request("api/v1/status", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        r.timeoutInterval = 20
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }

    /// Code uit dit apparaat halen (de code is daarna vrij voor een ander apparaat)
    func releaseCode() async throws {
        let (data, resp) = try await Self.session.data(for: request("api/v1/release", method: "POST"))
        try check(data, resp)
    }

    /// Sessie van de server verwijderen (gast wil de foto niet digitaal bewaren)
    func deleteSession(eventId: Int, token: String) async throws {
        let r = request("api/v1/events/\(eventId)/sessions/\(token)/delete", method: "POST")
        let (data, resp) = try await Self.session.data(for: r)
        if (resp as? HTTPURLResponse)?.statusCode == 404 { return }   // event bestaat niet meer: niets te verwijderen
        try check(data, resp)
    }

    /// Crashmelding naar het crashlogboek van de developer
    func sendCrash(_ text: String) async throws {
        var r = request("api/v1/crash", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let info = Bundle.main.infoDictionary
        let version = "\(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))"
        r.httpBody = try JSONSerialization.data(withJSONObject: ["crash": text, "app": "ipad", "app_version": version])
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
    }

    func uploadDevLog(printlog: String, crash: String?) async throws {
        var r = request("api/v1/devlog", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["printlog": printlog]
        if let crash { body["crash"] = crash }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
    }

    // MARK: Event aanpassen vanaf de iPad

    /// Velden van het event aanpassen (alleen wat in `fields` staat)
    func updateEvent(id: Int, _ fields: [String: Any]) async throws {
        var r = request("api/v1/events/\(id)/info", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONSerialization.data(withJSONObject: fields)
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
    }

    /// Kopie van een event met alles erop en eraan; geeft het nieuwe id terug
    func duplicateEvent(id: Int, name: String?, date: String?) async throws -> Int {
        var r = request("api/v1/events/\(id)/duplicate", method: "POST")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [:]
        if let name, !name.isEmpty { body["name"] = name }
        if let date { body["event_date"] = date }
        r.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await Self.session.data(for: r)
        try check(data, resp)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let newId = obj?["id"] as? Int else { throw APIError(message: "Onverwacht antwoord van de server") }
        return newId
    }

    /// Startscherm (foto/mp4) of printontwerp uploaden. Geeft de melding van de server terug.
    func uploadEventMedia(id: Int, purpose: String, file: URL, mime: String, fields: [String: String] = [:]) async throws -> String {
        let boundary = "pb-\(UUID().uuidString)"
        let bodyURL = FileManager.default.temporaryDirectory.appendingPathComponent("media-\(UUID().uuidString).body")
        _ = FileManager.default.createFile(atPath: bodyURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: bodyURL)
        defer { try? fh.close(); try? FileManager.default.removeItem(at: bodyURL) }
        func field(_ name: String, _ value: String) {
            fh.write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        field("purpose", purpose)
        for (k, v) in fields { field(k, v) }
        let safeName = file.lastPathComponent.replacingOccurrences(of: "\"", with: "")
        fh.write("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\nContent-Type: \(mime)\r\n\r\n".data(using: .utf8)!)
        let src = try FileHandle(forReadingFrom: file)
        while let chunk = try src.read(upToCount: 4 << 20), !chunk.isEmpty { fh.write(chunk) }
        try src.close()
        fh.write("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        try fh.close()

        var r = request("api/v1/events/\(id)/media", method: "POST")
        r.timeoutInterval = 120   // trage 4G-upload of server die nog foto's verwerkt: niet na 30 s opgeven
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await Self.session.upload(for: r, fromFile: bodyURL)
        try check(data, resp)
        let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return obj?["message"] as? String ?? "Geüpload."
    }

    /// Upload van een sessie. Mag vaker gebeuren met hetzelfde token (de server overschrijft).
    func uploadSession(eventId: Int, token: String, takenAt: Date, printCount: Int, strip: URL?, photos: [URL],
                       kind: String? = nil, media: URL? = nil, poster: URL? = nil) async throws {
        let boundary = "pb-\(UUID().uuidString)"
        let bodyURL = FileManager.default.temporaryDirectory.appendingPathComponent("upload-\(token).body")
        _ = FileManager.default.createFile(atPath: bodyURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: bodyURL)
        defer { try? fh.close(); try? FileManager.default.removeItem(at: bodyURL) }

        func field(_ name: String, _ value: String) {
            fh.write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        func file(_ name: String, _ url: URL) throws {
            let type = ["gif": "image/gif", "mp4": "video/mp4"][url.pathExtension.lowercased()] ?? "image/jpeg"
            fh.write("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(url.lastPathComponent)\"\r\nContent-Type: \(type)\r\n\r\n".data(using: .utf8)!)
            fh.write(try Data(contentsOf: url))
            fh.write("\r\n".data(using: .utf8)!)
        }

        field("token", token)
        field("taken_at", ISO8601DateFormatter().string(from: takenAt))
        field("print_count", String(printCount))
        if let kind { field("kind", kind) }
        if let strip { try file("strip", strip) }
        if let media { try file("media", media) }
        if let poster { try file("poster", poster) }
        for p in photos { try file("photos[]", p) }
        fh.write("--\(boundary)--\r\n".data(using: .utf8)!)
        try fh.close()

        var r = request("api/v1/events/\(eventId)/sessions", method: "POST")
        r.timeoutInterval = 120   // trage 4G-upload of server die nog foto's verwerkt: niet na 30 s opgeven
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        let (data, resp) = try await Self.session.upload(for: r, fromFile: bodyURL)
        try check(data, resp)
    }
}
