import SwiftUI

/// Kleuren voor de fotobooth-schermen, per event in te stellen (website › Branding › Kleuren op de iPad).
extension EventConfig {
    /// Achtergrond van knoppen (Start, Print, QR, keuze foto/GIF…)
    var buttonColor: Color { Color(hex: settings.colors?.button ?? branding.primary) }
    /// Tekst/icoon op die knoppen
    var buttonTextColor: Color { Color(hex: settings.colors?.buttonText ?? "#ffffff") }
    /// Aftellen en opname-rondje
    var highlightColor: Color { Color(hex: settings.colors?.highlight ?? branding.primary) }
    /// Tekst op de schermen (resultaat, wachten, meldingen)
    var screenTextColor: Color { Color(hex: settings.colors?.text ?? "#ffffff") }
    /// Achtergrond van het resultaat- en wachtscherm
    var screenBackground: Color { Color(hex: settings.colors?.background ?? "#000000") }
}
