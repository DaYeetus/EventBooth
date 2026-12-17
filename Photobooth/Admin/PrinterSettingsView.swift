import SwiftUI
import UIKit

/// Printer kiezen (via AirPrint) en een testprint maken. Eén printer voor alle formaten.
@MainActor
struct PrinterSettingsView: View {
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var printer: PrintService

    var body: some View {
        Form {
            Section {
                PrinterControls()
            } header: { Text("Printer (alle formaten)") } footer: {
                Text("Deze printer wordt gebruikt voor strips (2x6 / 2x2x6) én foto's (4x6). Geldt alleen voor deze iPad: elke iPad (photobooth of deelstation) kan een eigen printer hebben.")
            }
            ServerFormatsSection()
            Section {
                if let err = printer.lastError { Text(err).foregroundStyle(.red).font(.footnote) }
                if let ev = store.current {
                    Button("Printteller van dit event op 0 zetten", role: .destructive) { settings.resetPrints(event: ev.id) }
                }
            }
        }
        .navigationTitle("Printer")
        .onAppear { printer.requestLocalNetworkAccess() }
    }
}

/// De knoppen om de printer te kiezen en te testen (ook gebruikt in Snelle instellingen)
@MainActor
struct PrinterControls: View {
    @EnvironmentObject var printer: PrintService
    @EnvironmentObject var store: EventStore
    var compact = false
    /// Ontwikkelaarsmenu: testprints, verbinding controleren en printer via IP-adres
    var developer = false
    @State private var busy = false
    @State private var message: String?
    @State private var shared = false
    @State private var askIP = false
    @State private var ipText = ""

    /// Het formaat van het huidige event (bepaalt alleen de testprint)
    private var profile: PrinterProfile { store.current?.layout.printerProfile ?? .strip }

    var body: some View {
        if let h = printer.health[profile] {
            HStack(alignment: .top) {
                Label("Status", systemImage: h.problems.contains { $0.level == "error" } ? "exclamationmark.triangle.fill" : "checkmark.circle")
                    .foregroundStyle(h.problems.contains { $0.level == "error" } ? .red : (h.problems.isEmpty ? .green : .orange))
                Spacer()
                Text(h.summary).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
            }
            .font(compact ? .footnote : .body)
        }
        HStack {
            Label("Printer", systemImage: "printer")
            Spacer()
            Text(printer.printerName(profile) ?? "Niet ingesteld").foregroundStyle(.secondary)
        }
        if let n = printer.health[profile]?.remaining {
            // Prints op de rol (van de printserver), direct zichtbaar bij het kiezen van de printer
            HStack {
                Label("Op de rol", systemImage: "scroll")
                Spacer()
                Text(n == 0 ? "leeg" : "nog \(n) prints")
                    .bold()
                    .foregroundStyle(n <= 50 ? Color.red : (n <= 100 ? Color.orange : Color.green))
            }
            .font(compact ? .footnote : .body)
        }
            .sheet(isPresented: $shared) {
                SharedPrinterPicker(profile: profile) { p in
                    printer.useShared(profile, url: p.url, name: p.name)
                    message = "\(p.name) gekozen. Maak even een testprint."
                }
            }
            .alert("Printer via IP-adres", isPresented: $askIP) {
                TextField("bijv. 192.168.1.50", text: $ipText)
                    .keyboardType(.decimalPad)
                Button("Gebruiken") {
                    if let err = printer.useIP(profile, ip: ipText) { message = err }
                    else { message = "Printer gaat nu via \(ipText). Maak even een testprint." }
                }
                Button("Annuleren", role: .cancel) {}
            } message: {
                Text("Werkt de printer via de router niet? Zoek in je router (lijst met verbonden apparaten) het IP-adres van de printserver en vul het hier in. De wachtrij blijft hetzelfde. Tip: geef de printserver in de router een vast IP-adres.")
            }
        Button("Printer kiezen…") {
            if let v = PresentationAnchor.topView() {
                printer.pickPrinter(profile, from: v, rect: CGRect(x: v.bounds.midX, y: v.bounds.midY, width: 1, height: 1))
            }
        }
        if printer.queuedJobs > 0 {
            // Prints die wachten omdat de printserver even niet antwoordt
            Button("Printrij leegmaken (\(printer.queuedJobs) wachten)", role: .destructive) { printer.clearQueue() }
        }
        if !compact && !developer { Button("Printer van DSLR-laptop…") { shared = true } }
        if developer, printer.printerName(profile) != nil {
            Button("Zelfde printer via IP-adres…") { ipText = ""; askIP = true }
            Button("Testprint") { Task { await testPrint() } }.disabled(busy)
            Button("Testprint met printvenster") { testPrintDialog() }.disabled(busy)
            Button("Verbinding controleren") {
                Task {
                    busy = true
                    message = await printer.diagnose(profile)
                    busy = false
                }
            }.disabled(busy)
        }
        if !compact && !developer && printer.printerName(profile) != nil {
            Button("Vergeten", role: .destructive) { printer.forgetPrinter(profile) }
        }
        if busy { ProgressView() }
        if let message { Text(message).font(.footnote).textSelection(.enabled) }
    }

