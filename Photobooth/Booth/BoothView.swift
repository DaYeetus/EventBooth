import SwiftUI

/// Het scherm dat gasten zien.
@MainActor
struct BoothView: View {
    @EnvironmentObject var booth: BoothModel
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var camera: CameraController
    @EnvironmentObject var settings: AppSettings

    @State private var showPin = false
    @State private var pinOK = false
    @State private var showAdmin = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if let ev = store.current {
                CameraPreview(camera: camera, active: !showAdmin)
                    .ignoresSafeArea()
                    .opacity(showsCamera ? 1 : 0)

                // Greenscreen: live-beeld met de gekozen achtergrond over het camerabeeld
                if showsCamera, let keyed = booth.liveKeyed {
                    Image(decorative: keyed, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .scaleEffect(x: ev.settings.camera.mirrorPreview != ev.settings.camera.mirrorPhoto ? -1 : 1, y: 1)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipped()
                        .ignoresSafeArea()
                        .allowsHitTesting(false)
                }

                content(ev)
                    .transition(.opacity)
            } else {
                NoEventView { openAdmin() }
            }

            // Demostand: duidelijk in beeld (niet tijdens het aftellen en de flits)
            if settings.isDemo && !showsCamera {
                if booth.phase == .result {
                    // Bij het resultaat klein rechtsboven, zodat het printje vrij blijft
                    DemoBadge(compact: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 14)
                        .allowsHitTesting(false)
                } else {
                    DemoBadge()
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 18)
                        .allowsHitTesting(false)
                }
            }

            // Demostand: laten zien hoe je in het menu komt
            if settings.isDemo && !showsCamera && booth.phase != .result {
                DemoMenuHint()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.top, 14).padding(.leading, 14)
                    .allowsHitTesting(false)
            }

            // Verborgen beheerknop: houd linksboven (of rechtsboven) 1,5 seconde vast, of tik er 5× snel op
            HStack {
                AdminHotCorner { openAdmin() }
                Spacer()
                AdminHotCorner { openAdmin() }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
        }
        .animation(.easeInOut(duration: 0.25), value: booth.phase)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sheet(isPresented: $showPin, onDismiss: {
            if pinOK { showAdmin = true }
        }) {
            // Demostand: vaste pincode 0000 (staat ook in de hint linksboven)
            PinView(pin: settings.isDemo ? "0000" : settings.adminPin, hint: settings.isDemo ? "Demo: pincode 0000" : nil) { ok in
                pinOK = ok
                showPin = false
            }
        }
        .fullScreenCover(isPresented: $showAdmin, onDismiss: { booth.enterIdle() }) {
            AdminView()
        }
    }

    private var showsCamera: Bool {
        switch booth.phase {
        case .countdown, .flash, .recording: return true
        default: return false
        }
    }

    private func openAdmin() {
        booth.cancelSession()
        pinOK = false
        showPin = true
    }

    @ViewBuilder
    private func content(_ ev: EventConfig) -> some View {
        switch booth.phase {
        case .idle:
            AttractView(event: ev)
                .contentShape(Rectangle())
                .onTapGesture { booth.start() }
        case .chooseMode:
            ModePickerView(event: ev)
        case .chooseBackground:
            BackgroundPickerView(event: ev)
        case .chooseFilter:
            FilterPickerView(event: ev)
        case let .recording(label, detail, seconds):
            RecordingOverlay(label: label, detail: detail, seconds: seconds, color: ev.highlightColor) {
                booth.stopRecording()
            }
        case let .countdown(shot, total, value):
            CountdownOverlay(shot: shot, total: total, value: value, color: ev.highlightColor)
        case .flash:
            Color.white.ignoresSafeArea()   // het scherm helpt mee als extra licht
        case let .shotPreview(shot, total):
            ShotPreview(image: booth.lastShot, shot: shot, total: total)
        case .processing:
            ProcessingView()
        case .result:
            ReviewView(event: ev)
        case .message(let text):
            MessageView(text: text)
        }
    }
}

// MARK: - Startscherm

@MainActor
struct AttractView: View {
    let event: EventConfig
    @EnvironmentObject var store: EventStore
    @State private var pulse = false

    var body: some View {
        let s = event.settings.start
        VStack(spacing: 22) {
            Spacer()
            // Titel en startknop kunnen uit als ze al in de startvideo/-afbeelding zitten
            if s.showOverlay ?? false {
                Text(s.title)
                    .font(.system(size: 76, weight: .bold, design: .rounded))
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.35), radius: 12)
                if !s.subtitle.isEmpty {
                    Text(s.subtitle)
                        .font(.system(size: 32, weight: .medium, design: .rounded))
                        .multilineTextAlignment(.center)
                        .shadow(color: .black.opacity(0.3), radius: 8)
                }
                Text(s.buttonText)
                    .font(.system(size: 38, weight: .heavy, design: .rounded))
                    .foregroundStyle(event.buttonTextColor)
                    .padding(.horizontal, 64)
                    .padding(.vertical, 24)
                    .background(Capsule().fill(event.buttonColor))
                    .shadow(color: .black.opacity(0.3), radius: 16, y: 6)
                    .scaleEffect(pulse ? 1.06 : 1)
                    .padding(.top, 20)
            }
            Spacer()
        }
        .foregroundStyle(Color(hex: s.textColor))
        .padding(60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color(hex: s.backgroundColor)
                if let video = store.videoURL(asset: s.backgroundAsset) {
                    LoopingVideoView(url: video)
                } else if let bg = store.image(asset: s.backgroundAsset) {
                    Image(uiImage: bg)
                        .resizable()
                        .scaledToFill()
                }
            }
            .ignoresSafeArea()
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 1.1).repeatForever(autoreverses: true)) { pulse = true }
        }
    }
}

