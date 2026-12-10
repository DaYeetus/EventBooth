import SwiftUI
import UIKit

/// Pincode-scherm voor het beheer
@MainActor
struct PinView: View {
    let pin: String
    var hint: String? = nil
    let completion: (Bool) -> Void
    @State private var entered = ""
    @State private var wrong = false
    @State private var shake: CGFloat = 0

    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", "⌫"]

    var body: some View {
        VStack(spacing: 26) {
            Text("Pincode beheer")
                .font(.title.bold())
            if let hint {
                Text(hint).font(.headline).foregroundStyle(.orange)
            }
            HStack(spacing: 16) {
                ForEach(0..<max(pin.count, 4), id: \.self) { i in
                    Circle()
                        .fill(wrong ? Color.red : (i < entered.count ? Color.primary : Color.secondary.opacity(0.25)))
                        .frame(width: 18, height: 18)
                }
            }
            .offset(x: shake)
            .animation(.easeOut(duration: 0.15), value: wrong)
            if wrong {
                Text("Onjuiste pincode").font(.headline).foregroundStyle(.red)
                    .transition(.opacity)
            } else {
                Text(" ").font(.headline)
            }

            LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 18), count: 3), spacing: 18) {
                ForEach(keys, id: \.self) { k in
                    if k.isEmpty {
                        Color.clear.frame(width: 96, height: 72)
                    } else {
                        Button {
                            tap(k)
                        } label: {
                            Text(k)
                                .font(.system(size: 32, weight: .semibold, design: .rounded))
                                .frame(width: 96, height: 72)
                                .background(RoundedRectangle(cornerRadius: 16).fill(Color.secondary.opacity(0.12)))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            Button {
                completion(false)
            } label: {
                Label("Sluiten", systemImage: "xmark")
                    .font(.headline)
                    .frame(minWidth: 180)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
        }
        .padding(40)
        .presentationDetents([.large])
        // Alleen sluiten via de knop: per ongeluk naast de toetsen tikken of vegen sluit hem niet meer
        .interactiveDismissDisabled()
    }

    /// Snel schudden en rood knipperen; daarna weer normaal
    private func wrongFeedback() {
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        let steps: [CGFloat] = [-14, 14, -10, 10, -5, 0]
        Task { @MainActor in
            for x in steps {
                withAnimation(.linear(duration: 0.045)) { shake = x }
                try? await Task.sleep(nanoseconds: 45_000_000)
            }
            try? await Task.sleep(nanoseconds: 600_000_000)
            if entered.isEmpty { withAnimation { wrong = false } }
        }
    }

    private func tap(_ k: String) {
        withAnimation { wrong = false }
        if k == "⌫" {
            if !entered.isEmpty { entered.removeLast() }
            return
        }
        entered.append(k)
        if entered.count >= pin.count {
            if entered == pin {
                completion(true)
            } else {
                entered = ""
                wrong = true
                wrongFeedback()
            }
        }
    }
}
