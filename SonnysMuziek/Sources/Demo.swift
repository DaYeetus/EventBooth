#if DEBUG
import SwiftUI
import UIKit

/// Voorbeeldgegevens voor de automatische testen. Zit niet in de TestFlight-versie.
enum Demo {
    static var args: [String] { ProcessInfo.processInfo.arguments }
    static var showsTV: Bool { args.contains("-demoTV") }

    static func prepareIfNeeded() {
        guard args.contains("-demo") else { return }
        let fm = FileManager.default
        try? fm.removeItem(at: URL.applicationSupportDirectory.appendingPathComponent("Bibliotheek"))
        let docs = URL.documentsDirectory
        let names = ["Avondrood", "Brug naar Huis", "Café de Hoek", "Dansen op Dinsdag", "Eén Lange Zomer", "Feest in de Straat", "Gitaar in de Regen", "Havenlicht"]
        for (i, n) in names.enumerated() {
            try? pdf(title: n, lines: 34, pages: i == 1 ? 2 : 1).write(to: docs.appendingPathComponent(n + ".pdf"))
        }
        // Zelfde inhoud onder een andere naam: moet worden overgeslagen
        try? fm.copyItem(at: docs.appendingPathComponent("Avondrood.pdf"), to: docs.appendingPathComponent("Avondrood kopie.pdf"))
        try? Data("Havenlicht.pdf\nCafé de Hoek.pdf\nBrug naar Huis.pdf\nAvondrood kopie.pdf\n".utf8).write(to: docs.appendingPathComponent("Zaterdag Feestzaal.stl"))
        for u in (try? fm.contentsOfDirectory(at: docs, includingPropertiesForKeys: nil)) ?? [] {
            try? fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -60)], ofItemAtPath: u.path)
        }
    }

    static func pdf(title: String, lines: Int, pages: Int) -> Data {
        let page = CGRect(x: 0, y: 0, width: 595, height: 842)
        return UIGraphicsPDFRenderer(bounds: page).pdfData { c in
            for p in 1...pages {
                c.beginPage()
                (title as NSString).draw(at: CGPoint(x: 90, y: 80), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24)])
                for l in 1...lines {
                    ("Regel \(l) van \(title.lowercased()), blad \(p)" as NSString)
                        .draw(at: CGPoint(x: 90, y: 110 + CGFloat(l) * 18), withAttributes: [.font: UIFont.systemFont(ofSize: 14)])
                }
            }
        }
    }
}

struct DemoTV: View {
    var body: some View {
        TVPreview().frame(width: 480, height: 270).border(.orange, width: 2).padding(.bottom, 110).padding(.trailing, 10)
            .allowsHitTesting(false)
    }
}
#endif
