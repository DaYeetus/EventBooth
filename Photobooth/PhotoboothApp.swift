import SwiftUI

@main
struct PhotoboothApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var store: EventStore
    @StateObject private var camera: CameraController
    @StateObject private var led: LEDController
    @StateObject private var printer: PrintService
    @StateObject private var uploads: UploadQueue
    @StateObject private var booth: BoothModel
    @StateObject private var discovery = PrinterDiscovery()

    init() {
        CrashLog.install()
        let settings = AppSettings()
        let store = EventStore()
        let camera = CameraController()
        let led = LEDController()
        let printer = PrintService(settings: settings)
        let uploads = UploadQueue(settings: settings)
        let booth = BoothModel(settings: settings, store: store, camera: camera, led: led, printer: printer, uploads: uploads)
        _settings = StateObject(wrappedValue: settings)
        _store = StateObject(wrappedValue: store)
        _camera = StateObject(wrappedValue: camera)
        _led = StateObject(wrappedValue: led)
        _printer = StateObject(wrappedValue: printer)
        _uploads = StateObject(wrappedValue: uploads)
        _booth = StateObject(wrappedValue: booth)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(settings)
                .environmentObject(store)
                .environmentObject(camera)
                .environmentObject(led)
                .environmentObject(printer)
                .environmentObject(uploads)
                .environmentObject(booth)
                .environmentObject(discovery)
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
struct RootView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var camera: CameraController
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var booth: BoothModel
    @EnvironmentObject var uploads: UploadQueue
    @EnvironmentObject var printer: PrintService
    @EnvironmentObject var discovery: PrinterDiscovery
    @Environment(\.scenePhase) private var scenePhase
    @State private var started = false
    @State private var devLog = DevLogUploader()
    @State private var diagnostics: DiagnosticsReporter?

    var body: some View {
        Group {
            if settings.isStation {
                StationView()
            } else {
                BoothView()
            }
        }
            .fullScreenCover(isPresented: $settings.adminOpen, onDismiss: {
                if !settings.isStation { booth.enterIdle() }
                NotificationCenter.default.post(name: .pbAdminClosed, object: nil)
            }) {
                AdminView()
            }
            .sheet(isPresented: Binding(get: { discovery.offer != nil && !settings.adminOpen },
                                        set: { if !$0 { discovery.offer = nil } })) {
                PrinterOfferSheet(printers: discovery.offer ?? [])
            }
            .onAppear(perform: startUp)
            .onChange(of: store.current?.id) { _, id in
                // Net een event gekozen: kijken of de printer er is, anders de lijst met printers aanbieden
                if id != nil && !settings.isDemo { offerPrinters(after: 2) }
            }
            .onChange(of: store.current) { _, _ in
                // Niet terug naar het startscherm (en de startscherm-verlichting) terwijl het beheermenu open is,
                // bijv. bij camera afstellen met de flits aan
                if !settings.isStation && !booth.isBusy && !settings.adminOpen { booth.enterIdle() }
            }
            .onChange(of: settings.isDemo) { _, demo in
                // Code geweigerd/verwijderd: demostand. Code (weer) goed: het gekozen event terug.
                if demo {
                    PrintLog.shared.add("code", "demostand: " + (settings.codeMessage.isEmpty ? "geen code" : settings.codeMessage))
                    store.activateDemo()
                } else if let id = settings.selectedEventId {
                    PrintLog.shared.add("code", "code geaccepteerd")
                    if !store.loadCached(id: id) { Task { await store.sync(id: id, settings: settings) } }
                } else {
                    store.activateDemo()   // nog geen event gekozen: tot dan de demo
                }
                if !settings.isStation { booth.enterIdle() }
            }
            .onChange(of: settings.deviceMode) { _, mode in
                // Camera en LED alleen in photobooth-stand
                if mode == "station" { camera.stop(); led.enabled = false }
                else { camera.requestAccessAndStart(); led.enabled = settings.ledEnabled; booth.enterIdle() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    UIApplication.shared.isIdleTimerDisabled = true
                    uploads.kick()
                }
            }
    }

    /// Na het aanzetten of het kiezen van een event: zoeken naar printers en zo nodig de lijst tonen
    private func offerPrinters(after seconds: Double) {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !booth.isBusy else { return }
            discovery.check(printer: printer, profile: store.current?.layout.printerProfile ?? .strip)
        }
    }

    private func startUp() {
        guard !started else { return }
        started = true
        UIApplication.shared.isIdleTimerDisabled = true   // scherm nooit op slot
        CrashLog.sendIfNeeded(settings: settings)         // crash van de vorige keer naar het crashlogboek

        if !settings.isStation { camera.requestAccessAndStart() }
        printer.requestLocalNetworkAccess()   // vraagt meteen om 'Lokaal netwerk' (nodig voor AirPrint)
        printer.startWarmUp()                 // printers alvast opzoeken, zodat printen meteen werkt
        if !settings.isDemo { offerPrinters(after: 8) }   // net aangezet: printer er niet? lijst aanbieden
        camera.apply(settings.camera)

        led.enabled = settings.ledEnabled && !settings.isStation
        led.onPairedChange = { id in settings.ledPeripheralId = id }
        led.onTypeChange = { t in settings.ledType = t.rawValue }
        led.restore(pairedId: settings.ledPeripheralId, type: LEDControllerType(rawValue: settings.ledType) ?? .sp105e)

        settings.watchCodeStatus()
        if settings.isDemo {
            store.activateDemo()                // zonder (geldige) code: demo
            if !settings.isStation { booth.enterIdle() }
            if !settings.normalizedKey.isEmpty, let api = APIClient(settings: settings) {
                Task { _ = try? await api.ping() }   // geweigerde code: misschien inmiddels weer geldig
            }
        } else if let id = settings.selectedEventId {
            store.loadCached(id: id)          // direct starten, ook zonder internet
            if !settings.isStation { booth.enterIdle() }
            Task { await store.sync(id: id, settings: settings) }   // daarna bijwerken als er internet is
        }
        uploads.kick()

        // Wijzigingen op de website (LED-ring, layout, startscherm) meteen overnemen
        store.isBusy = { [weak booth] in booth?.isBusy ?? false }
        store.startAutoRefresh(settings: settings)
        devLog.start(settings: settings)
        uploads.startCleanup()                  // foto's 1 dag na het event van de iPad (als alles online staat)        // printlog online zetten (ontwikkelaarspagina)
        // Diagnose op afstand (website › Apparaten › Diagnose)
        let diag = DiagnosticsReporter(settings: settings, store: store, camera: camera, led: led, printer: printer, uploads: uploads)
        diag.start()
        diagnostics = diag
    }
}
