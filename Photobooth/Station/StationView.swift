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
            if settings.isDemo {
                VStack(spacing: 16) {
                    Text("Deelstation").font(.system(size: 44, weight: .heavy, design: .rounded))
                    Text("Het deelstation werkt alleen met een photobooth-code. Houd linksboven 1,5 seconde ingedrukt › Code.")
                        .multilineTextAlignment(.center).opacity(0.85)
                    Text("Account of code aanvragen: \(AppSettings.contactEmail)").opacity(0.7)
                }
                .foregroundStyle(.white).padding(40)
            } else if let ev = store.current, ev.id != 0 {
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
        if let id = store.current?.id, id != 0, !settings.isDemo { model.start(settings: settings, eventId: id) } else { model.stop() }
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
    @State private var image: UIImage?

    private var canPrint: Bool {
        guard info.station.print, info.printEnabled, session.printable else { return false }
        if info.station.maxPerPhoto > 0, session.printCount >= info.station.maxPerPhoto { return false }
        if info.maxPrintsEvent > 0, info.totalPrints >= info.maxPrintsEvent { return false }
        return true
    }

    var body: some View {
        ZStack {
            event.screenBackground.opacity(0.97).ignoresSafeArea()
                .onTapGesture { close() }
            GeometryReader { geo in
                if geo.size.width > geo.size.height {
                    landscape(geo)
                } else {
                    portrait(geo)
                }
            }
        }
        .foregroundStyle(event.screenTextColor)
        .simultaneousGesture(TapGesture().onEnded { idle = Date() })
        .task(id: session.id) { await loadImage() }
        .task {
            // Na 45 s niets doen terug naar het overzicht
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if !printing, Date().timeIntervalSince(idle) > 45 { close(); break }
            }
        }
    }

    // MARK: Liggend (zoals het was)

    private func landscape(_ geo: GeometryProxy) -> some View {
        HStack(spacing: 40) {
            photo
                .frame(maxWidth: geo.size.width * 0.55, maxHeight: geo.size.height * 0.92)
            side(compact: false, qrSize: 240)
        }
        .padding(30)
        .frame(width: geo.size.width, height: geo.size.height)
    }

    // MARK: Staand: zelfde opbouw als het resultaatscherm

    /// Foto in het midden over de volle hoogte, links en rechts evenveel ruimte; rechts QR en knoppen.
    /// Is de foto breed (4x6), dan de foto zo groot mogelijk met de knoppen eronder.
    @ViewBuilder
    private func portrait(_ geo: GeometryProxy) -> some View {
        let pad: CGFloat = 16
        let W = geo.size.width - 2 * pad, H = geo.size.height - 2 * pad
        let fallback: CGFloat = CGFloat(event.layout.width) / CGFloat(max(1, event.layout.height))
        let aspect: CGFloat = image.map { img -> CGFloat in img.size.width / max(1, img.size.height) } ?? fallback
        let minSide: CGFloat = 240, gap: CGFloat = 20
        let photoW = min(H * aspect, W - 2 * (minSide + gap))
        let sideW = (W - photoW) / 2 - gap
        if photoW >= W * 0.3 {
            HStack(spacing: gap) {
                Color.clear.frame(width: sideW)
                photo
                    .frame(width: photoW, height: min(H, photoW / max(aspect, 0.01)))
                side(compact: sideW < 360, qrSize: sideW < 360 ? 190 : 250)
                    .frame(width: sideW)
            }
            .padding(pad)
            .frame(width: geo.size.width, height: geo.size.height)
        } else {
            VStack(spacing: 14) {
                HStack(spacing: 20) {
                    photo
                    if let qr = qrImage {
                        qrCard(qr, size: min(240, W * 0.28))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: H * 0.8)
                buttons(compact: true, horizontal: true)
            }
            .padding(pad)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    // MARK: Onderdelen

    @ViewBuilder
    private var photo: some View {
        if let image {
            Image(uiImage: image).resizable()
                .aspectRatio(image.size.width / max(1, image.size.height), contentMode: .fit)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 10)
        } else {
            ProgressView().tint(event.screenTextColor).frame(width: 200, height: 300)
        }
    }

    private var qrImage: UIImage? {
        guard info.station.qr else { return nil }
        return QRCode.image(for: session.shareUrl, logo: store.image(asset: event.qrLogoAsset), logoFraction: event.qrLogoFraction)
    }

    private func qrCard(_ qr: UIImage, size: CGFloat) -> some View {
        VStack(spacing: 12) {
            Image(uiImage: qr).interpolation(.none).resizable()
                .frame(width: size, height: size).padding(14)
                .background(RoundedRectangle(cornerRadius: 18).fill(.white))
            Text("Scan met je telefoon\nvoor je foto")
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
        }
    }

    /// Zijkolom: titel, QR, knoppen
    private func side(compact: Bool, qrSize: CGFloat) -> some View {
        VStack(spacing: compact ? 16 : 24) {
            Text("Jouw foto")
                .font(.system(size: compact ? 38 : 50, weight: .heavy, design: .rounded))
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.6)
            if let qr = qrImage { qrCard(qr, size: qrSize) }
            buttons(compact: compact, horizontal: false)
        }
    }

    private func buttons(compact: Bool, horizontal: Bool) -> some View {
        VStack(spacing: 16) {
            (horizontal ? AnyLayout(HStackLayout(spacing: 20)) : AnyLayout(VStackLayout(spacing: 16))) {
                if canPrint {
                    bigButton(title: printing ? "Printen…" : "Print", icon: "printer.fill", filled: true, disabled: printing) {
                        Task { await doPrint() }
                    }
                }
                bigButton(title: "Terug", icon: "chevron.backward", filled: false, disabled: false) { close() }
            }
            if !canPrint && info.station.print && session.printable && info.printEnabled {
                Text("Deze foto is al het maximale aantal keer geprint.")
                    .font(.system(size: 18)).opacity(0.75).multilineTextAlignment(.center)
            }
            if let status {
                Text(status).font(.system(size: 22, weight: .semibold, design: .rounded))
                    .opacity(0.85).multilineTextAlignment(.center)
            }
            if event.layout.format == "2x6" && canPrint && !printing {
                Text("Per print krijg je 2 strips").font(.system(size: 18)).opacity(0.6)
            }
        }
    }

    private func bigButton(title: String, icon: String, filled: Bool, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 30, weight: .heavy, design: .rounded))
                .frame(minWidth: 190)
                .padding(.vertical, 24)
                .padding(.horizontal, 20)
                .background {
                    if filled { Capsule().fill(event.buttonColor) } else { Capsule().stroke(event.screenTextColor, lineWidth: 3) }
                }
                .foregroundStyle(filled ? event.buttonTextColor : event.screenTextColor)
                .opacity(disabled ? 0.45 : 1)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func loadImage() async {
        image = nil
        guard let url = URL(string: session.image) else { return }
        if let r = try? await URLSession.shared.data(from: url), let img = UIImage(data: r.0) { image = img }
    }

    private func doPrint() async {
        guard let url = URL(string: session.image), let api = APIClient(settings: settings) else { return }
        printing = true
        idle = Date()
        defer { printing = false }
        status = "Wordt geprint…"
        do {
            var loaded = image
            if loaded == nil {
                let (data, _) = try await URLSession.shared.data(from: url)
                loaded = UIImage(data: data)
            }
            guard let design = loaded else { throw APIError(message: "Foto kon niet geladen worden") }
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
