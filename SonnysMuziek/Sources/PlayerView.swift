import SwiftUI

/// Speelscherm: tekst met grote knoppen. Na een paar seconden zonder aanraking, of na een tik in het
/// midden, vult de tekst het hele scherm.
struct PlayerView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var session: PlaySession
    @AppStorage(Pref.notes) private var notesOn = true
    @AppStorage(Pref.drawing) private var drawingOn = true
    @Environment(\.horizontalSizeClass) private var width
    @AppStorage(Pref.tvLine) private var tvLine = true
    @AppStorage(Pref.hideAfter) private var hideAfter = 5.0
    @State private var bars = true
    @State private var taps = 0
    @State private var titleFlash = false
    @State private var searching = false
    @State private var showList = false
    @State private var browsing = false
    @State private var editing = false

    private var compact: Bool { width == .compact }
    private var song: Song? { session.currentSongID.flatMap(library.song) }

    var body: some View {
        VStack(spacing: 0) {
            if bars {
                topBar
                if notesOn, let note = song?.note, !note.isEmpty {
                    Text(note).font(.headline).foregroundStyle(.black).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20).padding(.vertical, 8)
                        .background(Color.accentColor)
                }
            }
            text
                .ignoresSafeArea(edges: bars ? [] : (UIDevice.current.userInterfaceIdiom == .phone ? .bottom : .all))
            if bars { bottomBar }
        }
        .background(Color.black.ignoresSafeArea())
        .ignoresSafeArea(.keyboard)      // toetsenbord mag de tekst (en dus de tv) niet verschuiven
        .statusBarHidden(!bars)
        .persistentSystemOverlays(bars ? .automatic : .hidden)
        .overlay(alignment: .top) { flash }
        .task(id: idleKey) {
            guard bars, !idleKey.busy, hideAfter > 0 else { return }
            try? await Task.sleep(for: .seconds(hideAfter))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.25)) { bars = false } }
        }
        // Balken weg en toch een ander nummer: even de titel laten zien
        .task(id: session.currentSongID) {
            guard !bars else { return }
            withAnimation { titleFlash = true }
            try? await Task.sleep(for: .seconds(1.5))
            withAnimation { titleFlash = false }
        }
        .sheet(isPresented: $searching) { QuickSearchView() }
        .sheet(isPresented: $editing) { if let song { SongEditView(song: song) } }
    }

    /// Elke verandering hierin laat het aftellen opnieuw beginnen
    private struct IdleKey: Equatable { var bars, busy: Bool; var taps, touches: Int; var song: UUID? }
    private var idleKey: IdleKey {
        IdleKey(bars: bars, busy: session.drawingMode || searching || showList || browsing || editing || session.loadFailed || UIAccessibility.isVoiceOverRunning,
                taps: taps, touches: session.touches, song: session.currentSongID)
    }

    @ViewBuilder private var flash: some View {
        if titleFlash && !bars {
            Text(song?.title ?? "").font(.headline).foregroundStyle(.white).lineLimit(1)
                .padding(.horizontal, 18).padding(.vertical, 10)
                .background(.black.opacity(0.8), in: Capsule())
                .padding(.top, 10).allowsHitTesting(false).transition(.opacity)
        }
    }

    private func scroll(_ direction: Int) { taps += 1; session.scroll.send(direction) }

    private var text: some View {
        ZStack {
            Color.black
            if let doc = session.document {
                SongScroller(document: doc, showsDrawings: drawingOn, drawing: session.drawingMode && drawingOn, tvAspect: session.tvAspect) {
                    // Beeldvullend is uitgezet: de balken blijven altijd staan
                }
                .id(ObjectIdentifier(doc))
                .transition(.push(from: session.forward ? .trailing : .leading))
            } else if session.loadFailed {
                ContentUnavailableView("Dit nummer kan niet worden geopend", systemImage: "exclamationmark.triangle",
                                       description: Text("Importeer de PDF opnieuw of ga door naar het volgende nummer."))
            }
        }
        .animation(.easeOut(duration: 0.18), value: session.document.map(ObjectIdentifier.init))
        .clipped()
        .overlay(alignment: .top) { tvEdge }
    }

    /// Dun lijntje: tot hier is de tekst op de tv te zien
    @ViewBuilder private var tvEdge: some View {
        if tvLine, let aspect = session.tvAspect {
            GeometryReader { g in
                let y = aspect * g.size.width
                if y < g.size.height - 4 {
                    HStack(spacing: 6) {
                        Rectangle().frame(height: 2)
                        Label("tv", systemImage: "tv").font(.caption.bold()).fixedSize()
                    }
                    .foregroundStyle(Color.orange)
                    .padding(.trailing, 8)
                    .offset(y: y - 8)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var topBar: some View {
        HStack(spacing: 6) {
            icon("xmark", "Sluiten") { session.close() }
            VStack(alignment: .leading, spacing: 1) {
                Text(song?.title ?? "").font(compact ? .headline : .title2.bold()).lineLimit(1).accessibilityIdentifier("huidigNummer")
                Text(subtitle).font(compact ? .caption : .subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.leading, compact ? 0 : 6)
            Spacer(minLength: 8)
            if session.tvAspect != nil {
                Image(systemName: "tv.fill").foregroundStyle(.green).frame(width: compact ? 24 : 40).accessibilityLabel("Tv aangesloten")
            }
            icon("magnifyingglass", "Nummer zoeken") { searching = true }
            if session.entries.count > 1 {
                icon("list.number", "Alle nummers in deze lijst") { showList = true }
                    .popover(isPresented: $showList) { JumpList(close: { showList = false }) }
            }
            if compact && session.drawingMode {
                icon("checkmark.circle.fill", "Klaar met tekenen", active: true) { session.drawingMode = false }
            } else if compact && (notesOn || drawingOn) {
                Menu {
                    if notesOn { Button("Notitie en titel bewerken", systemImage: "note.text") { editing = true } }
                    if drawingOn { Button("Tekenen", systemImage: "pencil.tip.crop.circle") { session.drawingMode = true } }
                } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 48).foregroundStyle(.white) }
                .accessibilityLabel("Meer")
            }
            if notesOn && !compact { icon("note.text", "Notitie en titel bewerken") { editing = true } }
            if drawingOn && !compact {
                icon(session.drawingMode ? "pencil.tip.crop.circle.fill" : "pencil.tip.crop.circle", session.drawingMode ? "Klaar met tekenen" : "Tekenen",
                     active: session.drawingMode) { session.drawingMode.toggle() }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }

    private var subtitle: String {
        if session.detour != nil { return "Tussendoor" }
        let place = session.entries.count > 1 ? "\(session.index + 1) van \(session.entries.count)" : nil
        // Op de iPhone is er onderin geen plek voor de titel van het volgende nummer
        if compact, let next = session.nextID { return (place.map { $0 + " · " } ?? "") + "hierna: " + title(next) }
        return [session.listName, place].compactMap { $0 }.joined(separator: " · ")
    }

    private func icon(_ name: String, _ label: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name).font(.title2).frame(width: compact ? 44 : 52, height: 48)
                .foregroundStyle(active ? Color.accentColor : .white).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    /// Smalle balk: links het bladervenster, rechts klein vorige/volgende. Scrollen gaat met vegen.
    private var bottomBar: some View {
        HStack(spacing: 8) {
            small(large: true, action: { browsing = true }) {
                Label("Nummers", systemImage: "music.note.list").labelStyle(.titleAndIcon).font(.title3.weight(.semibold))
            }
            .popover(isPresented: $browsing, arrowEdge: .bottom) { BrowsePanel(close: { browsing = false }) }
            Spacer(minLength: 8)
            if session.detour != nil {
                small(action: { session.go(to: session.index) }) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.uturn.backward")
                        Text("Terug naar " + (session.listSongID.flatMap(library.song)?.title ?? "de lijst")).lineLimit(1)
                    }
                }
            } else {
                small(disabled: session.previousID == nil, action: session.previous) {
                    HStack(spacing: 6) { Image(systemName: "chevron.left"); if !compact { Text(title(session.previousID)).lineLimit(1) } }
                }
                .accessibilityLabel("Vorig nummer")
                small(disabled: session.nextID == nil, action: session.next) {
                    HStack(spacing: 6) { if !compact { Text(title(session.nextID)).lineLimit(1) }; Image(systemName: "chevron.right") }
                }
                .accessibilityLabel("Volgend nummer")
            }
        }
        .font(.callout.weight(.semibold))
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    private func title(_ id: UUID?) -> String { id.flatMap(library.song)?.title ?? "" }

    private func small(large: Bool = false, disabled: Bool = false, action: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: action) {
            label().padding(.horizontal, large ? 22 : 14)
                .frame(minHeight: large ? 54 : 40)
                .frame(maxWidth: compact ? nil : 260)
                .background(Color.white.opacity(0.13), in: Capsule())
                .foregroundStyle(.white)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled).opacity(disabled ? 0.35 : 1)
    }

}

/// Springen naar een ander nummer in de setlist
private struct JumpList: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var session: PlaySession
    var close: () -> Void

    var body: some View {
        ScrollViewReader { proxy in
            List(Array(session.entries.enumerated()), id: \.element.id) { i, entry in
                if let song = library.song(entry.songID) {
                    Button { session.go(to: i); close() } label: { SongRow(song: song, number: i + 1) }
                        .listRowBackground(i == session.index ? Color.accentColor.opacity(0.25) : Color.clear)
                        .id(i)
                }
            }
            .listStyle(.plain)
            .onAppear { proxy.scrollTo(session.index, anchor: .center) }
        }
        .frame(idealWidth: 420, idealHeight: 700)
    }
}

/// Zoeken tijdens het spelen; de plek in de setlist blijft staan
private struct QuickSearchView: View {
    @EnvironmentObject private var library: Library
    @EnvironmentObject private var session: PlaySession
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Pref.notes) private var notesOn = true
    @State private var query = ""
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                HitSections(hits: library.search(query, includeNotes: notesOn)) { hit in
                    Button { session.playDetour(hit.id); dismiss() } label: { SongRow(song: hit.song, snippet: hit.snippet, showsSetlists: true) }
                }
            }
            .listStyle(.plain)
            .safeAreaInset(edge: .top) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Zoek in alle nummers", text: $query).focused($focused).autocorrectionDisabled().submitLabel(.search)
                    if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }.foregroundStyle(.secondary).accessibilityLabel("Wis") }
                }
                .font(.title3).padding(12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal)
            }
            .navigationTitle("Nummer zoeken").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Sluit") { dismiss() } } }
        }
        .onAppear { focused = true }
    }
}
