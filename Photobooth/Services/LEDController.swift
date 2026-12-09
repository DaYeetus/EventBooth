import Combine
import Foundation
import CoreBluetooth

// MARK: - Typen controllers

/// Welke Bluetooth-controller de LED-ring aanstuurt
enum LEDControllerType: String, CaseIterable, Identifiable {
    case sp105e
    case sp107e     // ook de module die in de Salsa 1 zit

    var id: String { rawValue }
    var title: String {
        switch self {
        case .sp105e: return "SP105E"
        case .sp107e: return "SP107E / Salsa-module"
        }
    }
    /// Nummers van de ingebouwde loopjes
    var animationRange: ClosedRange<Int> {
        switch self {
        case .sp105e: return 0...200
        case .sp107e: return 1...180
        }
    }

    /// Gok op basis van de naam die de controller uitzendt
    static func guess(from name: String) -> LEDControllerType? {
        let n = name.uppercased()
        if n.contains("107") || n.range(of: #"^S4[-_ ]?[0-9A-F]"#, options: .regularExpression) != nil { return .sp107e }   // Salsa (S4-…) = SP107E
        if n.contains("105") { return .sp105e }
        return nil
    }
}

/// Gezamenlijke service van de SP-controllers
enum SPBLE {
    static let serviceUUID = CBUUID(string: "FFE0")
    static let characteristicUUID = CBUUID(string: "FFE1")
}

/// Protocol van de SP105E: 5 bytes, 0x38 + drie databytes + opcode.
/// Bron: github.com/kernzerfall/sp105e-rs
enum SP105E {
    static func cmd(_ op: UInt8, _ a: UInt8 = 0, _ b: UInt8 = 0, _ c: UInt8 = 0) -> Data {
        Data([0x38, a, b, c, op])
    }

    static let hello = cmd(0xD5)
    static let status = cmd(0x10)
    static let powerToggle = cmd(0xAA)          // let op: wisselt aan/uit
    static func color(_ c: RGB) -> Data { cmd(0x1E, c.r, c.g, c.b) }
    static let white1 = cmd(0x3B)               // alleen het W-kanaal (RGBW-strips)
    static let white2 = cmd(0x56)
    static func animation(_ n: Int) -> Data { cmd(0x2C, UInt8(clamping: max(0, min(200, n)))) }
    static let speedUp = cmd(0x03)
    static let speedDown = cmd(0x09)
    static let brightnessUp = cmd(0x2A)
    static let brightnessDown = cmd(0x28)
    static func pixelCount(_ n: Int) -> Data {
        let v = UInt16(clamping: max(1, min(2048, n)))
        return cmd(0x2D, UInt8(v >> 8), UInt8(v & 0xFF))
    }
    static func pixelType(_ t: Int) -> Data { cmd(0x1C, UInt8(clamping: t)) }
    static func colorOrder(_ o: Int) -> Data { cmd(0x3C, UInt8(clamping: o)) }

    static let pixelTypes = ["SM16703", "TM1804", "UCS1903", "WS2811", "WS2801", "SK6812", "SK6812 RGBW", "LPD6803",
                             "LPD8806", "APA102", "APA105", "TM1814", "TM1914", "TM1913", "P9813", "INK1003", "DMX512",
                             "P943S", "P9411", "P9412", "P9413", "P9414", "TX1812", "TX1813", "GS8206", "GS8208", "SK9822"]
    static let colorOrders = ["RGB", "RBG", "GRB", "GBR", "BRG", "BGR"]
    static let helloReply = Data([0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0xBF])
}

/// Protocol van de SP107E ("LED Chord"): 4 bytes, drie databytes + opcode.
/// Bron: github.com/monty68/uniled (lib/ble/led_chord.py)
enum SP107E {
    static func cmd(_ op: UInt8, _ a: UInt8 = 0, _ b: UInt8 = 0, _ c: UInt8 = 0) -> Data {
        Data([a, b, c, op])
    }

