import SwiftUI

/// Pincode-scherm voor het beheer
@MainActor
struct PinView: View {
    let pin: String
    var hint: String? = nil
    let completion: (Bool) -> Void
    @State private var entered = ""
    @State private var wrong = false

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
                        .fill(i < entered.count ? Color.primary : Color.secondary.opacity(0.25))
                        .frame(width: 18, height: 18)
                }
            }
            .offset(x: wrong ? -10 : 0)
            .animation(.default.repeatCount(3, autoreverses: true).speed(4), value: wrong)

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
            Button("Annuleren") { completion(false) }
        }
        .padding(40)
        .presentationDetents([.large])
    }

    private func tap(_ k: String) {
        wrong = false
        if k == "⌫" {
            if !entered.isEmpty { entered.removeLast() }
            return
        }
        entered.append(k)
        if entered.count >= pin.count {
            if entered == pin {
                completion(true)
            } else {
                wrong = true
                entered = ""
            }
        }
    }
}