    private func testPrintDialog() {
        printer.lastError = nil
        message = nil
        guard let v = PresentationAnchor.topView() else { return }
        printer.printWithDialog(sheet: testSheet(), profile: profile, from: v)
    }

    private func testPrint() async {
        busy = true
        defer { busy = false }
        printer.lastError = nil
        message = nil
        let t0 = Date()
        let ok = await printer.print(sheet: testSheet(), copies: 1, profile: profile, jobName: "Photobooth testprint")
        let secs = Date().timeIntervalSince(t0)
        message = ok ? String(format: "Testprint verstuurd (%.1f s).", secs) : (printer.lastError ?? "Testprint mislukt.")
    }

    private func testSheet() -> UIImage {
        let layout: PrintLayout
        if let ev = store.current {
            layout = ev.layout
        } else {
            layout = PrintLayout(format: "2x6", orientation: "portrait",
                                 width: 600, height: 1800, backgroundColor: "#ffffff",
                                 backgroundAsset: nil, overlayAsset: nil,
                                 photos: [PhotoSlot(x: 40, y: 40, w: 520, h: 390, shot: 1, radius: 0)],
                                 texts: [TextItem(x: 40, y: 1600, w: 520, size: 56, color: "#222222", align: "center", text: "Testprint", fontAsset: nil)])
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


/// Formaten op de printserver (DNP WCM+): staan 4x6 en 6x2x2 (strips) aan?
@MainActor
struct ServerFormatsSection: View {
    @EnvironmentObject var printer: PrintService
    @EnvironmentObject var store: EventStore
    @State private var queues: [String]?
    @State private var loading = false
    @State private var message: String?

    private var profile: PrinterProfile { store.current?.layout.printerProfile ?? .strip }
    private func has(_ keys: [String]) -> Bool? {
        guard let q = queues else { return nil }
        return q.contains { name in keys.contains { name.lowercased().contains($0) } }
    }

    var body: some View {
        Section {
            row("4x6 (foto's)", has(["4x6"]))
            row("6x2x2 (strips)", has(["6x2*2", "6x2x2", "6x2_2"]))
            if let q = queues {
                let missing = has(["4x6"]) == false || has(["6x2*2", "6x2x2", "6x2_2"]) == false
                Button {
                    Task {
                        loading = true
                        let ok = await printer.logServerSettings(profile)
                        message = ok ? "Instellingen van de printserver staan in het printlog. Stuur dat door; daarmee wordt 'weer aanzetten' gemaakt." : "Printserver niet bereikbaar."
                        loading = false
                    }
                } label: { Label(missing ? "Verzoek: ontbrekend formaat weer aanzetten" : "Instellingen printserver in het printlog zetten",
                                 systemImage: missing ? "arrow.clockwise.circle" : "doc.text.magnifyingglass") }
                .disabled(loading)
                Text("Nu aanwezig: \(q.joined(separator: ", "))").font(.footnote).foregroundStyle(.secondary)
            }
            if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
            Button(loading ? "Bezig…" : "Opnieuw controleren") { Task { await load() } }.disabled(loading)
        } header: { Text("Formaten op de printserver") } footer: {
            Text("De DNP-printserver maakt per formaat een printrij. Soms valt er één weg (bijv. na het wisselen van de rol).")
        }
        .task { await load() }
    }

    private func load() async {
        loading = true
        queues = await printer.serverQueues(profile)
        if queues == nil { message = "Kon de printserver niet bereiken." }
        loading = false
    }

    @ViewBuilder private func row(_ title: String, _ on: Bool?) -> some View {
        HStack {
            Text(title)
            Spacer()
            switch on {
            case .some(true): Label("Aan", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
            case .some(false): Label("Ontbreekt", systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
            case .none: Text(loading ? "…" : "onbekend").foregroundStyle(.secondary)
            }
        }
    }
}