    static let powerOn = cmd(0xAA)
    static let powerOff = cmd(0xBB)
    static let status = cmd(0x02)
    static func color(_ c: RGB) -> Data { cmd(0x0C, c.r, c.g, c.b) }
    static func brightness(_ v: UInt8) -> Data { cmd(0x0A, v) }      // 0–255
    static func white(_ v: UInt8) -> Data { cmd(0x0B, v) }           // W-kanaal 0–255
    static func effect(_ n: Int) -> Data { cmd(0x08, UInt8(clamping: n)) }
    static func speed(_ s: Int) -> Data { cmd(0x09, UInt8(clamping: max(1, min(186, s)))) }
    static func chipType(_ t: Int) -> Data { cmd(0x05, UInt8(clamping: t)) }
    static func colorOrder(_ o: Int) -> Data { cmd(0x04, UInt8(clamping: o)) }
    static func segments(_ count: Int, pixels: Int) -> Data { cmd(0x06, UInt8(clamping: count), UInt8(clamping: pixels)) }
    static let staticEffect = 0xB5

    /// Maximaal 150 LEDs per segment en 960 in totaal: verdeel de ring over gelijke segmenten
    static func segmentsFor(pixels n: Int) -> (count: Int, pixels: Int) {
        let total = max(1, min(960, n))
        let count = Int((Double(total) / 150).rounded(.up))
        return (count, Int((Double(total) / Double(count)).rounded(.up)))
    }

    static let chipTypes = ["SM16703", "TM1804", "UCS1903", "WS2811", "WS2801", "SK6812", "LPD6803", "LPD8806",
                            "APA102", "APA105", "DMX512", "TM1914", "TM1913", "P9813", "INK1003", "P943S", "P9411",
                            "P9413", "TX1812", "TX1813", "GS8206", "GS8208", "SK9822",
                            "TM1814 (RGBW)", "SK6812 RGBW", "P9414 (RGBW)", "P9412 (RGBW)"]
    static func isRGBW(chip: Int) -> Bool { (0x17...0x1A).contains(chip) }
    static let colorOrdersRGB = ["RGB", "RBG", "GRB", "GBR", "BRG", "BGR"]
    static let colorOrdersRGBW = ["RGBW", "RBGW", "GRBW", "GBRW", "BRGW", "BGRW", "RGWB", "RBWG", "RWGB", "RWBG", "GRWB", "GBWR",
                                  "GWRB", "GWBR", "BRWG", "BGWR", "BWRG", "BWGR", "WRGB", "WRBG", "WGRB", "WGBR", "WBRG", "WBGR"]
}

/// Uitgelezen status, voor beide typen
struct LEDStatus: Equatable {
    var power: Bool
    var summary: String

    /// SP105E: 8 bytes
    init?(sp105e d: Data) {
        guard d.count >= 8 else { return nil }
        let b = [UInt8](d.prefix(8))
        power = b[0] != 0
        let mode: String
        switch b[1] {
        case 0...200: mode = "loopje \(b[1])"
        case 0xC9: mode = "eigen kleur"
        case 0xCA: mode = "rood"
        case 0xCB: mode = "groen"
        case 0xCC: mode = "blauw"
        case 0xCD: mode = "wit 1"
        case 0xCE: mode = "wit 2"
        default: mode = "onbekend"
        }
        let type = SP105E.pixelTypes.indices.contains(Int(b[4])) ? SP105E.pixelTypes[Int(b[4])] : "?"
        let order = SP105E.colorOrders.indices.contains(Int(b[5])) ? SP105E.colorOrders[Int(b[5])] : "?"
        summary = "Aan: \(power ? "ja" : "nee") · \(mode) · helderheid \(b[3])/6 · snelheid \(b[2])/6 · \(type) · \(order)"
    }

