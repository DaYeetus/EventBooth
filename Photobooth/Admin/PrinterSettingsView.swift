import SwiftUI
import UIKit

/// Printers kiezen (via AirPrint) en een testprint maken.
@MainActor
struct PrinterSettingsView: View {
    @EnvironmentObject var printer: PrintService
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var settings: AppSettings
    @State private var busy = false
    @State private var message: String?
    @State private var sharedFor: PrinterProfile?
    @State private var ipFor: PrinterProfile?
    @State private var ipText = ""

    var body: some View {
        Form {
            ForEach(PrinterProfile.allCases) { profile in
                Section {
                    HStack {
                        Text("Printer")
                        Spacer()
                        Text(printer.printerName(profile) ?? "Niet ingesteld").foregroundStyle(.secondary)
                    }
                    Button("Printer kiezen…") {
                        if let v = PresentationAnchor.topView() {
                            printer.pickPrinter(profile, from: v, rect: CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1))
                        }
                    }
                    Button("Printer van DSLR-laptop…") { sharedFor = profile }
                    if printer.printerName(profile) != nil {
                        Button("Zelfde printer via IP-adres…") { ipText = ""; ipFor = profile }
                    }
                    if printer.printerName(profile) != nil {
                        Button("Testprint") { Task { await testPrint(profile) } }.disabled(busy)
                        Button("Testprint met printvenster") { testPrintDialog(profile) }.disabled(busy)
                        Button("Verbinding controleren") {
                            Task {
                                busy = true
                                message = await printer.diagnose(profile)
                                busy = false
                            }
                        }.disabled(busy)
                        Button("Vergeten", role: .destructive) { printer.forgetPrinter(profile) }
                    }
                } header: { Text(profile.title) }
            }

            Section {
                if busy { ProgressView() }
                if let message { Text(message).font(.footnote).textSelection(.enabled) }
                if let err = printer.lastError { Text(err).foregroundStyle(.red).font(.footnote) }
                if let ev = store.current {
                    Button("Printteller van dit event op 0 zetten", role: .destructive) { settings.resetPrints(event: ev.id) }
                }
            } footer: {
                Text("De printers gelden alleen voor deze iPad: elke iPad (photobooth of deelstation) kan zo een eigen printer hebben. De WCM Plus AirPrint-server toont de DNP DS620 als AirPrint-printer. Maak op de server een wachtrij met 4x6 + 2-inch snijden voor strips, en een wachtrij zonder snijden voor 4x6 foto's, en kies die hier.")
            }
        }
        .navigationTitle("Printers")
        .sheet(item: $sharedFor) { profile in
            SharedPrinterPicker(profile: profile) { p in
                printer.useShared(profile, url: p.url, name: p.name)
                message = "\(p.name) gekozen voor \(profile.title). Maak even een testprint."
            }
        }
        .alert("Printer via IP-adres", isPresented: Binding(get: { ipFor != nil }, set: { if !$0 { ipFor = nil } })) {
            TextField("bijv. 192.168.1.50", text: $ipText)
                .keyboardType(.decimalPad)
            Button("Gebruiken") {
                if let profile = ipFor {
                    if let err = printer.useIP(profile, ip: ipText) { message = err }
                    else { message = "Printer gaat nu via \(ipText). Maak even een testprint." }
                }
                ipFor = nil
            }
            Button("Annuleren", role: .cancel) { ipFor = nil }
        } message: {
            Text("Werkt de printer via de router niet? Zoek in je router (lijst met verbonden apparaten) het IP-adres van de printserver en vul het hier in. De wachtrij blijft hetzelfde. Tip: geef de printserver in de router een vast IP-adres.")
        }
        .onAppear { printer.requestLocalNetworkAccess() }
    }

    private func testPrintDialog(_ profile: PrinterProfile) {
        printer.lastError = nil
        message = nil
        guard let v = PresentationAnchor.topView() else { return }
        printer.printWithDialog(sheet: testSheet(profile), profile: profile, from: v)
    }

    private func testPrint(_ profile: PrinterProfile) async {
        busy = true
        defer { busy = false }
        printer.lastError = nil
        message = nil
        let t0 = Date()
        let ok = await printer.print(sheet: testSheet(profile), copies: 1, profile: profile, jobName: "Photobooth testprint")
        let secs = Date().timeIntervalSince(t0)
        message = ok ? String(format: "Testprint verstuurd (%.1f s).", secs) : nil
    }

    private func testSheet(_ profile: PrinterProfile) -> UIImage {
        let layout: PrintLayout
        if let ev = store.current, ev.layout.printerProfile == profile {
            layout = ev.layout
        } else {
            layout = PrintLayout(format: profile == .strip ? "2x6" : "4x6", orientation: "portrait",
                                 width: profile == .strip ? 600 : 1200, height: 1800, backgroundColor: "#ffffff",
                                 backgroundAsset: nil, overlayAsset: nil,
                                 photos: [PhotoSlot(x: 40, y: 40, w: profile == .strip ? 520 : 1120, h: 390, shot: 1, radius: 0)],
                                 texts: [TextItem(x: 40, y: 1600, w: profile == .strip ? 520 : 1120, size: 56, color: "#222222", align: "center", text: "Testprint", fontAsset: nil)])
        }
        let renderer = StripRenderer(layout: layout,
                                     background: store.image(asset: layout.backgroundAsset),
                                     overlay: store.image(asset: layout.overlayAsset),
                                     fontNames: [:], eventName: store.current?.name ?? "Testprint", eventDate: store.current?.eventDate)
        return renderer.printSheet(design: renderer.renderDesign(photos: []))
    }
}

enum PresentationAnchor {
    /// De bovenste zichtbare view, als anker voor systeemvensters zoals de printerkiezer
    static func topView() -> UIView? {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        var vc = scene?.keyWindow?.rootViewController
        while let presented = vc?.presentedViewController { vc = presented }
        return vc?.view
    }
}
