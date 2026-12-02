import CoreGraphics
import Foundation

// Deze modellen spiegelen exact de JSON van de website (zie photobooth-private/src/defaults.php).
// De JSON gebruikt snake_case; we decoderen met .convertFromSnakeCase.

struct EventSummary: Codable, Identifiable, Hashable {
    let id: Int
    let name: String
    let clientName: String?
    let eventDate: String?
    var eventEndDate: String? = nil     // laatste dag bij meerdaagse events
    var boothType: String? = nil        // ipad | dslr
    let startTime: String?
    let endTime: String?
    let location: String?
    let status: String?
    let updatedAt: String?
}

struct EventsResponse: Codable {
    let events: [EventSummary]
}

struct EventConfig: Codable, Equatable {
    /// Logo voor in de QR-code (nieuw: in de layout; oud: in de branding)
    var qrLogoAsset: Int? { layout.qrLogoAsset ?? branding.qrLogoAsset }
    var qrLogoFraction: CGFloat { CGFloat(min(30, max(14, layout.qrLogoSize ?? 22))) / 100 }

    let id: Int
    let name: String
    let clientName: String?
    let eventDate: String?
    var eventEndDate: String? = nil     // laatste dag bij meerdaagse events
    var boothType: String? = nil        // "ipad" of "dslr"
    let location: String?
    let updatedAt: String?
    let version: String?          // vingerafdruk; verandert als er online iets wijzigt
    var settings: EventSettings
    let branding: Branding
    let layout: PrintLayout
    let shots: Int
    let assets: [AssetInfo]
    let shareUrlTemplate: String

    func shareURL(token: String) -> URL? {
        URL(string: shareUrlTemplate.replacingOccurrences(of: "{token}", with: token))
    }

    static func decode(_ data: Data) throws -> EventConfig {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return try d.decode(EventConfig.self, from: data)
    }
}

struct EventSettings: Codable, Equatable {
    var start: StartSettings
    var capture: CaptureSettings
    var result: ResultSettings?     // ontbreekt bij oudere websiteversies -> standaardwaarden
    var modes: ModeSettings?
    var gif: GifSettings?
    var boomerang: BoomerangSettings?
    var video: VideoSettings?
    var colors: BoothColors?        // kleuren op de iPad (ontbreekt bij oudere websiteversies)
    var greenscreen: GreenScreenSettings?
    var facefilters: FaceFilterSettings?

    /// Soorten opnames die gasten kunnen kiezen (altijd minstens één)
    var enabledModes: [CaptureMode] {
        guard let m = modes else { return [.photo] }
        let list = CaptureMode.allCases.filter { mode in
            switch mode {
            case .photo: return m.photo
            case .gif: return m.gif
            case .boomerang: return m.boomerang
            case .video: return m.video
            }
        }
        return list.isEmpty ? [.photo] : list
    }
    var print: PrintSettings
    var share: ShareSettings
    var led: LEDSettings
    var camera: CameraEventSettings
}

struct StartSettings: Codable, Equatable {
    var title: String
    var subtitle: String
    var buttonText: String
    var textColor: String
    var backgroundColor: String
    var backgroundAsset: Int?
    var showOverlay: Bool?          // titel + startknop tonen (uit als dat al in de startvideo zit)
}

enum CaptureMode: String, CaseIterable, Identifiable {
    case photo, gif, boomerang, video
    var id: String { rawValue }
    var title: String {
        switch self {
        case .photo: return "Foto"
        case .gif: return "GIF"
        case .boomerang: return "Boomerang"
        case .video: return "Video"
        }
    }
    var icon: String {
        switch self {
        case .photo: return "camera.fill"
        case .gif: return "photo.stack.fill"
        case .boomerang: return "infinity"
        case .video: return "video.fill"
        }
    }
}

struct ModeSettings: Codable, Equatable {
    var photo: Bool = true
    var gif: Bool = false
    var boomerang: Bool = false
    var video: Bool = false
    var overlayAsset: Int?          // PNG over GIF- en boomerangbeelden
}

struct GifSettings: Codable, Equatable {
    var frames: Int = 4
    var frameMs: Int = 500
}

struct BoomerangSettings: Codable, Equatable {
    var seconds: Int = 2
}

struct VideoSettings: Codable, Equatable {
    var seconds: Int = 10
    var audio: Bool = true
}

/// Resultaatscherm: na `idleSeconds` zonder aanraking "Ben je er nog?", dan `confirmSeconds` aftellen
struct ResultSettings: Codable, Equatable {
    var idleSeconds: Int = 10
    var confirmSeconds: Int = 10
    /// false = na idleSeconds zonder vraag terug naar het startscherm
    var ask: Bool? = true
}