    /// SP107E: twee berichten van 15 bytes (00 01 … en 00 02 …), samen 26 databytes
    init?(sp107e d: Data) {
        guard d.count >= 26 else { return nil }
        let b = [UInt8](d.prefix(26))
        power = b[0] != 0
        let chip = Int(b[2])
        let effect = Int(b[5])
        let mode = effect == SP107E.staticEffect ? "vaste kleur" : (effect < SP107E.staticEffect ? "loopje \(effect)" : "muziekeffect")
        let type = SP107E.chipTypes.indices.contains(chip) ? SP107E.chipTypes[chip] : "?"
        let orders = SP107E.isRGBW(chip: chip) ? SP107E.colorOrdersRGBW : SP107E.colorOrdersRGB
        let order = orders.indices.contains(Int(b[1])) ? orders[Int(b[1])] : "?"
        summary = "Aan: \(power ? "ja" : "nee") · \(mode) · helderheid \(b[10])/255 · wit \(b[11]) · snelheid \(b[9]) · \(type) · \(order) · \(b[3]) × \(b[4]) LEDs"
    }
}

struct DiscoveredLED: Identifiable {
    let id: UUID
    let name: String
    var rssi: Int
    let peripheral: CBPeripheral
    var likely: Bool          // waarschijnlijk een LED-controller (naam of FFE0-service)
    var connectedElsewhere: Bool
}

/// Stuurt de LED-ring aan via een SP105E of SP107E (Salsa). Alle CoreBluetooth-callbacks lopen op de main thread.
final class LEDController: NSObject, ObservableObject {
    enum ConnectionState: Equatable {
        case bluetoothOff, unauthorized, notPaired, scanning, connecting, connected

        var text: String {
            switch self {
            case .bluetoothOff: return "Bluetooth staat uit"
            case .unauthorized: return "Geen toestemming voor Bluetooth"
            case .notPaired: return "Geen controller gekoppeld"
            case .scanning: return "Zoeken…"
            case .connecting: return "Verbinden…"
            case .connected: return "Verbonden"
            }
        }
    }

    /// Wat de ring nu hoort te doen; wordt opnieuw toegepast na een herverbinding.
    private enum Scene {
        case none, idle(LEDSettings), countdown(LEDSettings), flash(LEDSettings), color(RGB)
    }

    @Published private(set) var state: ConnectionState = .notPaired {
        didSet { if oldValue != state { PrintLog.shared.add("led", state.text) } }
    }
    @Published private(set) var discovered: [DiscoveredLED] = []
    @Published private(set) var lastStatus: LEDStatus?
    @Published private(set) var deviceName: String?
    /// Overzicht van services en kenmerken van de gekoppelde controller (voor foutzoeken)
    @Published private(set) var diagnostics: String = ""
    @Published var type: LEDControllerType = .sp105e {
        didSet {
            if oldValue != type {
                resetKnownState()
                onTypeChange?(type)
            }
        }
    }

    var enabled = true {
        didSet { if !enabled { stopEffect(); queue.removeAll() } }
    }
    /// Wordt aangeroepen als de gekoppelde controller verandert (om te bewaren in AppSettings)
    var onPairedChange: ((String?) -> Void)?
    var onTypeChange: ((LEDControllerType) -> Void)?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var savedId: UUID?
    private var queue: [Data] = []
    private var pumping = false
    private var writeGeneration = 0
    // SP105E kent alleen stappen omhoog/omlaag; bijhouden waar we staan
    private var knownBrightness: Int?
    private var knownSpeed: Int?
    // SP107E: bijhouden om overbodige commando's te vermijden
    private var whiteLevel: UInt8?
    private var inEffect = false
    private var powerOn = true
    private var statusWaiters: [CheckedContinuation<LEDStatus?, Never>] = []
    private var statusGeneration = 0
    private var notifyBuffer = Data()
    private var effectTask: Task<Void, Never>?
    private var scene: Scene = .none

    override init() {
        super.init()
        NotificationCenter.default.addObserver(forName: .pbLEDStrip, object: nil, queue: .main) { [weak self] _ in
            self?.applyAccountStrip()
        }
        central = CBCentralManager(delegate: self, queue: .main)
    }

    var isReady: Bool { characteristic != nil && state == .connected }

    private func resetKnownState() {
        knownBrightness = nil
        knownSpeed = nil
        whiteLevel = nil
        inEffect = true
    }

    // MARK: Koppelen

