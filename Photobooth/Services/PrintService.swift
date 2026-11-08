import Combine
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

    func printer(_ profile: PrinterProfile) -> UIPrinter? {
        guard let s = settings.printerURLs[profile.rawValue], let url = URL(string: s) else { return nil }
        return UIPrinter(url: url)
    }

    /// Laat de beheerder een printer kiezen (systeemvenster met AirPrint-printers op het netwerk).
    func pickPrinter(_ profile: PrinterProfile, from view: UIView, rect: CGRect) {
        let picker = UIPrinterPickerController(initiallySelectedPrinter: printer(profile))
        picker.present(from: rect, in: view, animated: true) { controller, selected, _ in
            guard selected, let p = controller.selectedPrinter else { return }
            self.settings.printerURLs[profile.rawValue] = p.url.absoluteString
            self.settings.printerNames[profile.rawValue] = p.displayName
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
        let reachable = await withCheckedContinuation { cont in
            printer.contactPrinter { ok in cont.resume(returning: ok) }
        }
        guard reachable else {
            lastError = "Printer \(printer.displayName) is niet bereikbaar."
            return false
        }

        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .photo
        info.jobName = jobName
        info.orientation = sheet.size.width > sheet.size.height ? .landscape : .portrait
        info.duplex = .none

        let controller = UIPrintInteractionController.shared
        controller.printInfo = info
        controller.delegate = self
        controller.showsNumberOfCopies = false
        // Eén item per exemplaar; de printer krijgt zo meerdere pagina's in één opdracht
        controller.printingItem = nil
        controller.printingItems = Array(repeating: sheet, count: copies)

        return await withCheckedContinuation { cont in
            controller.print(to: printer) { _, completed, error in
                if let error { self.lastError = "Printen mislukt: \(error.localizedDescription)" }
                cont.resume(returning: completed && error == nil)
            }
        }
    }
}

extension PrintService: UIPrintInteractionControllerDelegate {
    /// Kies papier van 4 × 6 inch (288 × 432 punten). De printer(server) bepaalt of er gesneden wordt.
    nonisolated func printInteractionController(_ printInteractionController: UIPrintInteractionController, choosePaper paperList: [UIPrintPaper]) -> UIPrintPaper {
        UIPrintPaper.bestPaper(forPageSize: CGSize(width: 288, height: 432), withPapersFrom: paperList)
    }
}
