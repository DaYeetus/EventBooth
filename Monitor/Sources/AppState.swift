import Foundation
import SwiftUI
import UIKit
import UserNotifications

/// Centrale toestand van de app: inlog, apparatenlijst en pushinstellingen.
@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var server: String = UserDefaults.standard.string(forKey: "server") ?? API.defaultServer
    @Published var token: String? = Keychain.get("token")
    @Published var userName: String = UserDefaults.standard.string(forKey: "userName") ?? ""
    @Published var accountName: String = UserDefaults.standard.string(forKey: "accountName") ?? ""

    @Published var devices: [DeviceSummary] = []
    @Published var lastError: String?
    @Published var lastLoaded: Date?
    @Published var loading = false

    /// Meldingsinstellingen: op de telefoon bewaard (en naar de server gestuurd), zodat ze na herstarten blijven
    @Published var prefs: PushPrefs = AppState.storedPrefs() {
        didSet {
            if let d = try? JSONEncoder().encode(prefs) { UserDefaults.standard.set(d, forKey: "pushPrefs") }
        }
    }

    private static func storedPrefs() -> PushPrefs {
        if let d = UserDefaults.standard.data(forKey: "pushPrefs"), let p = try? JSONDecoder().decode(PushPrefs.self, from: d) {
            return p
        }
        return PushPrefs(codes: ["printer_paper_out", "printer_jam", "printer_ribbon_out", "printer_door", "offline"],
                         sound: true, resolved: false, delay: 2)
    }
    @Published var categories: [PushCategory] = []
    @Published var serverPush = true
    @Published var pushAllowed: Bool? = nil
    @Published var openDeviceId: Int?          // door tikken op een melding

    var pushToken: String? {
        get { UserDefaults.standard.string(forKey: "pushToken") }
        set { UserDefaults.standard.set(newValue, forKey: "pushToken") }
    }

    var api: API { API(server: server, token: token) }
    var loggedIn: Bool { token != nil }

    // MARK: inloggen

    func login(email: String, password: String) async throws {
        let a = API(server: server, token: nil)
        let r = try await a.request("POST", "/login",
                                    body: ["email": email, "password": password, "name": UIDevice.current.name],
                                    as: LoginResponse.self)
        Keychain.set(r.token, for: "token")
        UserDefaults.standard.set(server, forKey: "server")
        UserDefaults.standard.set(r.user.name, forKey: "userName")
        UserDefaults.standard.set(r.account, forKey: "accountName")
        token = r.token
        userName = r.user.name
        accountName = r.account
        await refresh()
        await setupPush()
    }

    func logout() async {
        _ = try? await api.request("POST", "/logout", as: OkResponse.self)
        clearLogin()
    }

    private func clearLogin() {
        Keychain.set(nil, for: "token")
        token = nil
        devices = []
        UNUserNotificationCenter.current().setBadgeCount(0, withCompletionHandler: nil)
    }

    private func handle(_ error: Error) {
        if let e = error as? APIError, e.status == 401 {
            clearLogin()
            lastError = e.message
            return
        }
        lastError = (error as? APIError)?.message ?? error.localizedDescription
    }

    // MARK: apparaten

    func refresh() async {
        guard loggedIn else { return }
        loading = true
        defer { loading = false }
        do {
            let r = try await api.request("GET", "/devices", as: DevicesResponse.self)
            devices = r.devices
            lastError = nil
            lastLoaded = Date()
            let errors = r.devices.reduce(0) { $0 + $1.errorCount }
            try? await UNUserNotificationCenter.current().setBadgeCount(errors)
        } catch {
            handle(error)
        }
    }

    func detail(_ id: Int) async throws -> DeviceDetail {
        do {
            return try await api.request("GET", "/devices/\(id)", as: DeviceResponse.self).device
        } catch {
            handle(error)
            throw error
        }
    }

    func log(_ id: Int, day: String) async throws -> String {
        try await api.request("GET", "/devices/\(id)/log?day=\(day)", as: LogResponse.self).log
    }

    func command(_ id: Int, _ cmd: String) async throws {
        _ = try await api.request("POST", "/devices/\(id)/command", body: ["command": cmd], as: OkResponse.self)
    }

    // MARK: push

    func setupPush() async {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            let ok = (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
            pushAllowed = ok
        } else {
            pushAllowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        }
        if pushAllowed == true {
            UIApplication.shared.registerForRemoteNotifications()
        }
        await loadPrefs()
    }

    func loadPrefs() async {
        guard loggedIn else { return }
        if let r = try? await api.request("GET", "/push", as: PushResponse.self) {
            // Alleen overnemen als er op deze telefoon nog niets bewaard is (bijv. na herinstalleren)
            if UserDefaults.standard.data(forKey: "pushPrefs") == nil, pushToken != nil { prefs = r.prefs }
            categories = r.categories ?? []
            serverPush = r.configured ?? true
        }
    }

    /// Door de AppDelegate aangeroepen zodra Apple het push-adres van deze telefoon geeft
    func didRegister(token: String) async {
        pushToken = token
        await savePrefs()
    }

    func savePrefs() async {
        guard loggedIn, let t = pushToken else { return }
        let body: [String: Any] = ["token": t, "prefs": ["codes": prefs.codes, "sound": prefs.sound, "resolved": prefs.resolved, "delay": prefs.delay]]
        do {
            let saved = try await api.request("POST", "/push", body: body, as: PushResponse.self).prefs
            if saved != prefs { prefs = saved }
        } catch {
            handle(error)
        }
    }

    func testPush() async -> String {
        do {
            _ = try await api.request("POST", "/push/test", as: OkResponse.self)
            return "Testmelding verstuurd. Hij komt binnen een paar seconden binnen."
        } catch {
            return (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}