struct CaptureSettings: Codable, Equatable {
    var countdown: Int
    /// Aftellen voor de 2e en volgende foto (0/nil = zelfde als `countdown`)
    var countdownNext: Int? = nil
    var between: Int
    var reviewSeconds: Int
    var retake: Bool
}

struct PrintSettings: Codable, Equatable {
    var enabled: Bool
    var copies: Int
    var maxCopies: Int
    var guestChooseCopies: Bool
    var maxPrintsEvent: Int
}

struct ShareSettings: Codable, Equatable {
    var qrEnabled: Bool
    var qrSeconds: Int
}

struct LEDSettings: Codable, Equatable {
    var idleMode: String          // cycle | animation | static | off
    var idleColors: [String]
    var cycleSeconds: Int
    var animation: Int
    var animationSpeed: Int
    var idleBrightness: Int
    var countdownColor: String
    var flashMode: String         // white1 | white2 | rgb
    var flashBrightness: Int
    var flashHoldMs: Int
    var flashLeadMs: Int? = nil              // zoveel ms vóór de foto gaat de flits al aan
    var flashDuringCountdown: Bool? = nil    // ring al op het felst tijdens het aftellen

    var leadSeconds: Double { Double(min(3000, max(0, flashLeadMs ?? 700))) / 1000 }
    var flashAlwaysOn: Bool { flashDuringCountdown ?? false }
}

struct CameraEventSettings: Codable, Equatable {
    var mirrorPreview: Bool
    var mirrorPhoto: Bool
}

/// Kleuren van de knoppen en schermen op de iPad (nil = volgt de hoofdkleur)
struct BoothColors: Codable, Equatable {
    var button: String?
    var buttonText: String?
    var highlight: String?
    var text: String?
    var background: String?
}

struct Branding: Codable, Equatable {
    var primary: String
    var accent: String
    var background: String
    var text: String
    var logoAsset: Int?
    var fontAsset: Int?
    var qrLogoAsset: Int?           // klein logo in het midden van de QR-code (nil = zonder)
}

struct PrintLayout: Codable, Equatable {
    var format: String            // 2x6 | 2x2x6 | 4x6
    var orientation: String       // portrait | landscape
    var width: Int
    var height: Int
    var backgroundColor: String
    var backgroundAsset: Int?
    var overlayAsset: Int?
    var photos: [PhotoSlot]
    var texts: [TextItem]
    var qrLogoAsset: Int? = nil     // logo in de QR-code (hoort bij de layout/het sjabloon)
    var qrLogoSize: Int? = nil      // % van de breedte van de QR-code (14–30)

    /// Profiel voor de printerkeuze: strips gaan naar de printer(wachtrij) die snijdt.
    var printerProfile: PrinterProfile {
        format == "4x6" ? .photo : .strip
    }
}

struct PhotoSlot: Codable, Equatable {
    var x: Int
    var y: Int
    var w: Int
    var h: Int
    var shot: Int
    var radius: Int
}

struct TextItem: Codable, Equatable {
    var x: Int
    var y: Int
    var w: Int
    var size: Int
    var color: String
    var align: String
    var text: String
    var fontAsset: Int?
}

struct AssetInfo: Codable, Equatable, Identifiable {
    let id: Int
    let kind: String
    let mime: String
    let width: Int
    let height: Int
    let size: Int
    let version: String
    let url: String

    var isVideo: Bool { mime.hasPrefix("video/") }

    var fileExtension: String {
        switch mime {
        case "image/png": return "png"
        case "image/webp": return "webp"
        case "font/otf": return "otf"
        case "font/ttf": return "ttf"
        case "video/mp4": return "mp4"
        default: return "jpg"
        }
    }
}

enum PrinterProfile: String, CaseIterable, Identifiable {
    case strip   // 2x6 en 2x2x6: 4x6 vel dat in het midden gesneden wordt
    case photo   // 4x6 zonder snijden

    var id: String { rawValue }
    var title: String {
        switch self {
        case .strip: return "Strips (2x6 / 2x2x6, met snijden)"
        case .photo: return "Foto 4x6 (zonder snijden)"
        }
    }
}


extension EventConfig {
    /// Greenscreen-achtergronden (in uploadvolgorde), alleen als greenscreen bij het event aan staat
    var greenScreenBackgrounds: [AssetInfo] {
        guard settings.greenscreen?.enabled == true else { return [] }
        return assets.filter { $0.kind == "greenscreen" }.sorted { $0.id < $1.id }
    }
}
