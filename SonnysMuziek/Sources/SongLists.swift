import SwiftUI

struct SongRow: View {
    @EnvironmentObject private var library: Library
    @AppStorage(Pref.notes) private var notesOn = true
    var song: Song
    var number: Int?
    var snippet: String?
    var showsSetlists = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            if let number {
                Text("\(number)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 28, alignment: .trailing)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(song.title).font(.title3.weight(.medium)).foregroundStyle(.primary)
                if let snippet { Text(snippet).font(.subheadline).foregroundStyle(.secondary).lineLimit(1) }
                if notesOn && !song.note.isEmpty { Text(song.note).font(.subheadline).foregroundStyle(Color.accentColor).lineLimit(1) }
                if showsSetlists {
                    let names = library.setlistNames(for: song.id)
                    if !names.isEmpty {
                        Label(names.joined(separator: ", "), systemImage: "list.number").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .contentShape(Rectangle())
    }
}

/// Vraagt eerst of het echt moet: het nummer gaat ook uit alle setlists
struct DeleteSong: ViewModifier {
    @EnvironmentObject private var library: Library
    var song: Song
    @Binding var asking: Bool

    func body(content: Content) -> some View {
        content.confirmationDialog("“\(song.title)” verwijderen?", isPresented: $asking, titleVisibility: .visible) {
            Button("Verwijder nummer", role: .destructive) { library.delete(song.id) }
        } message: { Text("Het nummer verdwijnt ook uit alle setlists. Dit kan niet ongedaan worden gemaakt.") }
    }
}

/// Acties op een nummer, overal hetzelfde
struct SongActions: ViewModifier {
    @EnvironmentObject private var library: Library
    var song: Song
    @State private var editing = false
    @State private var deleting = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                Menu {
                    ForEach(library.setlists) { s in Button(s.name) { library.append([song.id], to: s.id) } }
                    Button("Nieuwe setlist", icon: "plus") { library.addSetlist("Nieuwe setlist", songIDs: [song.id]) }
                } label: { Label("Toevoegen aan setlist", systemImage: "text.badge.plus") }
                Button("Bewerken", icon: "pencil") { editing = true }
                Button("Verwijder uit app", icon: "trash", role: .destructive) { deleting = true }
            }
            .sheet(isPresented: $editing) { SongEditView(song: song) }
            .modifier(DeleteSong(song: song, asking: $deleting))
    }
}

struct AllSongsView: View {
    @EnvironmentObject private var library: Library
    var startImport: () -> Void

    /// Beginletter voor de letterbalk: É telt als E, cijfers en tekens als #
    static func letter(_ title: String) -> String {
        guard let c = Names.key(title).first?.uppercased(), c.count == 1, ("A"..."Z").contains(c) else { return "#" }
        return c
    }