    func restore(pairedId: String?, type: LEDControllerType) {
        self.type = type
        savedId = pairedId.flatMap(UUID.init(uuidString:))
        if central.state == .poweredOn { reconnectSaved() }
    }

    func startScan() {
        guard central.state == .poweredOn else { return }
        discovered.removeAll()
        state = .scanning
        // Controllers die al verbonden zijn met een andere app (bijv. Fiesta) zenden niets uit,
        // maar zijn wel op te vragen bij iOS.
        for p in central.retrieveConnectedPeripherals(withServices: [SPBLE.serviceUUID]) {
            discovered.append(DiscoveredLED(id: p.identifier, name: p.name ?? "LED-controller", rssi: 0, peripheral: p,
                                            likely: true, connectedElsewhere: true))
        }
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            guard let self, self.state == .scanning else { return }
            self.stopScan()
        }
    }

    func stopScan() {
        central.stopScan()
        if state == .scanning { state = peripheral == nil ? .notPaired : .connecting }
    }

    func pair(_ led: DiscoveredLED) {
        central.stopScan()
        if let p = peripheral, p.identifier != led.id { central.cancelPeripheralConnection(p) }
        resolveType(name: led.name)
        savedId = led.id
        onPairedChange?(led.id.uuidString)
        peripheral = led.peripheral
        diagnostics = ""
        state = .connecting
        central.connect(led.peripheral)
    }

    func forget() {
        if let p = peripheral { central.cancelPeripheralConnection(p) }
        peripheral = nil
        characteristic = nil
        savedId = nil
        deviceName = nil
        diagnostics = ""
        onPairedChange?(nil)
        state = .notPaired
    }

    private func reconnectSaved() {
        guard let id = savedId else { state = .notPaired; return }
        let p = central.retrievePeripherals(withIdentifiers: [id]).first
            ?? central.retrieveConnectedPeripherals(withServices: [SPBLE.serviceUUID]).first { $0.identifier == id }
        guard let p else { state = .notPaired; return }
        peripheral = p
        state = .connecting
        // connect() blijft wachten tot het apparaat in bereik is; geen time-out nodig
        central.connect(p)
    }

    // MARK: Schrijven (met tempo, de controllers zijn traag)

    /// `coalesce`: een wachtend commando met dezelfde opcode vervangen (alleen de nieuwste kleur telt)
    private func send(_ data: Data, coalesce: Bool = false) {
        guard enabled, characteristic != nil, let op = data.last else { return }
        if coalesce, let last = queue.last, last.count == data.count, last.last == op {
            queue[queue.count - 1] = data
        } else {
            queue.append(data)
        }
        pump()
    }

