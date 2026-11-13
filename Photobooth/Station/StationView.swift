import SwiftUI

// MARK: - Gegevens

struct StationSettings: Codable, Equatable {
    var qr: Bool
    var print: Bool
    var copies: Int
    var maxPerPhoto: Int
}

struct StationSession: Codable, Identifiable, Equatable {
    let id: Int
    let token: String
    let takenAt: String
    let kind: String
    var printCount: Int
    let thumb: String
    let image: String
    let printable: Bool
    let shareUrl: String
}

struct StationResponse: Codable {
    let station: StationSettings
    let printEnabled: Bool
    let maxPrintsEvent: Int
    let totalPrints: Int
    let sessions: [StationSession]
}

/// Deelstation: haalt elke paar seconden de foto's van het event op.
@MainActor
final class StationModel: ObservableObject {
    @Published var data: StationResponse?
    @Published var error: String?
    private var task: Task<Void, Never>?

    func start(settings: AppSettings, eventId: Int) {
        task?.cancel()
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                await self?.load(settings: settings, eventId: eventId)
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }

    func stop() { task?.cancel(); task = nil }

    func load(settings: AppSettings, eventId: Int) async {
        guard let api = APIClient(settings: settings) else { error = "Geen verbinding met de website ingesteld."; return }
        do {
            let r = try await api.station(eventId: eventId)
            if r.sessions != data?.sessions || r.totalPrints != data?.totalPrints || r.station != data?.station { data = r }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

// MARK: - Overzicht

/// Losse iPad waarop gasten hun foto's terugzoeken, downloaden (QR) en/of printen.
@MainActor
struct StationView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @StateObject private var model = StationModel()
    @State private var selected: StationSession?
    @State private var showPin = false
    @State private var pinOK = false
    @State private var showAdmin = false

    var body: some View {
        ZStack {
            (store.current?.screenBackground ?? .black).ignoresSafeArea()
            if let ev = store.current {
                content(ev)
            } else {
                VStack(spacing: 16) {
                    Text("Deelstation").font(.system(size: 44, weight: .heavy, design: .rounded))
                    Text("Nog geen event gekozen. Houd linksboven 1,5 seconde ingedrukt voor het beheer.")
                        .multilineTextAlignment(.center).opacity(0.8)
                }
                .foregroundStyle(.white).padding(40)
            }
            HStack {
                AdminHotCorner { openAdmin() }
                Spacer()
                AdminHotCorner { openAdmin() }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
        }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .onAppear { restart() }
        .onChange(of: store.current?.id) { _, _ in restart() }
        .onDisappear { model.stop() }
        .sheet(isPresented: $showPin, onDismiss: { if pinOK { showAdmin = true } }) {
            PinView(pin: settings.adminPin) { ok in pinOK = ok; showPin = false }
        }
        .fullScreenCover(isPresented: $showAdmin, onDismiss: { restart() }) { AdminView() }
    }

    private func restart() {
        selected = nil
        if let id = store.current?.id { model.start(settings: settings, eventId: id) } else { model.stop() }
    }

    private func openAdmin() {
        pinOK = false
        selected = nil
        showPin = true
    }

    @ViewBuilder
    private func content(_ ev: EventConfig) -> some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text(ev.name).font(.system(size: 40, weight: .heavy, design: .rounded))
                Text(hint).font(.system(size: 20, weight: .medium, design: .rounded)).opacity(0.8)
            }
            .foregroundStyle(ev.screenTextColor)
            .multilineTextAlignment(.center)
            .padding(.top, 30)

            if let sessions = model.data?.sessions, !sessions.isEmpty {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 18)], spacing: 18) {
                        ForEach(sessions) { s in
                            Button { selected = s } label: {
                                AsyncImage(url: URL(string: s.thumb)) { img in
                                    img.resizable().scaledToFit()
                                } placeholder: {
                                    RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08))
                                        .aspectRatio(0.5, contentMode: .fit)
                                        .overlay(ProgressView().tint(.white))
                                }
                                .frame(maxHeight: 340)
                                .shadow(color: .black.opacity(0.4), radius: 8, y: 4)
                                .overlay(alignment: .bottomTrailing) {
                                    if s.kind != "photo" {
                                        Text(s.kind == "gif" ? "GIF" : (s.kind == "boomerang" ? "Boomerang" : "Video"))
                                            .font(.caption.bold()).padding(.horizontal, 8).padding(.vertical, 4)
                                            .background(Capsule().fill(.black.opacity(0.6))).foregroundStyle(.white).padding(6)
                                    }
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.bottom, 40)
                }
            } else {
                Spacer()
                Text(model.error ?? "Nog geen foto's. Ze verschijnen hier vanzelf zodra ze gemaakt zijn.")
                    .font(.system(size: 24, weight: .medium, design: .rounded))
                    .foregroundStyle(ev.screenTextColor.opacity(0.8))
                    .multilineTextAlignment(.center).padding(40)
                Spacer()
            }
        }
        .overlay {
            if let s = selected, let data = model.data {
                StationDetailView(event: ev, session: s, info: data, close: { selected = nil },
                                  printed: { count, total in
                                      if var d = model.data, let i = d.sessions.firstIndex(where: { $0.id == s.id }) {
                                          var list = d.sessions
                                          list[i].printCount = count
                                          d = StationResponse(station: d.station, printEnabled: d.printEnabled, maxPrintsEvent: d.maxPrintsEvent,
                                                              totalPrints: total, sessions: list)
                                          model.data = d
                                          selected = list[i]
                                      }
                                  })
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: selected?.id)
    }

    private var hint: String {
        let st = model.data?.station
        switch (st?.qr ?? true, (st?.print ?? true) && (model.data?.printEnabled ?? true)) {
        case (true, true): return "Tik op je foto om hem te downloaden of te printen"
        case (true, false): return "Tik op je foto om hem te downloaden"
        case (false, true): return "Tik op je foto om hem te printen"
        default: return "Bekijk hier alle foto's"
        }
    }
}

