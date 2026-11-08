import SwiftUI

/// Opname-modus: speelt alle ingebouwde loopjes één voor één af, met het nummer groot op het scherm,
/// zodat je de ring kunt filmen. Uit die video worden daarna de voorbeelden voor alle loopjes gemaakt.
@MainActor
struct RecordModeView: View {
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var store: EventStore
    @Environment(\.dismiss) private var dismiss

    @AppStorage("recSeconds") private var seconds = 6
    @AppStorage("recSpeed") private var speed = 3
    @AppStorage("recBrightness") private var brightness = 5
    @State private var from = 1
    @State private var to = 180
    @State private var running = false
    @State private var current: Int?
    @State private var phase = ""
    @State private var task: Task<Void, Never>?

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if running {
                VStack(spacing: 10) {
                    Text(current.map(String.init) ?? "")
                        .font(.system(size: 260, weight: .black, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    Text(phase).font(.title2).foregroundStyle(.white.opacity(0.7))
                    Button("Stoppen") { stop() }
                        .buttonStyle(.bordered).tint(.white).padding(.top, 30)
                }
            } else {
                setup
            }
        }
        .statusBarHidden()
        .onAppear {
            let r = led.type.animationRange
            from = max(from, r.lowerBound); to = min(max(to, from), r.upperBound)
            if to == 180 && r.upperBound == 200 { to = 200 }
        }
        .onDisappear { stop() }
    }

    private var setup: some View {
        Form {
            Section {
                Text("De app speelt de loopjes één voor één af op de ring, met het nummer groot op het scherm. Film de hele ring (inclusief het scherm) van voren, liefst vanaf statief of tegen iets aan, in een niet al te lichte ruimte. Stuur de video daarna door; dan maak ik er voor elk loopje een voorbeeld van.")
                    .font(.callout)
                if !led.isReady {
                    Label("LED-ring niet verbonden (\(led.state.text))", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
            Section("Instellingen") {
                Stepper("Van loopje \(from)", value: $from, in: led.type.animationRange.lowerBound...to)
                Stepper("Tot en met loopje \(to)", value: $to, in: from...led.type.animationRange.upperBound)
                Stepper("Seconden per loopje: \(seconds)", value: $seconds, in: 3...15)
                Stepper("Snelheid op de ring: \(speed)", value: $speed, in: 0...6)
                Stepper("Helderheid: \(brightness)", value: $brightness, in: 1...6)
                let total = (to - from + 1) * (seconds + 1) + 8
                Text("Duur: ongeveer \(total / 60) min \(total % 60) s").foregroundStyle(.secondary)
            }
            Section {
                Button("Start opname-modus") { start() }
                    .bold()
                    .disabled(!led.isReady)
                Button("Sluiten") { dismiss() }
            } footer: {
                Text("Tip: start eerst de video-opname op je telefoon en tik dan hier op Start. Het begint met 5 seconden aftellen en een witte flits (om de video te synchroniseren). Tussen elk loopje is de ring 1 seconde uit. Te lange video? Doe het in delen, bijvoorbeeld 1–60, 61–120 en 121–180.")
            }
        }
        .frame(maxWidth: 640)
    }

    private func start() {
        running = true
        task = Task { @MainActor in
            for s in stride(from: 5, through: 1, by: -1) {
                current = nil; phase = "Start over \(s)…"
                led.showColor(RGB(r: 0, g: 0, b: 0))
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
            }
            phase = "Synchronisatie"
            led.showColor(RGB(r: 255, g: 255, b: 255), brightness: brightness)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            led.showColor(RGB(r: 0, g: 0, b: 0))
            try? await Task.sleep(nanoseconds: 1_000_000_000)

            for n in from...to {
                if Task.isCancelled { return }
                current = n
                phase = "loopje \(n) van \(to)"
                led.showColor(RGB(r: 0, g: 0, b: 0))           // korte pauze = scheiding in de video
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                led.testAnimation(n, speed: speed, brightness: brightness)
                try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000)
            }
            phase = "Klaar! Stop de video-opname."
            current = nil
            led.showColor(RGB(r: 0, g: 0, b: 0))
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            running = false
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        running = false
        if let ev = store.current { led.startIdle(ev.settings.led) }
    }
}
