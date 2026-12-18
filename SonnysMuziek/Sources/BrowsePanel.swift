import SwiftUI

/// Klein venster tijdens het spelen: andere setlist kiezen, door alle nummers bladeren of zoeken.
struct BrowsePanel: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var session: PlaySession
    @AppStorage(Pref.notes) private var notesOn = true
    var close: () -> Void

    private enum Tab: Hashable { case setlists, all }
    @State private var tab = Tab.all
    @State private var query = ""
    /// Geopende setlist; nil = overzicht van alle setlists
    @State private var openList: UUID?

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Zoek in alle nummers", text: $query).autocorrectionDisabled().submitLabel(.search)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary).accessibilityLabel("Wis")
                }
            }
            .padding(10)
            .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))

            if query.trimmingCharacters(in: .whitespaces).isEmpty {
                Picker("Weergave", selection: $tab) {
                    Text("Setlists").tag(Tab.setlists)
                    Text("Alle nummers").tag(Tab.all)
                }
                .pickerStyle(.segmented)
                switch tab {
                case .setlists: setlists
                case .all: allSongs
                }
            } else {
                List {
                    HitSections(hits: library.search(query, includeNotes: notesOn)) { hit in
                        Button { pick(hit.id) } label: { row(hit.song, snippet: hit.snippet) }
                    }
                }
                .listStyle(.plain)
                .overlay { if library.search(query, includeNotes: notesOn).isEmpty { ContentUnavailableView.search(text: query) } }
            }
        }
        .padding([.horizontal, .top], 12)
        .frame(minWidth: 340, idealWidth: 380, minHeight: 420, idealHeight: 620)
        .presentationDetents([.medium, .large])
        .preferredColorScheme(.dark)
        .onAppear {
            // Speelt er een setlist, dan meteen de nummers daarvan
            if let name = session.listName, let list = library.setlists.first(where: { $0.name == name }) {
                tab = .setlists; openList = list.id
            } else { tab = .all }
        }
    }

    @ViewBuilder private var setlists: some View {
        if let id = openList, let list = library.setlist(id) {
            VStack(spacing: 6) {
                HStack {
                    Button { openList = nil } label: { Label("Setlists", systemImage: "chevron.left").font(.body.weight(.semibold)) }
                    Spacer()
                    Text(list.name).font(.headline).lineLimit(1)
                }
                .padding(.horizontal, 4)
                List(Array(list.entries.enumerated()), id: \.element.id) { i, entry in
                    if let song = library.song(entry.songID) {
                        let now = session.listName == list.name && session.detour == nil && session.index == i
                        Button {
                            if session.listName == list.name && session.entries == list.entries { session.go(to: i) }
                            else { session.play(list.entries, at: i, name: list.name) }
                            close()
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(i + 1)").monospacedDigit().foregroundStyle(.secondary).frame(minWidth: 24, alignment: .trailing)
                                Text(song.title).font(.body.weight(now ? .bold : .regular))
                                Spacer(minLength: 0)
                                if now { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor) }
                            }
                            .contentShape(Rectangle())
                        }
                        .listRowBackground(now ? Color.accentColor.opacity(0.2) : Color.clear)
                    }
                }
                .listStyle(.plain)
                .overlay { if list.entries.isEmpty { ContentUnavailableView("Lege setlist", systemImage: "list.number") } }
            }
        } else {
            List(library.setlists) { s in
                Button { openList = s.id } label: {
                    HStack {
                        Text(s.name).font(.headline)
                        Spacer()
                        if session.listName == s.name { Image(systemName: "play.fill").foregroundStyle(Color.accentColor).accessibilityLabel("Speelt nu") }
                        Text("\(s.entries.count)").monospacedDigit().foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
            }
            .listStyle(.plain)
            .overlay { if library.setlists.isEmpty { ContentUnavailableView("Nog geen setlists", systemImage: "list.number") } }
        }
    }

    private var allSongs: some View {
        let songs = library.songs
        let groups = Dictionary(grouping: songs, by: { AllSongsView.letter($0.title) })
        let letters = LetterIndex.all.filter { groups[$0] != nil }
        return ScrollViewReader { proxy in
            List {
                ForEach(letters, id: \.self) { l in
                    Section {
                        ForEach(groups[l] ?? []) { song in
                            Button { pick(song.id) } label: { row(song) }.id(song.id)
                        }
                    } header: { Text(l).font(.subheadline.bold()).foregroundStyle(Color.accentColor) }
                }
            }
            .listStyle(.plain)
            .contentMargins(.trailing, 20, for: .scrollContent)
            .overlay(alignment: .trailing) {
                LetterIndex(available: letters, small: true) { l in
                    if let first = groups[l]?.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
            .onAppear { if let id = session.currentSongID { proxy.scrollTo(id, anchor: .center) } }
        }
    }

    private func row(_ song: Song, snippet: String? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.body.weight(song.id == session.currentSongID ? .bold : .regular))
                if let snippet { Text(snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
            if song.id == session.currentSongID { Image(systemName: "speaker.wave.2.fill").foregroundStyle(Color.accentColor) }
        }
        .contentShape(Rectangle())
    }

    /// In een setlist: tussendoor spelen, de plek in de lijst blijft. Anders: door alle nummers bladeren.
    private func pick(_ id: UUID) {
        if session.listName != nil {
            session.playDetour(id)
        } else if let i = library.songs.firstIndex(where: { $0.id == id }) {
            session.play(library.songs.map { SetlistEntry(songID: $0.id) }, at: i, name: nil)
        }
        close()
    }
}
