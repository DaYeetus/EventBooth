import SwiftUI

/// LED-ring: koppelen met de SP105E of de SP107E/Salsa-module, testen en de strip instellen.
@MainActor
struct LEDSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var store: EventStore

    @State private var testColor = Color.pink
    @State private var brightness = 4
    @AppStorage("ledPixelCount") private var pixels = 60
    @AppStorage("ledPixelType") private var pixelType = 6      // SP105E: SK6812 RGBW
    @AppStorage("ledColorOrder") private var colorOrder = 2    // GRB
    @AppStorage("ledPixelType107") private var pixelType107 = 0x18   // SP107E: SK6812 RGBW
    @AppStorage("ledColorOrder107") private var colorOrder107 = 2    // GRBW
    @State private var statusText: String?
    @State private var showDiagnostics = false
    @State private var showAllDevices = false

    var body: some View {
        Form {
            Section {
                Toggle("LED-ring gebruiken", isOn: $settings.ledEnabled)
                HStack {
                    Text("Status")
                    Spacer()
                    Text(led.state.text).foregroundStyle(.secondary)
                }
                if let name = led.deviceName {
                    HStack { Text("Controller"); Spacer(); Text(name).foregroundStyle(.secondary) }
                }
                Picker("Type controller", selection: $led.type) {
                    ForEach(LEDControllerType.allCases) { t in Text(t.title).tag(t) }
                }
                if led.state == .scanning {
                    Button("Stop met zoeken") { led.stopScan() }
                } else {
                    Button("Zoek controller") { led.startScan() }
                }
                if led.state == .scanning || !led.discovered.isEmpty {
                    Toggle("Ook andere Bluetooth-apparaten tonen", isOn: $showAllDevices).font(.footnote)
                }
                ForEach(led.discovered.filter { $0.likely || showAllDevices }) { d in
                    Button {
                        led.pair(d)
                    } label: {
                        HStack {
                            Image(systemName: d.likely ? "lightbulb.led.fill" : "dot.radiowaves.left.and.right")
                            VStack(alignment: .leading) {
                                Text(d.name)
                                if d.connectedElsewhere {
                                    Text("Verbonden met een andere app (bijv. Fiesta)").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !d.connectedElsewhere {
                                Text("\(d.rssi) dBm").foregroundStyle(.secondary).font(.caption)
                            }
                        }
                    }
                }
                if !led.diagnostics.isEmpty {
                    DisclosureGroup("Technische gegevens van de controller", isExpanded: $showDiagnostics) {
                        Text(led.diagnostics)
                            .font(.system(.footnote, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if led.state != .notPaired {
                    Button("Controller vergeten", role: .destructive) { led.forget() }
                }
            } header: { Text("Verbinding") } footer: {
                Text("Kies het juiste type: de losse SP105E, of SP107E voor de module die in de Salsa zit. Zie je de Salsa-module niet? Open dan even Fiesta zodat de module verbonden is, tik hier op 'Zoek controller' (hij verschijnt als 'verbonden met een andere app'), koppel hem en sluit Fiesta daarna helemaal af. Na het koppelen verbindt de app automatisch opnieuw.")
            }

            Section("Testen") {
                ColorPicker("Kleur", selection: $testColor, supportsOpacity: false)
                Button("Toon kleur") { led.showColor(rgb(testColor)) }
                Button("Flits (zoals tijdens een foto)") {
                    if let ev = store.current { led.flashOn(ev.settings.led) } else { led.showColor(RGB(r: 255, g: 255, b: 255)) }
                }
                Button("Startscherm-verlichting van dit event") {
                    if let ev = store.current { led.startIdle(ev.settings.led) }
                }
                .disabled(store.current == nil)
                Stepper("Helderheid: \(brightness)", value: $brightness, in: 0...6)
                    .onChange(of: brightness) { _, v in led.setBrightness(v) }
                Button("Aan / uit wisselen") { led.togglePower() }
                Button("Status uitlezen") {
                    Task {
                        if let s = await led.requestStatus() {
                            statusText = s.summary
                        } else {
                            statusText = "Geen antwoord van de controller."
                        }
                    }
                }
                if let statusText { Text(statusText).font(.footnote).foregroundStyle(.secondary) }
            }

            Section {
                NavigationLink {
                    EventLEDView()
                } label: {
                    Label("Verlichting van dit event (startscherm, aftellen, flits)", systemImage: "paintpalette")
                }
                .disabled(store.current == nil)
                NavigationLink {
                    AnimationBrowserView()
                } label: {
                    Label("Loopjes bekijken en benoemen", systemImage: "sparkles")
                }
            } header: { Text("Ingebouwde loopjes") } footer: {
                Text("Blader door alle loopjes van de controller (SP105E: 0–200, SP107E/Salsa: 1–180) en geef de mooie een naam. Ze verschijnen dan in de keuzelijst op de website.")
            }

            Section {
                Stepper("Aantal LEDs: \(pixels)", value: $pixels, in: 1...(led.type == .sp107e ? 960 : 2048))
                if led.type == .sp107e {
                    Picker("Type LED", selection: $pixelType107) {
                        ForEach(SP107E.chipTypes.indices, id: \.self) { i in Text(SP107E.chipTypes[i]).tag(i) }
                    }
                    let orders = SP107E.isRGBW(chip: pixelType107) ? SP107E.colorOrdersRGBW : SP107E.colorOrdersRGB
                    Picker("Kleurvolgorde", selection: $colorOrder107) {
                        ForEach(orders.indices, id: \.self) { i in Text(orders[i]).tag(i) }
                    }
                    Button("Naar controller sturen") { led.configureStrip(pixels: pixels, chip: pixelType107, order: colorOrder107) }
                        .disabled(!led.isReady)
                } else {
                    Picker("Type LED", selection: $pixelType) {
                        ForEach(SP105E.pixelTypes.indices, id: \.self) { i in Text(SP105E.pixelTypes[i]).tag(i) }
                    }
                    Picker("Kleurvolgorde", selection: $colorOrder) {
                        ForEach(SP105E.colorOrders.indices, id: \.self) { i in Text(SP105E.colorOrders[i]).tag(i) }
                    }
                    Button("Naar controller sturen") { led.configureStrip(pixels: pixels, chip: pixelType, order: colorOrder) }
                        .disabled(!led.isReady)
                }
            } header: { Text("Strip instellen (eenmalig)") } footer: {
                Text("De controller onthoudt dit. De Salsa-module staat waarschijnlijk al goed ingesteld door Fiesta: lees eerst 'Status uitlezen' en verander hier alleen iets als de kleuren niet kloppen (rood is groen: probeer een andere kleurvolgorde).")
            }
        }
        .navigationTitle("LED-ring")
        .onChange(of: settings.ledEnabled) { _, on in led.enabled = on }
        .onDisappear {
            if let ev = store.current { led.startIdle(ev.settings.led) }
        }
    }

    private func rgb(_ c: Color) -> RGB {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        _ = UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        func byte(_ v: CGFloat) -> UInt8 { UInt8(max(0, min(255, (v * 255).rounded()))) }
        return RGB(r: byte(r), g: byte(g), b: byte(b))
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
