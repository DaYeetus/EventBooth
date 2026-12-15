import Foundation
import Network
import NetworkExtension

/// Houdt de iPad op het wifi-netwerk van de booth.
/// Na een stroomstoring (router/4G-modem opnieuw opgestart) wil iOS soms niet uit zichzelf terug, of
/// springt hij naar een ander bekend netwerk. Zodra er geen wifi is, of de iPad op een ander netwerk zit,
/// vraagt de app iOS om (opnieuw) met het booth-netwerk te verbinden. Is dat netwerk niet in de buurt,
/// dan gebeurt er niets en blijft de iPad waar hij is.
@MainActor
final class WiFiKeeper: ObservableObject {
    static let shared = WiFiKeeper()

    private static let ssidKey = "boothWifiSSID"
    private static let autoKey = "boothWifiAuto"
    private static let pwKey = "boothWifiPassword"

    @Published private(set) var ssid: String = UserDefaults.standard.string(forKey: WiFiKeeper.ssidKey) ?? ""
    @Published var enabled: Bool = UserDefaults.standard.object(forKey: WiFiKeeper.autoKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.autoKey) }
    }
    @Published private(set) var status: String = ""
    @Published private(set) var onWifi = true

    var hasPassword: Bool { Keychain.get(Self.pwKey) != nil }
    var configured: Bool { !ssid.isEmpty }

    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private var timer: Timer?
    private var lastAttempt = Date.distantPast
    private var lastLogged = ""
    private var started = false

    private init() {}

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            let ok = path.status == .satisfied
            Task { @MainActor in
                let keeper = WiFiKeeper.shared
                let was = keeper.onWifi
                keeper.onWifi = ok
                if was && !ok {
                    keeper.log("wifi-verbinding weg")
                    keeper.lastAttempt = .distantPast          // meteen proberen
                    Task { @MainActor in try? await Task.sleep(for: .seconds(5)); WiFiKeeper.shared.check() }
                } else if !was && ok {
                    keeper.log("wifi weer verbonden")
                    WiFiInfo.shared.refresh()
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "photobooth.wifikeeper"))
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { _ in
            Task { @MainActor in WiFiKeeper.shared.check() }
        }
        // Na het opstarten (bijv. na een stroomstoring) even wachten tot iOS zelf klaar is, dan controleren
        Task { @MainActor in try? await Task.sleep(for: .seconds(8)); WiFiKeeper.shared.check() }
    }

    /// Netwerk van de booth opslaan en er meteen mee verbinden (iOS vraagt dan eenmalig om toestemming)
    func save(ssid newSSID: String, password: String) {
        let s = newSSID.trimmingCharacters(in: .whitespacesAndNewlines)
        ssid = s
        UserDefaults.standard.set(s, forKey: Self.ssidKey)
        Keychain.set(password.isEmpty ? nil : password, for: Self.pwKey)
        log("booth-netwerk ingesteld: \(s.isEmpty ? "(geen)" : s)")
        if !s.isEmpty { join(reason: "ingesteld") }
    }

    func forget() {
        if !ssid.isEmpty { NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid) }
        save(ssid: "", password: "")
        status = ""
    }

    /// Elke 30 s en bij het wegvallen van wifi: zit de iPad nog op het booth-netwerk?
    func check() {
        guard enabled, configured else { return }
        WiFiInfo.shared.refresh()                       // voor de volgende controle
        if onWifi {
            // Verbonden: alleen ingrijpen als we zeker weten dat het een ander netwerk is
            guard let current = WiFiInfo.shared.ssid, current != ssid else {
                if WiFiInfo.shared.ssid == ssid { status = "Verbonden met \(ssid)" }
                return
            }
            guard Date().timeIntervalSince(lastAttempt) > 120 else { return }   // niet blijven duwen als het netwerk er niet is
            join(reason: "op ander netwerk (\(current))")
        } else {
            guard Date().timeIntervalSince(lastAttempt) > 25 else { return }
            join(reason: "geen wifi")
        }
    }

    func joinNow() {
        lastAttempt = .distantPast
        join(reason: "handmatig")
    }

    private func join(reason: String) {
        guard !ssid.isEmpty else { return }
        lastAttempt = Date()
        let s = ssid
        let pw = Keychain.get(Self.pwKey) ?? ""
        status = "Verbinden met \(s)…"
        log("verbinden met \(s) (\(reason))")
        Self.apply(ssid: s, password: pw) { result in
            Task { @MainActor in
                let k = WiFiKeeper.shared
                k.status = result
                k.log(result)
                try? await Task.sleep(for: .seconds(6)); WiFiInfo.shared.refresh()
            }
        }
    }

    /// Buiten de MainActor: iOS roept de terug-functie op een willekeurige thread aan
    nonisolated private static func apply(ssid: String, password: String, done: @escaping @Sendable (String) -> Void) {
        let cfg = password.isEmpty ? NEHotspotConfiguration(ssid: ssid)
                                   : NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        cfg.joinOnce = false
        NEHotspotConfigurationManager.shared.apply(cfg) { error in
            guard let error = error as NSError? else {
                done("Verbinden met \(ssid) aangevraagd")
                return
            }
            if error.domain == NEHotspotConfigurationErrorDomain {
                switch NEHotspotConfigurationError(rawValue: error.code) {
                case .alreadyAssociated: done("Verbonden met \(ssid)")
                case .userDenied: done("Geweigerd: tik op 'Verbind' als iOS om toestemming vraagt")
                case .invalidWPAPassphrase, .invalidWEPPassphrase: done("Wachtwoord van \(ssid) is ongeldig")
                case .invalidSSID: done("Netwerknaam is ongeldig")
                case .pending: done("Bezig met verbinden met \(ssid)…")
                default: done("\(ssid) niet gevonden of verbinden mislukt (\(error.code))")
                }
            } else {
                done("Verbinden mislukt: \(error.localizedDescription)")
            }
        }
    }

    private func log(_ text: String) {
        guard text != lastLogged else { return }
        lastLogged = text
        PrintLog.shared.add("wifi", text)
    }
}
