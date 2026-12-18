import SwiftUI

struct ImportReportView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var importer: ImportCenter
    @Environment(\.horizontalSizeClass) private var width

    var body: some View {
        let r = importer.report ?? ImportReport()
        NavigationStack {
            List {
                Section {
                    row("Toegevoegd", r.added.count, "checkmark.circle.fill", .green)
                    if !r.duplicates.isEmpty { row("Dubbel, overgeslagen", r.duplicates.count, "equal.circle.fill", .secondary) }
                    if !r.failed.isEmpty { row("Niet gelukt", r.failed.count, "xmark.circle.fill", .red) }
                }
                if !r.conflicts.isEmpty {
                    Section {
                        ForEach(r.conflicts) { c in
                            let row = width == .compact ? AnyLayout(VStackLayout(alignment: .leading)) : AnyLayout(HStackLayout())
                            row {
                                VStack(alignment: .leading) {
                                    Text(c.title).font(.headline)
                                    if let old = library.song(c.existing) {
                                        Text("Nu \(pages(old.pageCount)), nieuw \(pages(c.pageCount))").font(.subheadline).foregroundStyle(.secondary)
                                    }
                                }
                                if width != .compact { Spacer() }
                                HStack {
                                    Button("Vervang") { library.replace(with: c); resolve(c) }
                                    Button("Bewaar beide") { library.keepBoth(c); resolve(c) }
                                }
                            }
                            .buttonStyle(.bordered)
                        }
                        if r.conflicts.count > 1 {
                            Button("Vervang alle \(r.conflicts.count)") { r.conflicts.forEach { library.replace(with: $0); resolve($0) } }
                        }
                    } header: { Text("Zelfde titel, andere inhoud") } footer: {
                        Text("Deze zijn nog niet toegevoegd. Met Klaar sla je ze over en houd je de oude versie.")
                    }
                }
                names("Setlists toegevoegd", r.setlists)
                names("Setlists bijgewerkt", r.updatedSetlists)
                names("Setlists al gelijk", r.skippedSetlists)
                names("Setlists waarvan geen nummer gevonden is", r.emptySetlists)
                names("Niet gevonden in setlist", r.missing)
                names("Niet gelukt (beschadigd of beveiligd met een wachtwoord)", r.failed)
                names("Geen PDF, overgeslagen", r.unsupported)
                names("Dubbel, overgeslagen", r.duplicates)
                names("Toegevoegd", r.added.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
            }
            .navigationTitle("Import klaar").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Klaar") { r.conflicts.forEach(library.discard); importer.report = nil }
                }
            }
        }
    }

    private func resolve(_ c: ImportConflict) { importer.report?.conflicts.removeAll { $0.id == c.id } }
    private func pages(_ n: Int) -> String { n == 1 ? "1 pagina" : "\(n) pagina's" }
    private func row(_ t: String, _ n: Int, _ icon: String, _ color: Color) -> some View {
        Label { HStack { Text(t); Spacer(); Text("\(n)").monospacedDigit().bold() } } icon: { Image(systemName: icon).foregroundStyle(color) }
    }
    @ViewBuilder private func names(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            Section(title) { ForEach(Array(items.enumerated()), id: \.offset) { Text($0.element) } }
        }
    }
}
