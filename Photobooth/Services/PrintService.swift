import Combine
import Network
import UIKit

/// Printen via AirPrint (WCM Plus AirPrint-server → DNP DS620) zonder printdialoog.
@MainActor
final class PrintService: NSObject, ObservableObject {
    @Published var lastError: String?
    private let settings: AppSettings

    init(settings: AppSettings) {
        self.settings = settings
    }

    func printerName(_ profile: PrinterProfile) -> String? {
        settings.printerNames[profile.rawValue]
    }

    /// Steeds hetzelfde UIPrinter-object per printer gebruiken: iOS onthoudt per object of de printer
    /// al gevonden is. Een vers object zonder contact laat opdrachten in de wachtrij hangen.
    private var cache: [String: UIPrinter] = [:]
    private var lastContact: [String: Date] = [:]
    private var warmTask: Task<Void, Never>?

    func printer(_ profile: PrinterProfile) -> UIPrinter? {
        guard let s = settings.printerURLs[profile.rawValue], let url = URL(string: s) else { return nil }
        if let p = cache[s] { return p }
        let p = UIPrinter(url: url)
        cache[s] = p
        return p
    }

    /// Zorgt dat iOS de printer(s) gevonden heeft voordat er geprint wordt, en houdt dat zo.
    func startWarmUp() {
        guard warmTask == nil else { return }
        warmTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.warmUp()
                try? await Task.sleep(nanoseconds: 45_000_000_000)
            }
        }
    }

    func warmUp() async {
        for profile in PrinterProfile.allCases {
            guard let p = printer(profile) else { continue }
            if await contact(p, timeout: 15) { lastContact[p.url.absoluteString] = Date() }
        }
    }

    /// Recent contact gehad? Dan weet iOS de printer nog en kan er direct geprint worden.
    private func isFresh(_ p: UIPrinter) -> Bool {
        guard let d = lastContact[p.url.absoluteString] else { return false }
        return Date().timeIntervalSince(d) < 150
    }

    /// Alvast contact maken als er een sessie begint, zodat de printknop straks meteen werkt.
    func prepare() {
        Task { @MainActor in
            for profile in PrinterProfile.allCases {
                guard let p = printer(profile), !isFresh(p) else { continue }
                if await contact(p, timeout: 15) { lastContact[p.url.absoluteString] = Date() }
            }
        }
    }

    /// Alleen contact zoeken als dat een tijd geleden is; anders direct door.
    private func ensureContact(_ p: UIPrinter) async -> Bool {
        if isFresh(p) { return true }
        if await contact(p, timeout: 4) {
            lastContact[p.url.absoluteString] = Date()
            return true
        }
        return false
    }

    /// Laat de beheerder een printer kiezen (systeemvenster met AirPrint-printers op het netwerk).
    func pickPrinter(_ profile: PrinterProfile, from view: UIView, rect: CGRect) {
        let picker = UIPrinterPickerController(initiallySelectedPrinter: printer(profile))
        picker.present(from: rect, in: view, animated: true) { controller, selected, _ in
            guard selected, let p = controller.selectedPrinter else { return }
            self.settings.printerURLs[profile.rawValue] = p.url.absoluteString
            self.settings.printerNames[profile.rawValue] = p.displayName
            self.cache[p.url.absoluteString] = p      // het gekozen (al gevonden) object hergebruiken
            Task { await self.warmUp() }
        }
    }

    func forgetPrinter(_ profile: PrinterProfile) {
        settings.printerURLs[profile.rawValue] = nil
        settings.printerNames[profile.rawValue] = nil
    }

    /// Stuur het printvel `copies` keer naar de printer. Geeft true terug als de opdracht is aangenomen.
    func print(sheet: UIImage, copies: Int, profile: PrinterProfile, jobName: String) async -> Bool {
        guard copies > 0 else { return true }
        guard let printer = printer(profile) else {
            lastError = "Geen printer ingesteld voor \(profile.title)."
            return false
        }
        // Eerst zeker weten dat iOS de printer gevonden heeft; anders blijft de opdracht in de wachtrij hangen.
        let reachable = await ensureContact(printer)

        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .photo
        info.jobName = jobName
        info.orientation = sheet.size.width > sheet.size.height ? .landscape : .portrait
        info.duplex = .none

        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.delegate = self
        controller.showsNumberOfCopies = false
        // Als JPEG aanbieden i.p.v. als UIImage: dan stuurt iOS het beeld rechtstreeks door (AirPrint
        // ondersteunt image/jpeg) en hoeft het niet eerst zelf om te rekenen naar een groot printbestand.
        let item: Any = Self.jpeg(sheet) ?? sheet
        controller.printingItem = nil
        controller.printingItems = Array(repeating: item, count: copies)

        let (ok, err) = await withCheckedContinuation { (cont: CheckedContinuation<(Bool, String?), Never>) in
            let handler = PrintCallbacks.printHandler { ok, err in
                DispatchQueue.main.async { cont.resume(returning: (ok, err)) }
            }
            if !controller.print(to: printer, completionHandler: handler) {
                handler(controller, false, nil)
            }
        }
        if ok && !reachable {
            lastError = "Opdracht verstuurd, maar de printer reageerde niet op contact; hij kan in de wachtrij blijven staan."
        }
        if !ok {
            lastError = err.map { "Printen mislukt: \($0)" } ?? "De printer \(printer.displayName) nam de opdracht niet aan. " + Self.hint
        }
        return ok
    }

    /// Printvel als JPEG (exact 1200×1800 px = 4×6 inch op 300 dpi), met een klein geheugen per vel
    private static var jpegCache: (ObjectIdentifier, Data)?
    static func jpeg(_ img: UIImage) -> Data? {
        if let c = jpegCache, c.0 == ObjectIdentifier(img) { return c.1 }
        guard let d = img.jpegData(compressionQuality: 0.93) else { return nil }
        jpegCache = (ObjectIdentifier(img), d)
        return d
    }

    /// Alvast omzetten zodat de printknop direct kan versturen
    func preparePrint(_ sheet: UIImage) {
        _ = Self.jpeg(sheet)
    }

    static let hint = "Controleer of de iPad op hetzelfde wifi-netwerk zit als de printserver, en of 'Lokaal netwerk' aan staat bij Instellingen › Privacy en beveiliging › Lokaal netwerk › Photobooth."

    /// Contact met de printer zoeken, maximaal `timeout` seconden.
    func contact(_ printer: UIPrinter, timeout: Double = 8) async -> Bool {
        await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
            PrintCallbacks.contact(printer, timeout: timeout) { ok in
                DispatchQueue.main.async { cont.resume(returning: ok) }
            }
        }
    }

    /// Verbinding controleren en uitleggen wat er mis is.
    func diagnose(_ profile: PrinterProfile) async -> String {
        guard let p = printer(profile) else { return "Geen printer ingesteld." }
        let ok = await contact(p)
        var lines = ["Printer: \(p.displayName)", "Adres: \(p.url.absoluteString)"]
        if ok {
            lines.append("Verbinding: OK")
            if let loc = p.displayLocation, !loc.isEmpty { lines.append("Locatie: \(loc)") }
            if let model = p.makeAndModel, !model.isEmpty { lines.append("Model: \(model)") }
        } else {
            lines.append("Verbinding: geen antwoord. " + Self.hint)
        }
        return lines.joined(separator: "\n")
    }

    /// Testprint via het normale printvenster van iOS (handig om te zien of het aan de app of aan het netwerk ligt).
    func printWithDialog(sheet: UIImage, profile: PrinterProfile, from view: UIView) {
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .photo
        info.jobName = "Photobooth testprint"
        info.orientation = sheet.size.width > sheet.size.height ? .landscape : .portrait
        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.delegate = self
        controller.printingItems = nil
        controller.printingItem = sheet
        let handler = PrintCallbacks.printHandler { ok, err in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    if let err { self.lastError = "Printen mislukt: \(err)" }
                }
            }
        }
        controller.present(from: CGRect(x: view.bounds.midX, y: view.bounds.midY, width: 1, height: 1), in: view, animated: true, completionHandler: handler)
    }

    // MARK: Toestemming lokaal netwerk

    private var browser: NWBrowser?

    /// iOS vraagt pas om 'Lokaal netwerk' als de app zelf het netwerk afzoekt. De printerkiezer is een
    /// systeemvenster en doet dat niet namens ons, dus we zoeken hier kort zelf naar AirPrint-printers.
    func requestLocalNetworkAccess() {
        guard browser == nil else { return }
        browser = PrintCallbacks.startBrowser()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            self?.browser?.cancel()
            self?.browser = nil
        }
    }
}

