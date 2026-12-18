import SwiftUI

// Hulpjes zodat de app ook op iPadOS 16 werkt (bijv. om nummers over te zetten).

/// Lege-lijstmelding; op iPadOS 17+ is dit gelijk aan Apple's eigen weergave
struct EmptyState<Actions: View>: View {
    var title: String
    var systemImage: String
    var description: String?
    @ViewBuilder var actions: () -> Actions

    init(_ title: String, systemImage: String, description: String? = nil, @ViewBuilder actions: @escaping () -> Actions) {
        self.title = title; self.systemImage = systemImage; self.description = description; self.actions = actions
    }

    var body: some View {
        if #available(iOS 17.0, *) {
            ContentUnavailableView {
                Label(title, systemImage: systemImage)
            } description: {
                if let description { Text(description) }
            } actions: { actions() }
        } else {
            VStack(spacing: 12) {
                Image(systemName: systemImage).font(.system(size: 44)).foregroundStyle(.secondary)
                Text(title).font(.title2.bold())
                if let description { Text(description).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                actions()
            }
            .padding(40)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

extension EmptyState where Actions == EmptyView {
    init(_ title: String, systemImage: String, description: String? = nil) {
        self.init(title, systemImage: systemImage, description: description) { EmptyView() }
    }

    static func search(text: String) -> EmptyState {
        EmptyState("Geen resultaten voor “\(text)”", systemImage: "magnifyingglass", description: "Controleer de spelling of zoek op een ander woord.")
    }
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    /// Knop met tekst en symbool, ook op iPadOS 16
    init(_ title: String, icon: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, systemImage: icon) }
    }
}

extension View {
    /// Ruimte rechts in een lijst voor de letterbalk
    @ViewBuilder func trailingListMargin(_ width: CGFloat) -> some View {
        if #available(iOS 17.0, *) { contentMargins(.trailing, width, for: .scrollContent) }
        else { padding(.trailing, width) }
    }
}
