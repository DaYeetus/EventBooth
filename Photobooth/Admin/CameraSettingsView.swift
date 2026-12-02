import SwiftUI

/// Witbalans, belichting en zoom afstellen met live beeld.
@MainActor
struct CameraSettingsView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var camera: CameraController
    @EnvironmentObject var led: LEDController
    @EnvironmentObject var store: EventStore

    @State private var flashOn = true
    @State private var flashBrightness = 6
    @State private var saveTask: Task<Void, Never>?
    @State private var saveNote: String?
    @State private var testShot: UIImage?

    private let shutterOptions: [Double] = [15, 20, 30, 40, 50, 60, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1000]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 12) {
                ZStack(alignment: .bottomTrailing) {
                    CameraPreview(camera: camera, active: true, fill: false)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    if let testShot {
                        Image(uiImage: testShot)
                            .resizable().scaledToFit()
                            .frame(width: 220)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                            .overlay(RoundedRectangle(cornerRadius: 8).stroke(.white, lineWidth: 2))
                            .padding(12)
                            .onTapGesture { self.testShot = nil }
                    }
                }
                Text(liveValues)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                HStack {
                    Toggle("Flits aan tijdens afstellen", isOn: $flashOn)
                        .disabled(store.current == nil)
                    Button {
                        Task { testShot = await camera.capture() }
                    } label: {
                        Label("Testfoto", systemImage: "camera.shutter.button")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding()
            .frame(maxWidth: .infinity)

            Form {
                Section {
                    Toggle("Automatisch", isOn: $settings.camera.whiteBalanceAuto)
                    if !settings.camera.whiteBalanceAuto {
                        if camera.ranges.supportsLockedWhiteBalance {
                            labeledSlider("Kleurtemperatuur", value: $settings.camera.temperature, range: 2500...9000, step: 50, text: "\(Int(settings.camera.temperature)) K")
                            labeledSlider("Tint (groen ↔ magenta)", value: $settings.camera.tint, range: -150...150, step: 1, text: "\(Int(settings.camera.tint))")
                        } else {
                            Text("Deze camera ondersteunt geen vaste witbalans.").foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("Witbalans") } footer: {
                    Text("Stel de witbalans vast in met de flits aan, zodat de kleuren elke foto hetzelfde zijn.")
                }

                Section {
                    Picker("Modus", selection: $settings.camera.exposureMode) {
                        ForEach(CameraTuning.ExposureMode.allCases) { m in
                            Text(m.title).tag(m)
                        }
                    }
                    switch settings.camera.exposureMode {
                    case .auto:
                        EmptyView()
                    case .bias:
                        labeledSlider("Correctie", value: $settings.camera.bias, range: camera.ranges.minBias...camera.ranges.maxBias, step: 0.1,
                                      text: String(format: "%+.1f EV", settings.camera.bias))
                    case .manual:
                        if camera.ranges.supportsManualExposure {
                            labeledSlider("ISO", value: $settings.camera.iso, range: camera.ranges.minISO...camera.ranges.maxISO, step: 1,
                                          text: "\(Int(settings.camera.iso))")
                            Picker("Sluitertijd", selection: $settings.camera.shutterDenominator) {
                                ForEach(shutterOptions.filter { $0 >= camera.ranges.minShutter && $0 <= camera.ranges.maxShutter }, id: \.self) { d in
                                    Text("1/\(Int(d)) s").tag(d)
                                }
                            }
                            Button("Huidige automatische waarden overnemen") {
                                if camera.currentISO > 0 { settings.camera.iso = camera.currentISO.rounded() }
                                if camera.currentShutter > 0 {
                                    settings.camera.shutterDenominator = shutterOptions.min(by: { abs($0 - camera.currentShutter) < abs($1 - camera.currentShutter) }) ?? 125
                                }
                            }
                        } else {
                            Text("Handmatige belichting wordt niet ondersteund.").foregroundStyle(.secondary)
                        }
                    }
                } header: { Text("Belichting") } footer: {
                    Text("Met de ring als flits werkt 'Handmatig' het meest voorspelbaar: zet de flits aan, kies 1/125 s en stel de ISO in tot het beeld goed is. Het live beeld is dan tijdens het aftellen wat donkerder; dat is normaal.")
                }

                Section("Kadrering") {
                    labeledSlider("Zoom", value: $settings.camera.zoom, range: 1...max(1.01, camera.ranges.maxZoom), step: 0.05,
                                  text: String(format: "%.2f×", Double(settings.camera.zoom)))
                }

                if store.current != nil {
                    Section {
                        labeledSlider("Flits-helderheid", value: Binding(
                            get: { Double(flashBrightness) },
                            set: { flashBrightness = Int($0.rounded()) }), range: 0...6, step: 1, text: "\(flashBrightness)")
                    } header: { Text("Flits") } footer: {
                        Text(saveNote.map { "\($0). Geldt voor dit event, ook op de website." } ?? "Geldt voor dit event, ook op de website.")
                    }
                }

                Section {
                    Button("Alles terug naar automatisch", role: .destructive) {
                        settings.camera = CameraTuning()
                    }
                }
            }
            .frame(width: 430)
        }
        .navigationTitle("Camera")
        .onAppear {
            camera.apply(settings.camera)
            // Flits meteen aan: afstellen gebeurt met het licht van de foto
            if let ev = store.current {
                flashBrightness = ev.settings.led.flashBrightness
                if flashOn { led.flashOn(ev.settings.led) }
            }
        }
        .onChange(of: store.current?.settings.led) { _, s in
            // Event bijgewerkt (bijv. na opslaan): flits blijft aan
            if flashOn, let s { led.flashOn(s) }
        }
        .onChange(of: flashBrightness) { _, v in
            guard var s = store.current?.settings.led, s.flashBrightness != v else { return }
            s.flashBrightness = v
            if flashOn { led.flashOn(s) }
            saveNote = "Opslaan…"
            saveTask?.cancel()
            saveTask = Task { @MainActor in
                try? await Task.sleep(nanoseconds: 800_000_000)
                if Task.isCancelled { return }
                do { try await store.saveLED(s, settings: settings); saveNote = "Opgeslagen" }
                catch { saveNote = error.localizedDescription }
            }
        }
        .onChange(of: settings.camera) { _, new in camera.apply(new) }
        .onChange(of: flashOn) { _, on in
            guard let ev = store.current else { return }
            if on { led.flashOn(ev.settings.led) } else { led.startIdle(ev.settings.led) }
        }
        .onDisappear {
            if flashOn, let ev = store.current { led.startIdle(ev.settings.led) }
        }
    }

    private var liveValues: String {
        let shutter = camera.currentShutter > 0 ? "1/\(Int(camera.currentShutter.rounded())) s" : "–"
        return "Nu: ISO \(Int(camera.currentISO)) · \(shutter) · \(Int(camera.currentTemperature)) K"
    }

    private func labeledSlider<V: BinaryFloatingPoint>(_ title: String, value: Binding<V>, range: ClosedRange<V>, step: V.Stride, text: String) -> some View where V.Stride: BinaryFloatingPoint {
        VStack(alignment: .leading) {
            HStack {
                Text(title)
                Spacer()
                Text(text).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}
