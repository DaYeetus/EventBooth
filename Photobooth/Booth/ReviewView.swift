import SwiftUI

/// Resultaatscherm: de strip met de knoppen Print en QR (en eventueel Opnieuw).
/// Blijft staan zolang er iemand het scherm aanraakt; daarna "Ben je er nog?".
@MainActor
struct ReviewView: View {
    @State private var confirmDelete = false
    let event: EventConfig
    @EnvironmentObject var booth: BoothModel

    private var primary: Color { event.buttonColor }
    private var buttonText: Color { event.buttonTextColor }
    private var textColor: Color { event.screenTextColor }

    var body: some View {
        GeometryReader { geo in
            let pad: CGFloat = 16
            let W = geo.size.width - 2 * pad, H = geo.size.height - 2 * pad
            let aspect = booth.result.map { $0.design.size.width / max(1, $0.design.size.height) } ?? 0.67
            // Foto in het midden over de volle hoogte; links en rechts evenveel ruimte,
            // rechts komen de knoppen (en QR). Is die ruimte te smal, dan de foto iets kleiner.
            let minSide: CGFloat = 240, gap: CGFloat = 20
            let photoW = min(H * aspect, W - 2 * (minSide + gap))
            let sideW = (W - photoW) / 2 - gap
            if photoW >= W * 0.3 {
                HStack(spacing: gap) {
                    Color.clear.frame(width: sideW)
                    photo
                        .frame(width: photoW, height: min(H, photoW / max(aspect, 0.01)))
                    side(qrInside: true, compact: sideW < 360)
                        .frame(width: sideW)
                }
                .padding(pad)
                .frame(width: geo.size.width, height: geo.size.height)
            } else {
                // Brede foto (bijv. 4x6 op een staande iPad): foto zo groot mogelijk, knoppen eronder
                VStack(spacing: 14) {
                    HStack(spacing: 20) {
                        photo
                        if booth.showQR, let r = booth.result, r.qr != nil {
                            qrCard(r, size: min(240, W * 0.28))
                                .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: H * 0.8)
                    side(qrInside: false, compact: true)
                }
                .padding(pad)
                .frame(width: geo.size.width, height: geo.size.height)
            }
        }
        .background(event.screenBackground.ignoresSafeArea())
        .foregroundStyle(textColor)
        .contentShape(Rectangle())
        // Elke aanraking (ook op knoppen) stelt "Ben je er nog?" uit
        .simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in booth.touch() })
        .overlay {
            if booth.askPresence { presenceOverlay }
        }
        .animation(.easeInOut(duration: 0.2), value: booth.askPresence)
        .animation(.easeInOut(duration: 0.2), value: booth.showQR)
        .alert("Foto verwijderen?", isPresented: $confirmDelete) {
            Button("Verwijderen", role: .destructive) { booth.deleteSession() }
            Button("Annuleren", role: .cancel) { booth.touch() }
        } message: {
            Text("Je foto wordt dan niet online bewaard en de QR-code werkt niet meer. Een print die je al hebt, blijft gewoon van jou.")
        }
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

    /// De foto/GIF/video zelf, zo groot als past
    @ViewBuilder
    private var photo: some View {
        if let r = booth.result {
            resultMedia(r)
                .aspectRatio(r.design.size.width / max(1, r.design.size.height), contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: r.kind == .photo ? 0 : 18))
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
        }
    }

    private func qrCard(_ r: BoothModel.SessionResult, size: CGFloat) -> some View {
        VStack(spacing: 12) {
            if let qr = r.qr {
                Image(uiImage: qr)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: size, height: size)
                    .padding(14)
                    .background(RoundedRectangle(cornerRadius: 18).fill(.white))
            }
            Text("Scan met je telefoon\nvoor je foto")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
        }
    }

    // MARK: Knoppen

    @ViewBuilder
    private func side(qrInside: Bool, compact: Bool) -> some View {
        if let r = booth.result {
          VStack(spacing: 0) {
            if qrInside { Spacer(minLength: 0) }
            VStack(spacing: compact ? 16 : 24) {
                Text(r.kind == .photo ? "Wat een plaatje!" : (r.kind == .video ? "Top video!" : "Wat leuk!"))
                    .font(.system(size: compact ? 38 : 50, weight: .heavy, design: .rounded))
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.6)

                if qrInside, booth.showQR, r.qr != nil {
                    qrCard(r, size: compact ? 190 : 250)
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

                // In de zijkolom onder elkaar, onder de foto naast elkaar
                (qrInside ? AnyLayout(VStackLayout(spacing: 16)) : AnyLayout(HStackLayout(spacing: 20))) {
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
                        .foregroundStyle(textColor.opacity(0.85))
                        .multilineTextAlignment(.center)
                }
                if event.layout.format == "2x6" && r.printAllowed && booth.printState == .ready {
                    Text("Per print krijg je 2 strips")
                        .font(.system(size: 18))
                        .foregroundStyle(textColor.opacity(0.6))
                }

                // Zijkolom: Opnieuw en Verwijderen onder elkaar, Klaar onderaan de kolom.
                // Onder de foto: alles naast elkaar.
                (qrInside ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 16))) {
                    if r.allowRetake && booth.printedThisSession == 0 && booth.printState != .printing {
                        smallButton("Opnieuw", icon: "arrow.counterclockwise", strength: 0.6) { booth.retake() }
                    }
                    smallButton("Verwijderen", icon: "trash", strength: 0.45) { confirmDelete = true }
                    if !qrInside { klaarButton }
                }
            }
            if qrInside {
                Spacer(minLength: 0)
                klaarButton.padding(.bottom, compact ? 20 : 34)
            }
          }
          .frame(maxHeight: qrInside ? .infinity : nil)
        }
    }

    /// Direct terug naar het startscherm
    private var klaarButton: some View {
        Button { booth.finishSession() } label: {
            Label("Klaar", systemImage: "checkmark")
                .font(.system(size: 24, weight: .bold, design: .rounded))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 44)
                .padding(.vertical, 16)
                .background(Capsule().stroke(textColor.opacity(0.75), lineWidth: 2))
        }
        .buttonStyle(.plain)
    }

    private func smallButton(_ title: String, icon: String, strength: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 19, weight: .semibold, design: .rounded))
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 22)
                .padding(.vertical, 11)
                .background(Capsule().stroke(textColor.opacity(strength), lineWidth: 1.5))
                .opacity(0.9)
        }
        .buttonStyle(.plain)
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
                        Capsule().stroke(textColor, lineWidth: 3)
                    }
                }
                .foregroundStyle(filled ? buttonText : textColor)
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
                .background(Circle().fill(textColor.opacity(0.18)))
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
                            .foregroundStyle(buttonText)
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
