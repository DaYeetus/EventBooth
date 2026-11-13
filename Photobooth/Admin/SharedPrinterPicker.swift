import Network
import SwiftUI

/// Zoekt printers die de Photobooth DSLR-app op het wifi deelt (Bonjour _ipp._tcp met TXT pbshare=1),
/// bijv. de DNP die met een kabel aan de DSLR-laptop zit.
@MainActor
final class SharedPrinterBrowser: ObservableObject {
    struct Found: Identifiable, Hashable {
        let name: String
        let resource: String
        let profile: String     // "4x6" of "strip"
        var id: String { name }
        /// Zelfde soort adres als iOS gebruikt voor AirPrint-printers
        var url: String {
            let enc = name.addingPercentEncoding(withAllowedCharacters: .urlHostAllowed) ?? name
            return "ipp://\(enc)._ipp._tcp.local./\(resource)"
        }
    }

    @Published var found: [Found] = []
    @Published var searching = false
    private var browser: NWBrowser?

    func start() {
        stop()
        searching = true
        let b = NWBrowser(for: .bonjourWithTXTRecord(type: "_ipp._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            var list: [Found] = []
            for r in results {
                guard case let .service(name, _, _, _) = r.endpoint, case let .bonjour(txt) = r.metadata,
                      txt["pbshare"] == "1" else { continue }
                list.append(Found(name: name, resource: txt["rp"] ?? "ipp/print/4x6", profile: txt["pbprofile"] ?? "4x6"))
            }
            Task { @MainActor [weak self] in self?.found = list.sorted { $0.name < $1.name } }
        }
        b.start(queue: .main)
        browser = b
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            self?.searching = false
        }
    }

    func stop() { browser?.cancel(); browser = nil }
}

@MainActor
struct SharedPrinterPicker: View {
    let profile: PrinterProfile
    let choose: (SharedPrinterBrowser.Found) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = SharedPrinterBrowser()

    private var sorted: [SharedPrinterBrowser.Found] {
        // Printers voor dit profiel bovenaan
        let want = profile == .strip ? "strip" : "4x6"
        return browser.found.filter { $0.profile == want } + browser.found.filter { $0.profile != want }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(sorted) { p in
                        Button {
                            choose(p)
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name).font(.headline)
                                Text(p.profile == "strip" ? "Strips (2x6)" : "4x6 foto").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if browser.found.isEmpty {
                        HStack {
                            if browser.searching { ProgressView() }
                            Text(browser.searching ? "Zoeken…" : "Geen gedeelde printer gevonden.").foregroundStyle(.secondary)
                        }
                    }
                } footer: {
                    Text("Zet in de DSLR-app bij Beheer › Printer › \"Printer delen met iPads\" aan. De laptop en deze iPad moeten op hetzelfde wifi zitten.")
                }
                Section {
                    Button("Opnieuw zoeken") { browser.start() }
                }
            }
            .navigationTitle("Printer van DSLR-laptop")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Sluiten") { dismiss() } } }
        }
        .onAppear { browser.start() }
        .onDisappear { browser.stop() }
    }
}
