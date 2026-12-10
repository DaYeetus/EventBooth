import SwiftUI

/// Toegang tot het ontwikkelaarsmenu met een aparte pincode.
@MainActor
struct DevGateView: View {
    @EnvironmentObject var settings: AppSettings
    @State private var unlocked = false
    @State private var pin = ""
    @State private var pin2 = ""
    @State private var message: String?
    @State private var fails = 0
    @State private var lockedUntil: Date?
    @State private var refreshTick = 0      // opnieuw tekenen na ophalen

    var body: some View {
        if unlocked {
            DevMenuView()
        } else {
            Form {
                if refreshTick >= 0 && !DevPin.isSet {
                    Section {
                        Text("De ontwikkelaarspin is nog niet ingesteld of nog niet ontvangen.")
                        Button("Nu ophalen van de website") {
                            Task {
                                guard let api = APIClient(settings: settings) else { message = "Geen server ingesteld."; return }
                                do { _ = try await api.ping(); message = DevPin.isSet ? nil : "Nog geen pin ontvangen. Is hij op de website ingesteld (Ontwikkelaar)?" }
                                catch { message = "Ophalen mislukt: \(error.localizedDescription)" }
                                refreshTick += 1
                            }
                        }
                    } footer: {
                        Text("Stel hem in op de website met het ontwikkelaarsaccount (Ontwikkelaar). De iPad haalt hem binnen een minuut op.")
                    }
                } else {
                    Section {
                        SecureField("Ontwikkelaarspin", text: $pin).keyboardType(.numberPad)
                        Button("Openen") { tryUnlock() }
                            .disabled(lockedUntil.map { $0 > Date() } ?? false)
                    }
                }
                if let message { Text(message).foregroundStyle(.red) }
            }
            .navigationTitle("Ontwikkelaar")
        }
    }

    private func tryUnlock() {
        if let l = lockedUntil, l > Date() { return }
        if DevPin.verify(pin) {
            unlocked = true
            return
        }
        fails += 1
        pin = ""
        if fails >= 5 {
            fails = 0
            lockedUntil = Date().addingTimeInterval(300)
            message = "Te veel foute pogingen; 5 minuten op slot."
        } else {
            message = "Verkeerde pin."
        }
    }
}

/// Ontwikkelaarsmenu: printlog, crashmelding, snel printen, online zetten.
@MainActor
struct DevMenuView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var printer: PrintService
    @State private var logText = PrintLog.shared.text
    @State private var logEnabled = PrintLog.shared.enabled
    @State private var crash = CrashLog.last
    @State private var status: String?
    @State private var newPin = ""

    var body: some View {
        Form {
            Section {
                Toggle("Printlog bijhouden", isOn: $logEnabled)
                    .onChange(of: logEnabled) { _, v in PrintLog.shared.enabled = v }
                Toggle("Automatisch online zetten (elke 2 minuten)", isOn: $settings.devLogAutoUpload)
                HStack {
                    Button("Vernieuwen") { refresh() }
                    Spacer()
                    Button("Nu online zetten") { Task { await upload() } }
                    Spacer()
                    ShareLink(item: logText) { Label("Delen", systemImage: "square.and.arrow.up") }
                    Spacer()
                    Button("Wissen", role: .destructive) { PrintLog.shared.clear(); refresh() }
                }
                .buttonStyle(.borderless)
                if let status { Text(status).font(.footnote).foregroundStyle(.secondary) }
                ScrollViewReader { proxy in
                    ScrollView {
                        Text(logText.isEmpty ? "(nog leeg — doe een print)" : logText)
                            .font(.system(size: 11, design: .monospaced))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(height: 420)
                    .onAppear { proxy.scrollTo("end") }
                    .onChange(of: logText) { _, _ in proxy.scrollTo("end") }
                }
            } header: { Text("Printlog") } footer: {
                Text("Elke stap van een print met de tijd in milliseconden: printknop, JPEG, adres, verbinden, versturen en het antwoord van de printserver; plus de 'ping' elke 20 s. Online te bekijken via Instellingen › Ontwikkelaar op de website. Ook als bestand in Bestanden › Op mijn iPad › Photobooth › printlog.txt.")
            }

            Section {
                NavigationLink { AnimationBrowserView() } label: {
                    Label("Loopjes bekijken en benoemen", systemImage: "sparkles")
                }
            } header: { Text("LED-ring") } footer: {
                Text("Blader door alle loopjes van de module en geef de mooie een naam. Ze verschijnen dan in de keuzelijst op de website.")
            }

            Section("Printen (test)") {
                PrinterControls(developer: true)
                Toggle("Snel printen (direct naar de printserver)", isOn: Binding(
                    get: { printer.directEnabled }, set: { printer.directEnabled = $0 }))
                if let m = printer.lastMethod { Text("Laatste print: \(m)").font(.footnote).foregroundStyle(.secondary) }
                if let e = printer.lastError { Text(e).font(.footnote).foregroundStyle(.orange) }
            }

            Section("Laatste crashmelding") {
                if let crash {
                    Text(crash).font(.system(.caption2, design: .monospaced)).textSelection(.enabled).lineLimit(20)
                    ShareLink(item: crash) { Label("Doorsturen", systemImage: "square.and.arrow.up") }
                    Button("Wissen", role: .destructive) { CrashLog.clear(); self.crash = nil }
                } else {
                    Text("Geen crash geregistreerd.").foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("Ontwikkelaar")
        .onAppear(perform: refresh)
    }

    private func refresh() {
        logText = PrintLog.shared.text
        crash = CrashLog.last
    }

    private func upload() async {
        guard let api = APIClient(settings: settings) else { status = "Geen server ingesteld."; return }
        status = "Uploaden…"
        do {
            try await api.uploadDevLog(printlog: PrintLog.shared.text, crash: CrashLog.last)
            status = "Online gezet om \(Date().formatted(date: .omitted, time: .standard))."
        } catch {
            status = "Online zetten mislukt: \(error.localizedDescription)"
        }
    }
}

/// Zet de printlog automatisch online als er iets nieuws in staat.
@MainActor
final class DevLogUploader {
    private var task: Task<Void, Never>?
    private var lastSent = ""

    func start(settings: AppSettings) {
        guard task == nil else { return }
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                guard let self, settings.devLogAutoUpload, let api = APIClient(settings: settings) else { continue }
                let text = PrintLog.shared.text
                guard text != self.lastSent, !text.isEmpty else { continue }
                if (try? await api.uploadDevLog(printlog: text, crash: CrashLog.last)) != nil {
                    self.lastSent = text
                }
            }
        }
    }
}