    var body: some View {
        let songs = library.songs
        let groups = Dictionary(grouping: songs.indices, by: { Self.letter(songs[$0].title) })
        let letters = LetterIndex.all.filter { groups[$0] != nil }
        ScrollViewReader { proxy in
            List {
                ForEach(letters, id: \.self) { l in
                    Section {
                        ForEach(groups[l] ?? [], id: \.self) { i in
                            Button {
                                PlaySession.shared.play(songs.map { SetlistEntry(songID: $0.id) }, at: i, name: nil)
                            } label: { SongRow(song: songs[i], showsSetlists: true) }
                                .modifier(SongActions(song: songs[i]))
                                .modifier(SwipeDelete(song: songs[i]))
                                .id(songs[i].id)
                        }
                    } header: { Text(l).font(.headline).foregroundStyle(Color.accentColor) }
                }
            }
            .listStyle(.plain)
            .trailingListMargin(songs.isEmpty ? 0 : 26)
            .overlay(alignment: .trailing) {
                if !songs.isEmpty {
                    LetterIndex(available: letters) { l in
                        if let first = groups[l]?.first { proxy.scrollTo(songs[first].id, anchor: .top) }
                    }
                }
            }
        }
        .overlay {
            if library.songs.isEmpty {
                EmptyState("Nog geen nummers", systemImage: "music.note",
                           description: "Importeer PDF's, een hele map of een zip. Je kunt ze ook met AirDrop naar dit apparaat sturen.") {
                    Button("Nummers importeren", action: startImport).buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle("Alle nummers")
    }
}

struct SwipeDelete: ViewModifier {
    var song: Song
    @State private var asking = false
    func body(content: Content) -> some View {
        content
            .swipeActions { Button("Verwijder", icon: "trash") { asking = true }.tint(.red) }
            .modifier(DeleteSong(song: song, asking: $asking))
    }
}

/// Letterbalk aan de zijkant: tikken of langs slepen springt naar die letter
struct LetterIndex: View {
    static let all = ["#"] + (65...90).map { String(UnicodeScalar(UInt8($0))) }
    var available: [String]
    var small = false
    var jump: (String) -> Void
    @State private var last: String?

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                ForEach(Self.all, id: \.self) { l in
                    Text(l)
                        .font(.system(size: small ? 10 : 13, weight: .bold))
                        .minimumScaleFactor(0.5).lineLimit(1)
                        .foregroundStyle(available.contains(l) ? Color.accentColor : Color.secondary.opacity(0.5))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { v in
                    let n = Self.all.count
                    let i = min(n - 1, max(0, Int(v.location.y / max(1, g.size.height) * CGFloat(n))))
                    guard Self.all[i] != last else { return }
                    last = Self.all[i]
                    // Lege letter: door naar de eerstvolgende met nummers
                    if let target = Self.all[i...].first(where: available.contains) ?? available.last {
                        jump(target)
                        UISelectionFeedbackGenerator().selectionChanged()
                    }
                }
                .onEnded { _ in last = nil })
        }
        .frame(width: small ? 18 : 26)
        .padding(.vertical, 6)
        .accessibilityElement()
        .accessibilityLabel("Letters")
        .accessibilityIdentifier("letterbalk")
    }
}

/// Zoekresultaten in twee groepen: eerst gevonden in de titel, daarna alleen in de tekst
struct HitSections<Row: View>: View {
    var hits: [SearchHit]
    @ViewBuilder var row: (SearchHit) -> Row

    var body: some View {
        let inTitle = hits.filter { $0.snippet == nil }
        let inText = hits.filter { $0.snippet != nil }
        if !inTitle.isEmpty { Section("In de titel") { ForEach(inTitle) { row($0) } } }
        if !inText.isEmpty { Section("In de tekst") { ForEach(inText) { row($0) } } }
    }
}

struct SearchView: View {
    @EnvironmentObject private var library: Library
    @AppStorage(Pref.notes) private var notesOn = true
    var query: String
    var openSetlist: (UUID) -> Void

    var body: some View {
        let hits = library.search(query, includeNotes: notesOn)
        let lists = library.setlists.filter { Names.key($0.name).contains(Names.key(query)) }
        List {
            if !lists.isEmpty {
                Section("Setlists") {
                    ForEach(lists) { s in
                        Button { openSetlist(s.id) } label: { Label(s.name, systemImage: "list.number") }
                    }
                }
            }
            if !hits.isEmpty {
                HitSections(hits: hits) { hit in
                    Button { PlaySession.shared.play([SetlistEntry(songID: hit.song.id)], at: 0, name: nil) } label: {
                        SongRow(song: hit.song, snippet: hit.snippet, showsSetlists: true)
                    }
                    .modifier(SongActions(song: hit.song))
                }
            }
        }
        .listStyle(.plain)
        .overlay { if hits.isEmpty && lists.isEmpty { EmptyState.search(text: query) } }
        .navigationTitle("Zoeken")
    }
}

struct SetlistView: View {
    @EnvironmentObject private var library: Library
    var id: UUID
    @State private var adding = false

