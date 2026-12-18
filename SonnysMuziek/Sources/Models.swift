import Foundation

struct Song: Identifiable, Codable, Hashable {
    var id = UUID()
    var title: String
    /// SHA-256 van het PDF-bestand, om dubbele nummers te herkennen
    var hash: String
    var note = ""
    var pageCount: Int
    var added = Date()
}

/// Eén plek in een setlist. Heeft een eigen id, zodat een nummer er twee keer in mag staan.
struct SetlistEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var songID: UUID
}

struct Setlist: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var entries: [SetlistEntry] = []
    var created = Date()
}

struct LibraryFile: Codable {
    var version = 1
    var songs: [Song] = []
    var setlists: [Setlist] = []
}

enum Names {
    /// Vergelijkbare vorm van een titel of tekst: kleine letters, geen accenten, geen leestekens.
    /// "Don't Stop", "dont_stop" en "DON’T STOP" worden allemaal "dont stop".
    static func key(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "nl_NL"))
        var out = String.UnicodeScalarView()
        var space = false
        for s in folded.unicodeScalars {
            if "'’‘`´".unicodeScalars.contains(s) { continue }
            if CharacterSet.alphanumerics.contains(s) {
                if space && !out.isEmpty { out.append(" ") }
                space = false
                out.append(s)
            } else { space = true }
        }
        return out.isEmpty ? folded.trimmingCharacters(in: .whitespacesAndNewlines) : String(out)
    }

    /// Titel uit een bestandsnaam
    static func title(fromFile name: String) -> String {
        let stem = (name as NSString).deletingPathExtension
            .precomposedStringWithCanonicalMapping
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "Naamloos" : stem
    }

    /// Veilige bestandsnaam voor de back-up
    static func fileName(_ title: String) -> String {
        let clean = title.map { "/:\\".contains($0) || $0.isNewline ? "-" : $0 }
        let s = String(clean).trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Naamloos" : (s.hasPrefix(".") ? "_" + s : String(s.prefix(150)))
    }
}

/// Sleutels van de instellingen
enum Pref {
    static let notes = "notesOn"
    static let drawing = "drawingOn"
    static let trim = "trimMargins"
    static let tvSize = "tvSize"
    static let tvRotation = "tvRotation"
    /// Seconden zonder aanraking tot het scherm beeldvullend wordt; 0 = alleen met een tik in het midden
    static let hideAfter = "hideAfter"
    static let tvLine = "tvLine"

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [notes: true, drawing: true, trim: true, tvSize: 1.0, tvRotation: 0, hideAfter: 0.0, tvLine: true])
    }
}
