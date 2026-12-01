import SwiftUI
import UIKit

/// Keuze tussen Foto / GIF / Boomerang / Video (alleen als er meer dan één aan staat)
@MainActor
struct ModePickerView: View {
    let event: EventConfig
    @EnvironmentObject var booth: BoothModel
    @EnvironmentObject var store: EventStore

    var body: some View {
        let modes = event.settings.enabledModes
        let primary = event.buttonColor
        VStack(spacing: 40) {
            Text("Wat wil je maken?")
                .font(.system(size: 60, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.4), radius: 10)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(260), spacing: 28), count: modes.count > 2 ? 2 : modes.count), spacing: 28) {
                ForEach(modes) { mode in
                    Button { booth.choose(mode) } label: {
                        VStack(spacing: 18) {
                            Image(systemName: mode.icon)
                                .font(.system(size: 70, weight: .semibold))
                            Text(mode.title)
                                .font(.system(size: 38, weight: .heavy, design: .rounded))
                            if mode != .photo {
                                Text("via QR-code")
                                    .font(.system(size: 18, weight: .medium))
                                    .opacity(0.8)
                            }
                        }
                        .foregroundStyle(event.buttonTextColor)
                        .frame(width: 260, height: 260)
                        .background(RoundedRectangle(cornerRadius: 36).fill(primary))
                        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
                    }
                    .buttonStyle(.plain)
                }
            }
            Button("Terug") { booth.cancelSession() }
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.85))
                .buttonStyle(.plain)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color(hex: event.settings.start.backgroundColor)
                if let bg = store.image(asset: event.settings.start.backgroundAsset) {
                    Image(uiImage: bg).resizable().scaledToFill()
                }
                Color.black.opacity(0.45)
            }
            .ignoresSafeArea()
        }
    }
}

/// Greenscreen: gast kiest een achtergrond
@MainActor
struct BackgroundPickerView: View {
    let event: EventConfig
    @EnvironmentObject var booth: BoothModel
    @EnvironmentObject var store: EventStore
    @State private var picked: Int?

    var body: some View {
        let items = booth.backgroundChoices
        let cols = items.count <= 4 ? max(1, items.count) : (items.count <= 6 ? 3 : 4)
        VStack(spacing: 32) {
            Text(event.settings.greenscreen?.title ?? "Kies je achtergrond")
                .font(.system(size: 54, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.4), radius: 10)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 22), count: cols), spacing: 22) {
                    ForEach(items.indices, id: \.self) { i in
                        Button {
                            guard picked == nil else { return }
                            picked = i
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 250_000_000)
                                booth.chooseBackground(i)
                                picked = nil
                            }
                        } label: {
                            Image(uiImage: items[i])
                                .resizable()
                                .aspectRatio(3 / 2, contentMode: .fill)
                                .frame(maxWidth: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 22))
                                .overlay(RoundedRectangle(cornerRadius: 22).stroke(picked == i ? event.highlightColor : .white.opacity(0.25), lineWidth: picked == i ? 8 : 2))
                                .scaleEffect(picked == i ? 1.06 : 1)
                                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                                .animation(.easeOut(duration: 0.2), value: picked)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 10)
            }
            .frame(maxHeight: 640)
            Button("Terug") { booth.cancelSession() }
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.85))
                .buttonStyle(.plain)
        }
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color(hex: event.settings.start.backgroundColor)
                if let bg = store.image(asset: event.settings.start.backgroundAsset) {
                    Image(uiImage: bg).resizable().scaledToFill()
                }
                Color.black.opacity(0.55)
            }
            .ignoresSafeArea()
        }
    }
}

/// Gezichtsfilter kiezen
@MainActor
struct FilterPickerView: View {
    let event: EventConfig
    @EnvironmentObject var booth: BoothModel
    @EnvironmentObject var store: EventStore
    @State private var picked: String?