    var body: some View {
        let list = library.setlist(id) ?? Setlist(name: "")
        List {
            ForEach(Array(list.entries.enumerated()), id: \.element.id) { i, entry in
                if let song = library.song(entry.songID) {
                    Button { PlaySession.shared.play(list.entries, at: i, name: list.name) } label: { SongRow(song: song, number: i + 1) }
                        .modifier(SongActions(song: song))
                }
            }
            .onMove { from, to in library.editSetlist(id) { $0.entries.move(fromOffsets: from, toOffset: to) } }
            .onDelete { idx in library.editSetlist(id) { $0.entries.remove(atOffsets: idx) } }
        }
        .listStyle(.plain)
        .overlay {
            if list.entries.isEmpty {
                EmptyState("Lege setlist", systemImage: "list.number",
                           description: "Kies nummers in de volgorde waarin jullie ze spelen.") {
                    Button("Nummers toevoegen") { adding = true }.buttonStyle(.borderedProminent)
                }
            }
        }
        .navigationTitle(list.name)
        .toolbar {
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                if !list.entries.isEmpty { EditButton() }
                Button("Nummers toevoegen", icon: "plus") { adding = true }
                Button { PlaySession.shared.play(list.entries, at: 0, name: list.name) } label: { Label("Spelen", systemImage: "play.fill") }
                    .disabled(list.entries.isEmpty)
            }
        }
        .sheet(isPresented: $adding) { AddSongsView(setlistID: id) }
        .onAppear(perform: openIfNew)
        .onChange(of: library.pendingAdd) { _ in openIfNew() }
    }

    private func openIfNew() {
        guard library.pendingAdd == id else { return }
        library.pendingAdd = nil
        adding = true
    }
}

struct AddSongsView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss
    var setlistID: UUID
    @State private var query = ""
    @State private var picked: [UUID] = []

    var body: some View {
        let present = Set(library.setlist(setlistID)?.entries.map(\.songID) ?? [])
        NavigationStack {
            List(library.search(query, includeNotes: false)) { hit in
                Button {
                    if let i = picked.firstIndex(of: hit.id) { picked.remove(at: i) } else { picked.append(hit.id) }
                } label: {
                    HStack {
                        Group {
                            if let i = picked.firstIndex(of: hit.id) {
                                Text("\(i + 1)").font(.headline).foregroundStyle(.black).frame(width: 30, height: 30).background(Color.accentColor, in: Circle())
                            } else { Image(systemName: "circle").font(.title2).foregroundStyle(.secondary) }
                        }.frame(width: 36)
                        SongRow(song: hit.song, snippet: hit.snippet)
                        if present.contains(hit.id) { Text("Staat er al in").font(.subheadline).foregroundStyle(.secondary) }
                    }
                }
                .accessibilityAddTraits(picked.contains(hit.id) ? .isSelected : [])
            }
            .listStyle(.plain)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Zoek een nummer")
            .autocorrectionDisabled()
            .navigationTitle("Nummers toevoegen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuleer") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(picked.isEmpty ? "Voeg toe" : "Voeg \(picked.count) toe") { library.append(picked, to: setlistID); dismiss() }
                        .disabled(picked.isEmpty)
                }
            }
        }
    }
}

struct SongEditView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var session: PlaySession
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Pref.notes) private var notesOn = true
    @AppStorage(Pref.drawing) private var drawingOn = true
    var song: Song
    @State private var title = ""
    @State private var note = ""
    @State private var hasDrawings = false
    @State private var confirmDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Titel") { TextField("Titel", text: $title) }
                if notesOn {
                    Section("Notitie") {
                        TextField("Bijv. toonsoort, capo of wie er begint", text: $note, axis: .vertical).lineLimit(2...6)
                    }
                }
                if drawingOn && hasDrawings {
                    Section {
                        Button("Wis alle tekeningen", role: .destructive) {
                            library.clearDrawings(song.id); hasDrawings = false; session.reload()
                        }
                    }
                }
                if !session.isActive {
                    Section { Button("Verwijder nummer", role: .destructive) { confirmDelete = true } }
                }
            }
            .navigationTitle("Nummer bewerken")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Annuleer") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Bewaar") { library.update(song.id, title: title, note: note); dismiss() }
                }
            }
            .confirmationDialog("“\(song.title)” verwijderen?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Verwijder nummer", role: .destructive) { dismiss(); library.delete(song.id) }
            } message: { Text("Het nummer verdwijnt ook uit alle setlists. Dit kan niet ongedaan worden gemaakt.") }
        }
        .onAppear { title = song.title; note = song.note; hasDrawings = library.hasDrawings(song.id) }
    }
}