    private func pump() {
        guard !pumping, let p = peripheral, let ch = characteristic, !queue.isEmpty else { return }
        let noResponse = ch.properties.contains(.writeWithoutResponse)
        if noResponse && !p.canSendWriteWithoutResponse { return }
        pumping = true
        writeGeneration += 1
        let gen = writeGeneration
        p.writeValue(queue.removeFirst(), for: ch, type: noResponse ? .withoutResponse : .withResponse)
        let delay = noResponse ? 0.03 : 1.0  // bij "with response" is 1 s een vangnet als het antwoord uitblijft
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.writeGeneration == gen else { return }
            self.pumping = false
            self.pump()
        }
    }

    // MARK: Status

    @MainActor
    func requestStatus(timeout: Double = 1.5) async -> LEDStatus? {
        guard isReady else { return nil }
        statusGeneration += 1
        let gen = statusGeneration
        return await withCheckedContinuation { cont in
            statusWaiters.append(cont)
            notifyBuffer.removeAll()
            send(type == .sp105e ? SP105E.status : SP107E.status)
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self, self.statusGeneration == gen else { return }
                self.finishStatus(nil)
            }
        }
    }

    private func finishStatus(_ s: LEDStatus?) {
        if let s { lastStatus = s }
        let waiters = statusWaiters
        statusWaiters.removeAll()
        waiters.forEach { $0.resume(returning: s) }
    }

    // MARK: Basisbediening

    /// Helderheid 0–6 (zoals op de website)
    func setBrightness(_ target: Int) {
        let t = max(0, min(6, target))
        switch type {
        case .sp107e:
            send(SP107E.brightness(UInt8((Double(t) / 6 * 255).rounded())), coalesce: true)
        case .sp105e:
            // Alleen stapsgewijs; is de huidige stand onbekend, dan eerst helemaal omlaag
            if knownBrightness == nil {
                for _ in 0..<7 { send(SP105E.brightnessDown) }
                knownBrightness = 0
            }
            let diff = t - (knownBrightness ?? 0)
            for _ in 0..<abs(diff) { send(diff > 0 ? SP105E.brightnessUp : SP105E.brightnessDown) }
            knownBrightness = t
        }
    }

    /// Snelheid van een loopje 0–6
    func setSpeed(_ target: Int) {
        let t = max(0, min(6, target))
        switch type {
        case .sp107e:
            send(SP107E.speed(1 + t * 30), coalesce: true)
        case .sp105e:
            if knownSpeed == nil {
                for _ in 0..<7 { send(SP105E.speedDown) }
                knownSpeed = 0
            }
            let diff = t - (knownSpeed ?? 0)
            for _ in 0..<abs(diff) { send(diff > 0 ? SP105E.speedUp : SP105E.speedDown) }
            knownSpeed = t
        }
    }

    func togglePower() {
        switch type {
        case .sp105e: send(SP105E.powerToggle)
        case .sp107e:
            powerOn.toggle()
            send(powerOn ? SP107E.powerOn : SP107E.powerOff)
        }
    }

    /// Type module bepalen: vast ingesteld op de website (Instellingen › Booths), anders automatisch uit de naam
    /// (S4-… en …107… = SP107E/Salsa, …105… = SP105E).
    func resolveType(name: String?) {
        if let forced = BoothAccount.ledModule { type = forced; return }
        if let name, let guess = LEDControllerType.guess(from: name) { type = guess }
    }

    /// Strip-instellingen van het account (website › Instellingen) één keer naar deze module sturen,
    /// alleen als "naar de controller sturen" aan staat en er iets veranderd is.
    func applyAccountStrip() {
        guard isReady, let s = BoothAccount.ledStrip, s.managed, let id = peripheral?.identifier else { return }
        let chip = type == .sp107e ? s.sp107eChip : s.sp105eType
        let order = type == .sp107e ? s.sp107eOrder : s.sp105eOrder
        let key = "\(type.rawValue)-\(s.pixels)-\(chip)-\(order)"
        let defaultsKey = "ledStripApplied_" + id.uuidString
        guard UserDefaults.standard.string(forKey: defaultsKey) != key else { return }
        configureStrip(pixels: s.pixels, chip: chip, order: order)
        UserDefaults.standard.set(key, forKey: defaultsKey)
        PrintLog.shared.add("led", "strip ingesteld vanaf de website: \(key)")
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.reapplyScene() }
    }

    /// Strip instellen: aantal LEDs, type LED en kleurvolgorde (indexen uit de lijst van het type controller)
    func configureStrip(pixels: Int, chip: Int, order: Int) {
        switch type {
        case .sp105e:
            send(SP105E.pixelType(chip))
            send(SP105E.colorOrder(order))
            send(SP105E.pixelCount(pixels))
        case .sp107e:
            let seg = SP107E.segmentsFor(pixels: pixels)
            send(SP107E.chipType(chip))
            send(SP107E.colorOrder(order))
            send(SP107E.segments(seg.count, pixels: seg.pixels))
        }
    }

    private func sendColor(_ c: RGB, coalesce: Bool = false) {
        switch type {
        case .sp105e:
            send(SP105E.color(c), coalesce: coalesce)
        case .sp107e:
            if inEffect {
                send(SP107E.effect(SP107E.staticEffect))   // van loopje terug naar vaste kleur
                inEffect = false
            }
            setWhite(0)
            send(SP107E.color(c), coalesce: coalesce)
        }
    }

    private func setWhite(_ v: UInt8) {
        guard type == .sp107e, whiteLevel != v else { return }
        whiteLevel = v
        send(SP107E.white(v))
    }

    private func sendAnimation(_ n: Int) {
        switch type {
        case .sp105e:
            send(SP105E.animation(n))
        case .sp107e:
            setWhite(0)
            send(SP107E.effect(max(1, min(180, n))))
            inEffect = true
        }
    }

    func testAnimation(_ n: Int, speed: Int, brightness: Int) {
        stopEffect()
        scene = .none
        setBrightness(brightness)
        sendAnimation(n)
        setSpeed(speed)
    }

    func showColor(_ c: RGB, brightness: Int? = nil) {
        stopEffect()
        scene = .color(c)
        if let brightness { setBrightness(brightness) }
        sendColor(c)
    }

    // MARK: Scènes voor de photobooth

    func startIdle(_ s: LEDSettings) {
        stopEffect()
        scene = .idle(s)
        guard isReady else { return }
        let colors = s.idleColors.map(RGB.init(hex:))
        switch s.idleMode {
        case "off":
            sendColor(RGB(r: 0, g: 0, b: 0))
        case "static":
            setBrightness(s.idleBrightness)
            sendColor(colors.first ?? RGB(r: 255, g: 255, b: 255))
        case "animation":
            setBrightness(s.idleBrightness)
            sendAnimation(s.animation)
            setSpeed(s.animationSpeed)
        default:
            setBrightness(s.idleBrightness)
            guard colors.count > 1 else {
                sendColor(colors.first ?? RGB(r: 255, g: 255, b: 255))
                return
            }
            effectTask = Task { @MainActor [weak self] in
                await self?.runCycle(colors: colors, hold: Double(s.cycleSeconds))
            }
        }
    }

    /// Kleurenloop: vloeiend van kleur naar kleur, daarna even vasthouden.
    @MainActor
    private func runCycle(colors: [RGB], hold: Double) async {
        let fade = min(1.5, max(0.3, hold * 0.6))
        let stepTime = 0.08
        let steps = max(1, Int(fade / stepTime))
        var i = 0
        sendColor(colors[0])
        while !Task.isCancelled {
            let from = colors[i % colors.count]
            let to = colors[(i + 1) % colors.count]
            for k in 1...steps {
                if Task.isCancelled { return }
                sendColor(from.mix(to, Double(k) / Double(steps)), coalesce: true)
                try? await Task.sleep(nanoseconds: UInt64(stepTime * 1_000_000_000))
            }
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: UInt64(max(0.1, hold - fade) * 1_000_000_000))
            i += 1
        }
    }

    func countdown(_ s: LEDSettings) {
        stopEffect()
        scene = .countdown(s)
        guard isReady else { return }
        setBrightness(s.idleBrightness)
        sendColor(RGB(hex: s.countdownColor))
    }

    /// Andere startscherm-verlichting (ander event gekozen of bijgewerkt): meteen tonen, tenzij de ring
    /// nu iets anders doet (aftellen, flits bij camera afstellen, een vaste testkleur).
    func updateIdle(_ s: LEDSettings) {
        switch scene {
        case .none: startIdle(s)
        case .idle(let old) where old != s: startIdle(s)
        default: break
        }
    }

    func flashOn(_ s: LEDSettings) {
        stopEffect()
        scene = .flash(s)
        guard isReady else { return }
        switch type {
        case .sp105e:
            // Eerst de kleur, dan de helderheid: zo staat de ring zo snel mogelijk wit
            switch s.flashMode {
            case "white2": send(SP105E.white2)
            case "rgb": send(SP105E.color(RGB(r: 255, g: 255, b: 255)))
            default: send(SP105E.white1)
            }
            setBrightness(s.flashBrightness)
        case .sp107e:
            let level = UInt8((Double(max(0, min(6, s.flashBrightness))) / 6 * 255).rounded())
            if inEffect {
                send(SP107E.effect(SP107E.staticEffect))
                inEffect = false
            }
            switch s.flashMode {
            case "white2":              // RGB én W vol aan
                send(SP107E.color(RGB(r: 255, g: 255, b: 255)))
                whiteLevel = level; send(SP107E.white(level))
            case "rgb":                 // alleen RGB-wit
                setWhite(0)
                send(SP107E.color(RGB(r: 255, g: 255, b: 255)))
            default:                    // alleen het W-kanaal (mooiste licht bij RGBW)
                send(SP107E.color(RGB(r: 0, g: 0, b: 0)))
                whiteLevel = level; send(SP107E.white(level))
            }
            send(SP107E.brightness(level))
        }
    }

    private func stopEffect() {
        effectTask?.cancel()
        effectTask = nil
        // Openstaande kleurstappen van de loop weggooien
        let colorOp: UInt8 = type == .sp105e ? 0x1E : 0x0C
        queue.removeAll { $0.last == colorOp }
    }

    private func reapplyScene() {
        switch scene {
        case .none: break
        case .idle(let s): startIdle(s)
        case .countdown(let s): countdown(s)
        case .flash(let s): flashOn(s)
        case .color(let c): showColor(c)
        }
    }
}

