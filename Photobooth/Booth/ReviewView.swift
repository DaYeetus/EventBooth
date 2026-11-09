import SwiftUI

/// Resultaatscherm: de strip met de knoppen Print en QR (en eventueel Opnieuw).
/// Blijft staan zolang er iemand het scherm aanraakt; daarna "Ben je er nog?".
@MainActor
struct ReviewView: View {
    let event: EventConfig
    @EnvironmentObject var booth: BoothModel

    private var primary: Color { Color(hex: event.branding.primary) }

    var body: some View {
        GeometryReader { geo in
            let landscape = geo.size.width > geo.size.height
            let layout = landscape ? AnyLayout(HStackLayout(spacing: 40)) : AnyLayout(VStackLayout(spacing: 24))
            layout {
                if let r = booth.result {
                    resultMedia(r)
                        .aspectRatio(r.design.size.width / max(1, r.design.size.height), contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: r.kind == .photo ? 0 : 18))
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                        // Zo groot mogelijk, zodat gasten hun foto goed kunnen bekijken
                        .frame(maxWidth: landscape ? geo.size.width * 0.58 : .infinity,
                               maxHeight: landscape ? .infinity : geo.size.height * (booth.showQR ? 0.5 : 0.66))
                }
                side
                    .frame(maxWidth: landscape ? geo.size.width * 0.36 : .infinity)
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Color.black.ignoresSafeArea())
        .foregroundStyle(.white)
        .contentShape(Rectangle())
        // Elke aanraking (ook op knoppen) stelt "Ben je er nog?" uit
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in booth.touch() })
        .overlay {
            if booth.askPresence { presenceOverlay }
        }
        .animation(.easeInOut(duration: 0.2), value: booth.askPresence)
        .animation(.easeInOut(duration: 0.2), value: booth.showQR)
    }

    /// De print (foto), de bewegende GIF of de boomerang/video in een lus
    @ViewBuilder
    private func resultMedia(_ r: BoothModel.SessionResult) -> some View {
        switch r.kind {
        case .gif where !r.gifFrames.isEmpty:
            AnimatedImageView(frames: r.gifFrames, frameDelay: r.gifFrameDelay)
        case .boomerang, .video:
            if let url = r.mediaURL {
                LoopingVideoView(url: url)
            } else {
                Image(uiImage: r.design).resizable().scaledToFit()
            }
        default:
            Image(uiImage: r.design).resizable().scaledToFit()
        }
    }

    // MARK: Knoppen

    @ViewBuilder
    private var side: some View {
        if let r = booth.result {
            VStack(spacing: 26) {
                Text(r.kind == .photo ? "Wat een plaatje!" : (r.kind == .video ? "Top video!" : "Wat leuk!"))
                    .font(.system(size: 54, weight: .heavy, design: .rounded))

                if booth.showQR, let qr = r.qr {
                    VStack(spacing: 12) {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 280, height: 280)
                            .padding(16)
                            .background(RoundedRectangle(cornerRadius: 18).fill(.white))
                        Text("Scan met je telefoon voor je foto")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                    }
                    .transition(.scale.combined(with: .opacity))
                }

                if r.printAllowed && event.settings.print.guestChooseCopies && booth.printsLeft > 1 && booth.printState != .printing {
                    HStack(spacing: 24) {
                        roundButton("minus") { booth.copies = max(1, booth.copies - 1) }
                        VStack(spacing: 0) {
                            Text("\(booth.copies)")
                                .font(.system(size: 60, weight: .black, design: .rounded))
                            Text(booth.copies == 1 ? "print" : "prints")
                                .font(.system(size: 18, weight: .semibold))
                        }
                        .frame(minWidth: 90)
                        roundButton("plus") { booth.copies = min(booth.printsLeft, booth.copies + 1) }
                    }
                }

                HStack(spacing: 20) {
                    if r.printAllowed {
                        bigButton(title: printTitle, icon: "printer.fill", filled: true,
                                  disabled: booth.printState == .printing || booth.printsLeft == 0) {
                            booth.printTapped()
                        }
                    }
                    if r.qr != nil {
                        bigButton(title: booth.showQR ? "Verberg QR" : "QR", icon: "qrcode", filled: !r.printAllowed, disabled: false) {
                            booth.toggleQR()
                        }
                    }
                }

                if let status = printStatus {
                    Text(status)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
                if event.layout.format == "2x6" && r.printAllowed && booth.printState == .ready {
                    Text("Per print krijg je 2 strips")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.6))
                }

                if r.allowRetake && booth.printedThisSession == 0 && booth.printState != .printing {
                    Button { booth.retake() } label: {
                        Label("Opnieuw", systemImage: "arrow.counterclockwise")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .padding(.horizontal, 30)
                            .padding(.vertical, 14)
                            .background(Capsule().stroke(.white.opacity(0.6), lineWidth: 2))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var printTitle: String {
        switch booth.printState {
        case .printing: return "Printen…"
        case .done: return booth.printsLeft > 0 ? "Nog een print" : "Geprint"
        default: return "Print"
        }
    }

    private var printStatus: String? {
        switch booth.printState {
        case .done(let n): return n == 1 ? "Je foto komt uit de printer" : "Je \(n) prints komen uit de printer"
        case .failed: return "Printen lukt nu even niet. Je foto is wel bewaard; scan de QR-code."
        default: return nil
        }
    }

    private func bigButton(title: String, icon: String, filled: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .frame(minWidth: 190)
                .padding(.vertical, 24)
                .padding(.horizontal, 20)
                .background {
                    if filled {
                        Capsule().fill(primary)
                    } else {
                        Capsule().stroke(.white, lineWidth: 3)
                    }
                }
                .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func roundButton(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 30, weight: .bold))
                .frame(width: 76, height: 76)
                .background(Circle().fill(.white.opacity(0.18)))
        }
        .buttonStyle(.plain)
    }

    // MARK: Ben je er nog?

    private var presenceOverlay: some View {
        ZStack {
            Color.black.opacity(0.65).ignoresSafeArea()
            VStack(spacing: 26) {
                Text("Ben je er nog?")
                    .font(.system(size: 56, weight: .heavy, design: .rounded))
                Text("\(booth.presenceCountdown)")
                    .font(.system(size: 110, weight: .black, design: .rounded))
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(.default, value: booth.presenceCountdown)
                HStack(spacing: 24) {
                    Button { booth.stillHere() } label: {
                        Text("Ja")
                            .font(.system(size: 34, weight: .heavy, design: .rounded))
                            .frame(width: 200)
                            .padding(.vertical, 24)
                            .background(Capsule().fill(primary))
                    }
                    .buttonStyle(.plain)
                    Button { booth.finishSession() } label: {
                        Text("Nee")
                            .font(.system(size: 34, weight: .heavy, design: .rounded))
                            .frame(width: 200)
                            .padding(.vertical, 24)
                            .background(Capsule().stroke(.white, lineWidth: 3))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(50)
            .background(RoundedRectangle(cornerRadius: 32).fill(Color(white: 0.12)))
            .foregroundStyle(.white)
        }
        .transition(.opacity)
    }
}
