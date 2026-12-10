import CoreLocation
import Foundation
import NetworkExtension

/// Naam van het wifi-netwerk waar de iPad mee verbonden is (voor Snelle instellingen en de website).
/// iOS geeft de naam alleen als de app toegang tot de locatie heeft (eenmalige vraag bij het opstarten).
@MainActor
final class WiFiInfo: NSObject, ObservableObject, CLLocationManagerDelegate {
    static let shared = WiFiInfo()

    @Published private(set) var ssid: String?
    @Published private(set) var needsPermission = false
    @Published private(set) var checked = false

    private let lm = CLLocationManager()

    override private init() {
        super.init()
        lm.delegate = self
    }

    /// Opnieuw opvragen (vraagt de eerste keer om toestemming)
    func refresh() {
        switch lm.authorizationStatus {
        case .notDetermined:
            lm.requestWhenInUseAuthorization()
            return
        case .denied, .restricted:
            needsPermission = true
            ssid = nil
            checked = true
            return
        default:
            needsPermission = false
        }
        NEHotspotNetwork.fetchCurrent { [weak self] net in
            Task { @MainActor in
                self?.ssid = net?.ssid
                self?.checked = true
            }
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            if manager.authorizationStatus != .notDetermined { self.refresh() }
        }
    }
}