extension PrintService: UIPrintInteractionControllerDelegate {
    /// Kies papier van 4 × 6 inch (288 × 432 punten). De printer(server) bepaalt of er gesneden wordt.
    nonisolated func printInteractionController(_ printInteractionController: UIPrintInteractionController, choosePaper paperList: [UIPrintPaper]) -> UIPrintPaper {
        let want = CGSize(width: 288, height: 432)
        // Zelf het dichtstbijzijnde formaat kiezen (staand of liggend), zonder op bestPaper te vertrouwen
        func diff(_ p: UIPrintPaper) -> CGFloat {
            let s = p.paperSize
            return min(abs(s.width - want.width) + abs(s.height - want.height),
                       abs(s.width - want.height) + abs(s.height - want.width))
        }
        if let best = paperList.min(by: { diff($0) < diff($1) }) { return best }
        return UIPrintPaper.bestPaper(forPageSize: want, withPapersFrom: paperList)
    }
}


/// Alle terugroep-functies van UIKit/Network staan hier, buiten de MainActor. UIKit roept ze soms
/// op een achtergrond-thread aan; zo kan dat nooit een crash geven, en elke callback telt maar één keer.
enum PrintCallbacks {
    final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var fired = false
        func fire() -> Bool {
            lock.lock(); defer { lock.unlock() }
            if fired { return false }
            fired = true
            return true
        }
    }

    nonisolated static func printHandler(_ done: @escaping @Sendable (Bool, String?) -> Void) -> UIPrintInteractionController.CompletionHandler {
        let once = Once()
        return { _, completed, error in
            guard once.fire() else { return }
            done(completed && error == nil, error?.localizedDescription)
        }
    }

    nonisolated static func contact(_ printer: UIPrinter, timeout: Double, _ done: @escaping @Sendable (Bool) -> Void) {
        let once = Once()
        printer.contactPrinter { ok in
            if once.fire() { done(ok) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) {
            if once.fire() { done(false) }
        }
    }

    nonisolated static func startBrowser() -> NWBrowser {
        let b = NWBrowser(for: .bonjour(type: "_ipp._tcp", domain: nil), using: .tcp)
        b.stateUpdateHandler = { _ in }
        b.browseResultsChangedHandler = { _, _ in }
        b.start(queue: DispatchQueue.global())
        return b
    }
}
