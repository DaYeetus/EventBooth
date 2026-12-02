import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// In de demostand: zelf een startscherm en printje kiezen om echt te kunnen testen (alleen op deze iPad).
struct DemoOwnSection: View {
    @EnvironmentObject var store: EventStore
    @State private var startItem: PhotosPickerItem?
    @State private var stripItem: PhotosPickerItem?
    @State private var importing: String?          // "start" of "strip"
    @State private var showOverlay = false
    @State private var textColor = Color.white
    @State private var message: String?
    @State private var refresh = 0

    var body: some View {
        Section {
            HStack {
                Text("Startscherm")
                Spacer()
                Text(DemoDesign.hasOwn("start") ? "Eigen" : "Standaard").foregroundStyle(.secondary)
            }
            PhotosPicker("Kies uit Foto's…", selection: $startItem, matching: .any(of: [.images, .videos]))
            Button("Kies uit Bestanden…") { importing = "start" }
            Toggle("Tekst en startknop tonen", isOn: $showOverlay)
            ColorPicker("Tekstkleur", selection: $textColor, supportsOpacity: false)
            if DemoDesign.hasOwn("start") {
                Button("Standaard startscherm", role: .destructive) { DemoDesign.resetOwn("start"); done("Standaard startscherm") }
            }
        } header: { Text("Zelf testen met je eigen ontwerp") } footer: {
            Text("Foto of mp4-video. Blijft alleen op deze iPad.")
        }
        Section {
            HStack {
                Text("Printje")
                Spacer()
                Text(DemoDesign.hasOwn("strip") ? "Eigen" : "Standaard").foregroundStyle(.secondary)
            }
            PhotosPicker("Kies uit Foto's…", selection: $stripItem, matching: .images)
            Button("Kies uit Bestanden…") { importing = "strip" }
            if DemoDesign.hasOwn("strip") {
                Button("Standaard printje", role: .destructive) { DemoDesign.resetOwn("strip"); done("Standaard printje") }
            }
            if let message { Text(message).font(.callout) }
        } footer: {
            Text("PNG waarin de plekken voor de foto's doorzichtig zijn (zoals een overlay op de website). Formaat 2x6 strip of 4x6; de fotovakken worden vanzelf herkend.")
        }
        .id(refresh)
        .onChange(of: startItem) { _, item in
            guard let item else { return }
            Task {
                let isVideo = item.supportedContentTypes.contains { $0.conforms(to: .movie) }
                if let data = try? await item.loadTransferable(type: Data.self) { setStart(data, isVideo: isVideo) }
                startItem = nil
            }
        }
        .onChange(of: stripItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) { setStrip(data) }
                stripItem = nil
            }
        }
        .fileImporter(isPresented: Binding(get: { importing != nil }, set: { if !$0 { importing = nil } }),
                      allowedContentTypes: importing == "strip" ? [.png] : [.image, .mpeg4Movie, .movie]) { result in
            let kind = importing
            importing = nil
            guard case let .success(url) = result else { return }
            let ok = url.startAccessingSecurityScopedResource()
            defer { if ok { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url) else { message = "Kon het bestand niet lezen."; return }
            if kind == "strip" { setStrip(data) } else {
                setStart(data, isVideo: (UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie)) ?? false)
            }
        }
    }

    private func setStart(_ data: Data, isVideo: Bool) {
        if let err = DemoDesign.setOwnStart(data: data, isVideo: isVideo, textColor: hex(textColor), showOverlay: showOverlay) {
            message = err
        } else {
            done("Startscherm ingesteld ✓")
        }
    }

    private func setStrip(_ data: Data) {
        let (text, ok) = DemoDesign.setOwnStrip(data: data)
        if ok { done(text) } else { message = text }
    }

    private func done(_ text: String) {
        message = text
        store.activateDemo()
        refresh += 1
    }

    private func hex(_ c: Color) -> String {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        UIColor(c).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02x%02x%02x", Int(r * 255), Int(g * 255), Int(b * 255))
    }
}
