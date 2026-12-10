import Combine
import Foundation
import UIKit
import CoreGraphics

/// Camera-afstelling, per iPad bewaard (niet per event), zodat je ter plekke op het licht afstemt.
struct CameraTuning: Codable, Equatable {
    enum ExposureMode: String, Codable, CaseIterable, Identifiable {
        case auto, bias, manual
        var id: String { rawValue }
        var title: String {
            switch self {
            case .auto: return "Automatisch"
            case .bias: return "Automatisch + correctie"
            case .manual: return "Handmatig (ISO + sluitertijd)"
            }
        }
    }

    var whiteBalanceAuto = true
    var temperature: Float = 5200     // Kelvin
    var tint: Float = 0               // -150 ... 150
    var exposureMode: ExposureMode = .auto
    var bias: Float = 0               // EV, -3 ... 3
    var iso: Float = 200
    var shutterDenominator: Double = 125   // sluitertijd 1/x seconde
    var zoom: CGFloat = 1.0
}

/// Algemene instellingen van deze iPad. Alles wordt meteen bewaard.
final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var serverURL: String { didSet { defaults.set(serverURL, forKey: "serverURL") } }
    /// De photobooth-code (van de website, Apparaten). Zonder geldige code draait de app als demo.
    @Published var deviceKey: String { didSet { Keychain.set(deviceKey, for: "deviceKey") } }
    /// De server heeft de code geweigerd (bestaat niet, in gebruik op een ander apparaat, account uit)
    @Published var codeRejected: Bool { didSet { defaults.set(codeRejected, forKey: "codeRejected") } }
    @Published var codeMessage: String { didSet { defaults.set(codeMessage, forKey: "codeMessage") } }
    /// Demostand: geen code, of de code is geweigerd. Printen, delen en uploaden staan dan uit.
    var isDemo: Bool { normalizedKey.isEmpty || codeRejected }
    var normalizedKey: String { deviceKey.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var codeObservers: [NSObjectProtocol] = []
    @Published var selectedEventId: Int? { didSet { defaults.set(selectedEventId, forKey: "selectedEventId") } }
    @Published var adminPin: String { didSet { Keychain.set(adminPin, for: "adminPin") } }
    /// Aparte pincode voor het ontwikkelaarsmenu ("" = nog niet ingesteld)
    @Published var devPin: String { didSet { Keychain.set(devPin, for: "devPin") } }
    @Published var devLogAutoUpload: Bool { didSet { defaults.set(devLogAutoUpload, forKey: "devLogAutoUpload") } }
    @Published var printerURLs: [String: String] { didSet { defaults.set(printerURLs, forKey: "printerURLs") } }
    @Published var printerNames: [String: String] { didSet { defaults.set(printerNames, forKey: "printerNames") } }
    @Published var camera: CameraTuning { didSet { save(camera, "cameraTuning") } }
    @Published var ledPeripheralId: String? { didSet { defaults.set(ledPeripheralId, forKey: "ledPeripheralId") } }
    @Published var ledType: String { didSet { defaults.set(ledType, forKey: "ledType") } }
    @Published var ledEnabled: Bool { didSet { defaults.set(ledEnabled, forKey: "ledEnabled") } }
    /// "booth" = photobooth met camera, "station" = deelstation (foto's terugkijken, QR en printen)
    @Published var deviceMode: String { didSet { defaults.set(deviceMode, forKey: "deviceMode") } }
    var isStation: Bool { deviceMode == "station" }
    /// Beheermenu open (op het hoogste niveau getoond, zodat het open blijft bij wisselen photobooth/deelstation)
    @Published var adminOpen = false

    init() {
        serverURL = defaults.string(forKey: "serverURL") ?? "https://www.eventvrienden.nl/Photobooth"
        deviceKey = Keychain.get("deviceKey") ?? ""
        codeRejected = defaults.bool(forKey: "codeRejected")
        codeMessage = defaults.string(forKey: "codeMessage") ?? ""
        selectedEventId = defaults.object(forKey: "selectedEventId") as? Int
        adminPin = Keychain.get("adminPin") ?? "1234"
        devPin = Keychain.get("devPin") ?? ""
        devLogAutoUpload = defaults.object(forKey: "devLogAutoUpload") as? Bool ?? true
        printerURLs = defaults.dictionary(forKey: "printerURLs") as? [String: String] ?? [:]
        printerNames = defaults.dictionary(forKey: "printerNames") as? [String: String] ?? [:]
        ledPeripheralId = defaults.string(forKey: "ledPeripheralId")
        ledType = defaults.string(forKey: "ledType") ?? "sp105e"
        ledEnabled = defaults.object(forKey: "ledEnabled") as? Bool ?? true
        deviceMode = defaults.string(forKey: "deviceMode") ?? "booth"
        if let data = defaults.data(forKey: "cameraTuning"), let c = try? JSONDecoder().decode(CameraTuning.self, from: data) {
            camera = c
        } else {
            camera = CameraTuning()
        }
    }

    var isServerConfigured: Bool {
        URL(string: serverURL) != nil && normalizedKey.count >= 16
    }

    /// Luistert naar antwoorden van de website: een geweigerde code zet de app in de demostand,
    /// een geaccepteerde code haalt hem er weer uit. (Geen internet verandert niets.)
    func watchCodeStatus() {
        guard codeObservers.isEmpty else { return }
        // Pincode van het account (website › Instellingen) geldt voor alle booths
        codeObservers.append(NotificationCenter.default.addObserver(forName: .pbBoothPin, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, let pin = n.object as? String, pin.count >= 4, pin != self.adminPin else { return }
                self.adminPin = pin
            }
        })
        codeObservers.append(NotificationCenter.default.addObserver(forName: .pbCodeRejected, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.codeMessage = n.object as? String ?? "De code is niet (meer) geldig."
                if !self.codeRejected { self.codeRejected = true }
            }
        })
        codeObservers.append(NotificationCenter.default.addObserver(forName: .pbCodeAccepted, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.codeRejected else { return }
                self.codeRejected = false
                self.codeMessage = ""
            }
        })
    }

    /// Voor een account of code
    static let contactEmail = "bram01vd@outlook.com"

    /// Vaste, unieke ID van deze installatie (in de Keychain, blijft bewaard bij bijwerken van de app)
    static let installID: String = {
        if let id = Keychain.get("installId"), !id.isEmpty { return id }
        let id = UUID().uuidString
        Keychain.set(id, for: "installId")
        return id
    }()

    /// Naam waaraan je op de website ziet waar de code in zit
    static var installName: String {
        let d = UIDevice.current
        return "\(d.name) (\(DiagnosticsReporter.modelName))"
    }

    /// Aantal gemaakte prints per event (om het maximum te bewaken)
    func printCount(event: Int) -> Int { defaults.integer(forKey: "prints_\(event)") }
    func addPrints(_ n: Int, event: Int) { defaults.set(printCount(event: event) + n, forKey: "prints_\(event)") }
    func resetPrints(event: Int) { defaults.removeObject(forKey: "prints_\(event)") }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}

