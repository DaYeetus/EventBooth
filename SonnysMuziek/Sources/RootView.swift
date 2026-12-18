import SwiftUI
import UniformTypeIdentifiers

enum SidebarItem: Hashable {
    case all
    case setlist(UUID)
}

struct RootView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var session: PlaySession
    @EnvironmentObject private var importer: ImportCenter
    @Environment(\.horizontalSizeClass) private var width
    @Environment(\.scenePhase) private var scenePhase

    /// Op de iPhone begin je in het overzicht, op de iPad staat "Alle nummers" er meteen naast
    @State private var selection: SidebarItem? = UIDevice.current.userInterfaceIdiom == .phone ? nil : .all
    @State private var query = ""
    @State private var columns = NavigationSplitViewVisibility.all
    @State private var showImporter = false
    /// iPadOS 16 kan in één keuzescherm geen mappen én bestanden kiezen, daarom twee manieren
    @State private var importingFolder = false
    @State private var showSettings = false

    private static let fileTypes: [UTType] = [.pdf, .zip] + [UTType(filenameExtension: "stl")].compactMap { $0 }
    private func startImport(folder: Bool) { importingFolder = folder; showImporter = true }

    var body: some View {
        ZStack {
            NavigationSplitView(columnVisibility: $columns) {
                SidebarView(width: width, selection: $selection, query: $query, showSettings: $showSettings, startImport: startImport(folder:))
                    .navigationSplitViewColumnWidth(min: 270, ideal: 310, max: 360)
            } detail: {
                NavigationStack { detail }
            }
            .navigationSplitViewStyle(.balanced)
            .searchable(text: $query, placement: .sidebar, prompt: "Zoek in alle nummers")
            .autocorrectionDisabled()
            .accessibilityHidden(session.isActive)

            // Als laag erbovenop in plaats van een apart scherm: de tv-koppeling moet zichtbaar blijven
            if session.isActive {
                PlayerView().transition(.opacity).zIndex(1)
            }
            if importer.busy { ImportProgress(progress: importer.progress).zIndex(2) }
        }
        .background(TVRegistrar().allowsHitTesting(false))
        .animation(.easeOut(duration: 0.2), value: session.isActive)
        .fileImporter(isPresented: $showImporter, allowedContentTypes: importingFolder ? [.folder] : Self.fileTypes, allowsMultipleSelection: !importingFolder) { result in
            if case .success(let urls) = result { importer.enqueue(urls) }
        }
        .sheet(isPresented: Binding(get: { importer.report != nil }, set: { if !$0 { finishReport() } })) {
            ImportReportView().interactiveDismissDisabled(!(importer.report?.conflicts.isEmpty ?? true))
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .alert("Let op", isPresented: Binding(get: { library.saveError != nil }, set: { if !$0 { library.saveError = nil } })) {
            Button("Oké") {}
        } message: { Text(library.saveError ?? "") }
        .onAppear { importer.scanDropFolder() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { importer.scanDropFolder() }
        }
        #if DEBUG
        .overlay(alignment: .bottomTrailing) { if Demo.showsTV { DemoTV() } }
        #endif
    }

    private func finishReport() {
        importer.report?.conflicts.forEach(library.discard)
        importer.report = nil
    }

    @ViewBuilder private var detail: some View {
        if !query.trimmingCharacters(in: .whitespaces).isEmpty {
            SearchView(query: query, openSetlist: { selection = .setlist($0); query = "" })
        } else {
            switch selection {
            case .setlist(let id) where library.setlist(id) != nil: SetlistView(id: id)
            default: AllSongsView(startImport: startImport(folder:))
            }
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject private var library: Library
    /// Van het hele venster; de zijbalk zelf is ook op de iPad altijd smal
    var width: UserInterfaceSizeClass?
    @Binding var selection: SidebarItem?
    @Binding var query: String
    @Binding var showSettings: Bool
    var startImport: (_ folder: Bool) -> Void

    @State private var naming = false
    @State private var renaming: UUID?
    @State private var name = ""
    @State private var deleting: Setlist?

    var body: some View {
        Group {
            // Op de iPhone is er geen tweede kolom, dus daar komen de zoekresultaten hier
            if width == .compact && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                SearchView(query: query, openSetlist: { query = ""; selection = .setlist($0) })
            } else { list }
        }
        .navigationTitle(width == .compact ? "Overzicht" : "")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Image("Logo").resizable().scaledToFit().frame(width: 130).accessibilityLabel("Sonny's Inc.")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Instellingen", icon: "gearshape") { showSettings = true }
            }
        }
    }

    private var list: some View {
        List(selection: $selection) {
            Section {
                Label("Alle nummers", systemImage: "music.note.list")
                    .badge(library.songs.count)
                    .tag(SidebarItem.all)
            }
            Section {
                ForEach(library.setlists) { s in
                    Text(s.name).badge(s.entries.count)
                        .tag(SidebarItem.setlist(s.id))
                        .swipeActions { Button("Verwijder", role: .destructive) { deleting = s }.tint(.red) }
                        .contextMenu {
                            Button("Naam wijzigen", icon: "pencil") { name = s.name; renaming = s.id; naming = true }
                            Button("Dupliceren", icon: "plus.square.on.square") { library.duplicateSetlist(s.id) }
                            Button("Verwijderen", icon: "trash", role: .destructive) { deleting = s }
                        }
                }
                Button("Nieuwe setlist", icon: "plus") { name = ""; renaming = nil; naming = true }
            } header: { Text("Setlists") }
        }
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 14) {
                ImportMenu(startImport: startImport) {
                    Label("Nummers importeren", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                Image("Expressive").resizable().scaledToFit().frame(maxWidth: 170)
                    .accessibilityLabel("Gemaakt door Expressive Audio Rental")
            }
            .padding()
        }
        .alert(renaming == nil ? "Nieuwe setlist" : "Naam wijzigen", isPresented: $naming) {
            TextField("Naam", text: $name)
            Button("Annuleer", role: .cancel) {}
            Button(renaming == nil ? "Maak aan" : "Bewaar") {
                if let id = renaming {
                    let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !n.isEmpty { library.editSetlist(id) { $0.name = n } }
                } else { selection = .setlist(library.addSetlist(name)) }
            }
        }
        .confirmationDialog("Setlist “\(deleting?.name ?? "")” verwijderen?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            Button("Verwijder setlist", role: .destructive) {
                if let d = deleting {
                    if selection == .setlist(d.id) { selection = .all }
                    library.deleteSetlist(d.id)
                }
            }
        } message: { Text("De nummers zelf blijven bewaard.") }
    }
}

struct ImportProgress: View {
    var progress: (done: Int, total: Int)
    var body: some View {
        VStack(spacing: 14) {
            if progress.total > 0 {
                ProgressView(value: Double(progress.done), total: Double(progress.total)).frame(width: 240)
                Text("\(progress.done) van \(progress.total) bestanden").monospacedDigit()
            } else {
                ProgressView()
                Text("Bestanden lezen…")
            }
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.45))
        .ignoresSafeArea()
    }
}

/// Keuze tussen losse bestanden (PDF, zip, setlist) of een hele map
struct ImportMenu<L: View>: View {
    var startImport: (_ folder: Bool) -> Void
    @ViewBuilder var label: () -> L
    var body: some View {
        Menu {
            Button("Bestanden (PDF of zip)", icon: "doc.on.doc") { startImport(false) }
            Button("Hele map", icon: "folder") { startImport(true) }
        } label: { label() }
    }
}