// MARK: - CoreBluetooth

extension LEDController: CBCentralManagerDelegate, CBPeripheralDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: reconnectSaved()
        case .unauthorized: state = .unauthorized
        default:
            characteristic = nil
            state = .bluetoothOff
        }
    }

    /// Namen van LED-modules (SP105E/SP107E/Salsa en vergelijkbare BLE-ledcontrollers)
    static func nameLooksLED(_ n: String) -> Bool {
        let u = n.uppercased()
        // Salsa-modules heten "S4" + nummer (bijv. S4-1234 of S41234)
        if u.range(of: #"^S4[-_ ]?[0-9A-F]"#, options: .regularExpression) != nil { return true }
        return ["SP10", "SP1", "LED", "SALSA", "BOOTH", "PSC", "BLEDOM", "ELK-", "MELK", "TRIONES", "QHM", "LEDNET", "DUOCO", "HAPPYLIGHT", "MAGICHUE", "STRIP", "RGB"].contains { u.contains($0) }
    }

    /// Apparaten die zeker geen LED-module zijn (tv's, telefoons, koptelefoons, speakers...)
    static func nameIsOtherDevice(_ n: String) -> Bool {
        let u = n.uppercased()
        return ["TV", "[TV]", "SAMSUNG", "LG ", "SONY", "PHILIPS", "BRAVIA", "IPHONE", "IPAD", "MACBOOK", "IMAC", "AIRPODS", "WATCH",
                "BOSE", "JBL", "SONOS", "BEATS", "GALAXY", "PIXEL ", "HEADPHONE", "BUDS", "SPEAKER", "SOUNDBAR", "HUE BRIDGE",
                "FITBIT", "GARMIN", "TILE", "PRINTER", "HP ", "CANON", "EPSON", "KEYBOARD", "MOUSE", "MX "].contains { u.contains($0) }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        let advName = peripheral.name ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let services = advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        let hasLEDService = services.contains(SPBLE.serviceUUID)
        let nameLooksLED = advName.map { LEDController.nameLooksLED($0) } ?? false
        let nameIsOther = advName.map { LEDController.nameIsOtherDevice($0) } ?? false
        // Apparaten zonder naam alleen tonen als ze de LED-service uitzenden (anders wordt de lijst te lang)
        guard advName?.isEmpty == false || hasLEDService else { return }
        let name = (advName?.isEmpty == false ? advName! : "Naamloos apparaat") + (advName == nil ? " (\(peripheral.identifier.uuidString.prefix(4)))" : "")
        if let i = discovered.firstIndex(where: { $0.id == peripheral.identifier }) {
            discovered[i].rssi = RSSI.intValue
        } else {
            discovered.append(DiscoveredLED(id: peripheral.identifier, name: name, rssi: RSSI.intValue, peripheral: peripheral,
                                            likely: (hasLEDService || nameLooksLED) && !nameIsOther, connectedElsewhere: false))
        }
        // Waarschijnlijke LED-controllers bovenaan, daarna op signaalsterkte
        discovered.sort { a, b in
            if a.likely != b.likely { return a.likely }
            return a.rssi > b.rssi
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        deviceName = peripheral.name
        resolveType(name: peripheral.name)
        peripheral.delegate = self
        peripheral.discoverServices(nil)   // alles, zodat ook afwijkende modules gevonden worden
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.reconnectSaved() }
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        characteristic = nil
        pumping = false
        queue.removeAll()
        resetKnownState()
        if savedId == peripheral.identifier {
            state = .connecting
            central.connect(peripheral)   // automatisch opnieuw verbinden
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        for service in peripheral.services ?? [] {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        // Diagnose bijwerken: alle services met hun kenmerken
        var lines: [String] = []
        for s in peripheral.services ?? [] {
            let chars = (s.characteristics ?? []).map { c -> String in
                var p: [String] = []
                if c.properties.contains(.read) { p.append("lezen") }
                if c.properties.contains(.write) { p.append("schrijven") }
                if c.properties.contains(.writeWithoutResponse) { p.append("schrijven-zonder-antwoord") }
                if c.properties.contains(.notify) { p.append("meldingen") }
                return "  · \(c.uuid.uuidString) (\(p.joined(separator: ", ")))"
            }
            lines.append("Service \(s.uuid.uuidString)\n" + chars.joined(separator: "\n"))
        }
        diagnostics = lines.joined(separator: "\n")

        guard characteristic == nil else { return }
        // Voorkeur: FFE1 in FFE0; anders het eerste kenmerk waar we naar kunnen schrijven
        let all = (peripheral.services ?? []).flatMap { $0.characteristics ?? [] }
        let writable = { (c: CBCharacteristic) in c.properties.contains(.write) || c.properties.contains(.writeWithoutResponse) }
        let allKnown = (peripheral.services ?? []).allSatisfy { $0.characteristics != nil }
        // Standaard-services van Bluetooth zelf (apparaatinfo, batterij enz.) nooit gebruiken
        let standard: Set<String> = ["1800", "1801", "180A", "180F", "FE59"]
        let fallback = (peripheral.services ?? [])
            .filter { !standard.contains($0.uuid.uuidString.uppercased()) }
            .flatMap { $0.characteristics ?? [] }
            .first(where: writable)
        guard let ch = all.first(where: { $0.uuid == SPBLE.characteristicUUID && writable($0) })
                ?? (allKnown ? fallback : nil) else { return }
        characteristic = ch
        if ch.properties.contains(.notify) { peripheral.setNotifyValue(true, for: ch) }
        state = .connected
        resetKnownState()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.applyAccountStrip() }

        switch type {
        case .sp105e:
            send(SP105E.hello)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let s = await self.requestStatus(), !s.power {
                    self.send(SP105E.powerToggle)
                }
                self.reapplyScene()
            }
        case .sp107e:
            powerOn = true
            send(SP107E.powerOn)       // SP107E heeft een echt "aan"-commando
            reapplyScene()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let value = characteristic.value else { return }
        switch type {
        case .sp105e:
            notifyBuffer.append(value)
            guard notifyBuffer.count >= 8 else { return }
            let chunk = Data(notifyBuffer.prefix(8))
            notifyBuffer.removeAll()
            if chunk == SP105E.helloReply { return }
            if !statusWaiters.isEmpty, let s = LEDStatus(sp105e: chunk) { finishStatus(s) }
        case .sp107e:
            // Status komt in twee delen van 15 bytes: 00 01 … en 00 02 …
            let b = [UInt8](value)
            guard b.count == 15, b[0] == 0x00 else { return }
            if b[1] == 0x01 {
                notifyBuffer = Data(b[2...])
            } else if b[1] == 0x02, notifyBuffer.count == 13 {
                let combined = notifyBuffer + Data(b[2...])
                notifyBuffer.removeAll()
                if !statusWaiters.isEmpty, let s = LEDStatus(sp107e: combined) { finishStatus(s) }
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        // Volgende commando na een korte pauze
        writeGeneration += 1
        let gen = writeGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { [weak self] in
            guard let self, self.writeGeneration == gen else { return }
            self.pumping = false
            self.pump()
        }
    }

    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        if !pumping { pump() }
    }
}