extension Notification.Name {
    /// De website weigerde de code (object: melding voor de gebruiker)
    static let pbCodeRejected = Notification.Name("pbCodeRejected")
    static let pbCodeAccepted = Notification.Name("pbCodeAccepted")
    /// Pincode van het account (object: String)
    static let pbBoothPin = Notification.Name("pbBoothPin")
    /// LED-strip-instellingen van het account zijn binnen
    static let pbLEDStrip = Notification.Name("pbLEDStrip")
    /// Beheermenu is gesloten
    static let pbAdminClosed = Notification.Name("pbAdminClosed")
}

/// Instellingen die op de website per account gelden voor alle booths (pincode, LED-strip)
enum BoothAccount {
    struct LEDStrip: Codable, Equatable {
        var managed: Bool
        var pixels: Int
        var sp105eType: Int
        var sp105eOrder: Int
        var sp107eChip: Int
        var sp107eOrder: Int
        enum CodingKeys: String, CodingKey {
            case managed, pixels
            case sp105eType = "sp105e_type", sp105eOrder = "sp105e_order", sp107eChip = "sp107e_chip", sp107eOrder = "sp107e_order"
        }
    }

    static var ledStrip: LEDStrip? {
        guard let d = UserDefaults.standard.data(forKey: "boothLedStrip") else { return nil }
        return try? JSONDecoder().decode(LEDStrip.self, from: d)
    }

    /// Type LED-module vast ingesteld op de website (nil = automatisch op basis van de naam)
    static var ledModule: LEDControllerType? {
        UserDefaults.standard.string(forKey: "boothLedModule").flatMap(LEDControllerType.init(rawValue:))
    }

    /// `obj` = het "booth"-object uit /ping of een event
    static func received(_ obj: Any?) {
        guard let b = obj as? [String: Any] else { return }
        if let m = b["led_module"] as? String {
            UserDefaults.standard.set(m == "auto" ? nil : m, forKey: "boothLedModule")
        }
        if let pin = b["admin_pin"] as? String {
            DispatchQueue.main.async { NotificationCenter.default.post(name: .pbBoothPin, object: pin) }
        }
        // Ontwikkelaarspin: alleen in te stellen via het ontwikkelaarsaccount op de website (alleen de hash komt hier)
        if let dp = b["dev_pin"] as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: dp),
           let s = String(data: data, encoding: .utf8) {
            Keychain.set(s, for: "devPinRemote")
        }
        if let strip = b["led_strip"], let data = try? JSONSerialization.data(withJSONObject: strip),
           (try? JSONDecoder().decode(LEDStrip.self, from: data)) != nil,
           data != UserDefaults.standard.data(forKey: "boothLedStrip") {
            UserDefaults.standard.set(data, forKey: "boothLedStrip")
            DispatchQueue.main.async { NotificationCenter.default.post(name: .pbLEDStrip, object: nil) }
        }
    }
}
