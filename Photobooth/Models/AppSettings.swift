import Combine
import Foundation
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
    @Published var deviceKey: String { didSet { Keychain.set(deviceKey, for: "deviceKey") } }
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

    init() {
        serverURL = defaults.string(forKey: "serverURL") ?? "https://www.eventvrienden.nl/Photobooth"
        deviceKey = Keychain.get("deviceKey") ?? ""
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
        URL(string: serverURL) != nil && deviceKey.count >= 40
    }

    /// Aantal gemaakte prints per event (om het maximum te bewaken)
    func printCount(event: Int) -> Int { defaults.integer(forKey: "prints_\(event)") }
    func addPrints(_ n: Int, event: Int) { defaults.set(printCount(event: event) + n, forKey: "prints_\(event)") }
    func resetPrints(event: Int) { defaults.removeObject(forKey: "prints_\(event)") }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }
}
