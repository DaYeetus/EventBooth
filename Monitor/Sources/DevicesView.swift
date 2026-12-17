import SwiftUI

/// Kleuren voor de status
extension Color {
    static let pbBad = Color(red: 0.85, green: 0.18, blue: 0.15)
    static let pbWarn = Color(red: 0.85, green: 0.47, blue: 0.03)
    static let pbGood = Color(red: 0.13, green: 0.62, blue: 0.33)

    static func tone(_ t: String) -> Color {
        switch t {
        case "bad": return .pbBad
        case "warn": return .pbWarn
        case "good": return .pbGood
        default: return .primary
        }
    }
}

func issueIcon(_ code: String) -> String {
    switch code {
    case "printer_paper_out", "printer_paper_low": return "doc.fill"
    case "printer_jam": return "exclamationmark.triangle.fill"
    case "printer_ribbon_out": return "film"
    case "printer_door": return "door.left.hand.open"
    case "printer_disconnected": return "printer.dotmatrix"
    case "offline": return "wifi.slash"
    default: return code.hasPrefix("printer") ? "printer.fill" : "exclamationmark.circle.fill"
    }
}

struct DevicesView: View {
    @EnvironmentObject var state: AppState
    @State private var path = NavigationPath()
    private let timer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private var own: [DeviceSummary] { state.devices.filter { !$0.shared } }
    private var shared: [DeviceSummary] { state.devices.filter { $0.shared } }
    private struct OpenIssue: Identifiable {
        let device: DeviceSummary
        let issue: Issue
        var id: Int { issue.id }
    }
    private var allIssues: [OpenIssue] {
        state.devices.flatMap { d in d.issues.filter { $0.isError }.map { OpenIssue(device: d, issue: $0) } }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let e = state.lastError {
                    Section { Label(e, systemImage: "wifi.exclamationmark").foregroundStyle(Color.pbWarn).font(.footnote) }
                }
                if !allIssues.isEmpty {
                    Section("Storingen nu") {
                        ForEach(allIssues) { o in
                            let d = o.device, i = o.issue
                            NavigationLink(value: d.id) {
                                HStack(spacing: 12) {
                                    Image(systemName: issueIcon(i.code))
                                        .font(.title3).foregroundStyle(.white)
                                        .frame(width: 38, height: 38)
                                        .background(Color.pbBad, in: RoundedRectangle(cornerRadius: 9))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(i.message).font(.headline)
                                        Text("\(d.name) · \(Fmt.since(i.since))").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                Section(own.isEmpty && shared.isEmpty ? "" : "Mijn apparaten") {
                    if own.isEmpty {
                        Text(state.loading ? "Laden…" : "Nog geen apparaten.").foregroundStyle(.secondary)
                    }
                    ForEach(own) { d in
                        NavigationLink(value: d.id) { DeviceRow(d: d) }
                    }
                }
                if !shared.isEmpty {
                    Section("Gedeeld met jou") {
                        ForEach(shared) { d in
                            NavigationLink(value: d.id) { DeviceRow(d: d) }
                        }
                    }
                }
                if let t = state.lastLoaded {
                    Section {
                        Text("Bijgewerkt om \(t.formatted(date: .omitted, time: .standard))")
                            .font(.caption2).foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .navigationTitle("Apparaten")
            .navigationDestination(for: Int.self) { id in
                DeviceDetailView(deviceId: id, name: state.devices.first { $0.id == id }?.name ?? "Apparaat")
            }
            .refreshable { await state.refresh() }
            .task { await state.refresh() }
            .onReceive(timer) { _ in Task { await state.refresh() } }
            .onChange(of: state.openDeviceId) { _, id in
                if let id {
                    path = NavigationPath()
                    path.append(id)
                    state.openDeviceId = nil
                }
            }
        }
    }
}

struct DeviceRow: View {
    let d: DeviceSummary

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                Image(systemName: d.app == "dslr" ? "camera.fill" : "ipad.landscape")
                    .font(.title2)
                    .frame(width: 40, height: 40)
                    .foregroundStyle(.secondary)
                Circle()
                    .fill(d.has_status ? (d.online ? Color.pbGood : Color.pbBad) : Color.gray)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    Text(d.name).font(.headline)
                    if d.errorCount > 0 {
                        Text("\(d.errorCount)").font(.caption.bold()).foregroundStyle(.white)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Color.pbBad, in: Capsule())
                    }
                }
                Text(d.event?.name ?? (d.online ? "geen event" : "offline · \(Fmt.ago(d.age))"))
                    .font(.subheadline).foregroundStyle(.secondary)
                HStack(spacing: 10) {
                    if let b = d.battery {
                        Label("\(b)%", systemImage: d.charging ? "battery.100.bolt" : (b <= 25 ? "battery.25" : "battery.75"))
                            .foregroundStyle(b <= 25 && !d.charging ? Color.pbBad : .secondary)
                    }
                    if let p = d.printer, let r = p.remaining {
                        Label("nog \(r)", systemImage: "printer.fill")
                            .foregroundStyle(r <= 50 ? Color.pbBad : (r <= 100 ? Color.pbWarn : .secondary))
                    }
                    if let o = d.owner, d.shared {
                        Label(o, systemImage: "person.2.fill").foregroundStyle(.secondary)
                    }
                }
                .font(.caption)
                ForEach(d.otherIssues) { i in
                    Text(i.message).font(.caption).foregroundStyle(i.isConnection ? Color.secondary : Color.pbWarn)
                }
            }
        }
        .padding(.vertical, 2)
    }
}