// MARK: - Aftellen

@MainActor
struct CountdownOverlay: View {
    let shot: Int
    let total: Int
    let value: Int
    let color: Color

    var body: some View {
        ZStack {
            Text("\(value)")
                .font(.system(size: 260, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.5), radius: 20)
                .id(value)
                .transition(.scale(scale: 1.6).combined(with: .opacity))
            VStack {
                Text(total > 1 ? "Foto \(shot) van \(total)" : "Kijk in de camera!")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(color.opacity(0.85)))
                    .padding(.top, 40)
                Spacer()
            }
        }
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: value)
    }
}

@MainActor
struct ShotPreview: View {
    let image: UIImage?
    let shot: Int
    let total: Int

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(40)
            }
            if shot < total {
                VStack {
                    Spacer()
                    Text("Klaar voor de volgende?")
                        .font(.system(size: 34, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.bottom, 50)
                }
            }
        }
    }
}

@MainActor
struct ProcessingView: View {
    var body: some View {
        VStack(spacing: 24) {
            ProgressView().controlSize(.large).tint(.white)
            Text("Even geduld…")
                .font(.system(size: 34, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }
}

@MainActor
struct MessageView: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 36, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .padding(60)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
    }
}

@MainActor
struct NoEventView: View {
    let openAdmin: () -> Void
    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "camera.aperture")
                .font(.system(size: 80))
            Text("Nog geen event ingesteld")
                .font(.title.bold())
            Text("Open het beheer om de server te koppelen en een event te kiezen.\nStandaard-pincode: 1234")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button("Beheer openen", action: openAdmin)
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
        }
        .foregroundStyle(.white)
        .padding()
    }
}


/// Onzichtbaar hoekje voor het beheer. Werkt met vasthouden (ook als je vinger iets beweegt)
/// én met 5 snelle tikken, en wint altijd van de "tik om te starten" eronder.
struct AdminHotCorner: View {
    var action: () -> Void
    @State private var holdTask: Task<Void, Never>?
    @State private var down = false
    @State private var taps: [Date] = []

    var body: some View {
        Color.clear
            .frame(width: 160, height: 160)
            .contentShape(Rectangle())
            .highPriorityGesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .local)
                    .onChanged { _ in
                        guard !down else { return }
                        down = true
                        holdTask?.cancel()
                        holdTask = Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            guard !Task.isCancelled, down else { return }
                            fire()
                        }
                    }
                    .onEnded { _ in
                        down = false
                        holdTask?.cancel()
                        let now = Date()
                        taps = taps.filter { now.timeIntervalSince($0) < 2.5 } + [now]
                        if taps.count >= 5 { fire() }
                    }
            )
    }

    private func fire() {
        taps = []
        holdTask?.cancel()
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        action()
    }
}

/// Melding in de demostand (geen code): printen en delen staan uit
/// Hint in de hoek (alleen in de demostand)
struct DemoMenuHint: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.tap.fill").font(.system(size: 20))
            VStack(alignment: .leading, spacing: 1) {
                Text("Menu: tik hier 5× of houd ingedrukt").font(.system(size: 14, weight: .semibold, design: .rounded))
                Text("Pincode 0000").font(.system(size: 13, weight: .medium, design: .rounded)).opacity(0.85)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 14).fill(Color.black.opacity(0.55)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.orange.opacity(0.9), lineWidth: 1.5))
    }
}

struct DemoBadge: View {
    var compact = false
    var body: some View {
        VStack(spacing: 4) {
            Text("DEMO").font(.system(size: compact ? 15 : 22, weight: .black, design: .rounded)).tracking(compact ? 3 : 4)
            if !compact {
                Text("Printen en delen staan uit. Code invullen: menu linksboven (pincode 0000) › Code.")
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
                Text("Account of code aanvragen: \(AppSettings.contactEmail)")
                    .font(.system(size: 14, weight: .medium, design: .rounded)).opacity(0.85)
            }
        }
        .multilineTextAlignment(.center)
        .foregroundStyle(.white)
        .padding(.horizontal, compact ? 14 : 22).padding(.vertical, compact ? 6 : 12)
        .background(RoundedRectangle(cornerRadius: compact ? 12 : 16).fill(Color.orange.opacity(0.92)))
        .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
        .padding(.horizontal, 20)
    }
}