    var body: some View {
        let items = booth.filterChoices
        let cols = items.count <= 4 ? max(1, items.count) : (items.count <= 8 ? 4 : 5)
        VStack(spacing: 28) {
            Text(event.settings.facefilters?.title ?? "Kies je filter")
                .font(.system(size: 54, weight: .heavy, design: .rounded))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .shadow(color: .black.opacity(0.4), radius: 10)
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 20), count: cols), spacing: 20) {
                    ForEach(items) { item in
                        Button {
                            guard picked == nil else { return }
                            picked = item.id
                            Task { @MainActor in
                                try? await Task.sleep(nanoseconds: 250_000_000)
                                booth.chooseFilter(item.id)
                                picked = nil
                            }
                        } label: {
                            VStack(spacing: 8) {
                                Group {
                                    if let t = item.thumb { Image(uiImage: t).resizable().scaledToFit() } else { Color.white.opacity(0.2) }
                                }
                                .aspectRatio(1, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 22))
                                Text(item.name)
                                    .font(.system(size: 22, weight: .bold, design: .rounded))
                                    .foregroundStyle(.white)
                            }
                            .padding(8)
                            .background(RoundedRectangle(cornerRadius: 26).fill(.white.opacity(picked == item.id ? 0.3 : 0.08)))
                            .overlay(RoundedRectangle(cornerRadius: 26).stroke(picked == item.id ? event.highlightColor : .clear, lineWidth: 6))
                            .scaleEffect(picked == item.id ? 1.06 : 1)
                            .animation(.easeOut(duration: 0.2), value: picked)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 10)
            }
            .frame(maxHeight: 700)
            Button("Terug") { booth.cancelSession() }
                .font(.system(size: 24, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.85))
                .buttonStyle(.plain)
        }
        .padding(.vertical, 30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            ZStack {
                Color(hex: event.settings.start.backgroundColor)
                if let bg = store.image(asset: event.settings.start.backgroundAsset) {
                    Image(uiImage: bg).resizable().scaledToFill()
                }
                Color.black.opacity(0.55)
            }
            .ignoresSafeArea()
        }
    }
}

/// Over het camerabeeld tijdens een GIF-, boomerang- of video-opname
@MainActor
struct RecordingOverlay: View {
    let label: String
    let detail: String?
    let seconds: Int?          // alleen bij video: resterende tijd
    let color: Color
    let stop: () -> Void
    @State private var blink = false

    var body: some View {
        VStack {
            HStack(spacing: 14) {
                if seconds != nil {
                    Circle().fill(Color.red).frame(width: 22, height: 22).opacity(blink ? 0.25 : 1)
                }
                Text(label)
                if let detail { Text(detail).monospacedDigit() }
                if let seconds { Text(String(format: "0:%02d", seconds)).monospacedDigit() }
            }
            .font(.system(size: 34, weight: .heavy, design: .rounded))
            .foregroundStyle(.white)
            .padding(.horizontal, 30)
            .padding(.vertical, 14)
            .background(Capsule().fill(Color.black.opacity(0.6)))
            .padding(.top, 40)
            Spacer()
            if seconds != nil {
                Button(action: stop) {
                    Label("Stop", systemImage: "stop.fill")
                        .font(.system(size: 32, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 50)
                        .padding(.vertical, 22)
                        .background(Capsule().fill(color))
                }
                .buttonStyle(.plain)
                .padding(.bottom, 60)
            }
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) { blink = true }
        }
    }
}

/// Speelt GIF-beelden af in een lus
@MainActor
struct AnimatedImageView: UIViewRepresentable {
    let frames: [UIImage]
    let frameDelay: Double

    func makeUIView(context: Context) -> UIImageView {
        let v = UIImageView()
        v.contentMode = .scaleAspectFit
        v.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        v.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        apply(v)
        return v
    }

    func updateUIView(_ v: UIImageView, context: Context) {
        if v.animationImages?.count != frames.count { apply(v) }
    }

    private func apply(_ v: UIImageView) {
        v.animationImages = frames
        v.animationDuration = frameDelay * Double(max(1, frames.count))
        v.animationRepeatCount = 0
        v.image = frames.first
        v.startAnimating()
    }
}