// MARK: - Eén foto

@MainActor
struct StationDetailView: View {
    @EnvironmentObject var settings: AppSettings
    @EnvironmentObject var store: EventStore
    @EnvironmentObject var printer: PrintService
    let event: EventConfig
    let session: StationSession
    let info: StationResponse
    let close: () -> Void
    let printed: (Int, Int) -> Void

    @State private var status: String?
    @State private var printing = false
    @State private var idle = Date()

    private var canPrint: Bool {
        guard info.station.print, info.printEnabled, session.printable else { return false }
        if info.station.maxPerPhoto > 0, session.printCount >= info.station.maxPerPhoto { return false }
        if info.maxPrintsEvent > 0, info.totalPrints >= info.maxPrintsEvent { return false }
        return true
    }

    var body: some View {
        ZStack {
            event.screenBackground.opacity(0.96).ignoresSafeArea()
                .onTapGesture { close() }
            GeometryReader { geo in
                let landscape = geo.size.width > geo.size.height
                let layout = landscape ? AnyLayout(HStackLayout(spacing: 40)) : AnyLayout(VStackLayout(spacing: 24))
                layout {
                    AsyncImage(url: URL(string: session.image)) { img in
                        img.resizable().scaledToFit()
                    } placeholder: { ProgressView().tint(.white).frame(width: 200, height: 300) }
                    .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
                    .frame(maxWidth: landscape ? geo.size.width * 0.55 : .infinity,
                           maxHeight: landscape ? geo.size.height * 0.92 : geo.size.height * 0.55)

                    VStack(spacing: 22) {
                        if info.station.qr, let qr = QRCode.image(for: session.shareUrl, logo: store.image(asset: event.qrLogoAsset),
                                                                 logoFraction: event.qrLogoFraction) {
                            VStack(spacing: 10) {
                                Image(uiImage: qr).interpolation(.none).resizable()
                                    .frame(width: 240, height: 240).padding(14)
                                    .background(RoundedRectangle(cornerRadius: 18).fill(.white))
                                Text("Scan met je telefoon").font(.system(size: 22, weight: .bold, design: .rounded))
                            }
                        }
                        if canPrint {
                            Button { Task { await doPrint() } } label: {
                                Label(printing ? "Bezig…" : "Print", systemImage: "printer.fill")
                                    .font(.system(size: 30, weight: .heavy, design: .rounded))
                                    .foregroundStyle(event.buttonTextColor)
                                    .frame(minWidth: 220).padding(.vertical, 22)
                                    .background(Capsule().fill(event.buttonColor))
                            }
                            .buttonStyle(.plain)
                            .disabled(printing)
                        } else if info.station.print && session.printable && info.printEnabled {
                            Text("Deze foto is al het maximale aantal keer geprint.").font(.system(size: 18)).opacity(0.75)
                        }
                        if let status { Text(status).font(.system(size: 20, weight: .medium)).multilineTextAlignment(.center) }
                        Button { close() } label: {
                            Text("Terug").font(.system(size: 22, weight: .bold, design: .rounded))
                                .padding(.horizontal, 36).padding(.vertical, 12)
                                .background(Capsule().stroke(event.screenTextColor, lineWidth: 2))
                        }
                        .buttonStyle(.plain)
                    }
                    .foregroundStyle(event.screenTextColor)
                }
                .frame(width: geo.size.width, height: geo.size.height)
            }
            .padding(30)
        }
        .simultaneousGesture(TapGesture().onEnded { idle = Date() })
        .task {
            // Na 45 s niets doen terug naar het overzicht
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !printing, Date().timeIntervalSince(idle) > 45 { close(); break }
            }
        }
    }

    private func doPrint() async {
        guard let url = URL(string: session.image), let api = APIClient(settings: settings) else { return }
        printing = true
        idle = Date()
        defer { printing = false }
        status = "Wordt geprint…"
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            guard let design = UIImage(data: data) else { throw APIError(message: "Foto kon niet geladen worden") }
            let renderer = StripRenderer(layout: event.layout, background: nil, overlay: nil, fontNames: [:],
                                         eventName: event.name, eventDate: event.eventDate)
            let sheet = renderer.printSheet(design: design)
            let copies = max(1, info.station.copies)
            let ok = await printer.print(sheet: sheet, copies: copies, profile: event.layout.printerProfile,
                                         jobName: "\(event.name) deelstation")
            if ok {
                status = copies == 1 ? "Je foto komt uit de printer" : "Je \(copies) prints komen uit de printer"
                if let r = try? await api.markPrinted(eventId: event.id, token: session.token, add: copies) {
                    printed(r.printCount, r.totalPrints)
                }
            } else {
                status = "Printen lukt nu even niet. Scan de QR-code om je foto te downloaden."
            }
        } catch {
            status = "Printen lukt nu even niet (\(error.localizedDescription))."
        }
    }
}
