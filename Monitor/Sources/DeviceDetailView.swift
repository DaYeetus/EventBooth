import SwiftUI

struct DeviceDetailView: View {
    @EnvironmentObject var state: AppState
    let deviceId: Int
    let name: String

    @State private var d: DeviceDetail?
    @State private var error: String?
    @State private var message: String?
    private let timer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(Color.pbBad).font(.footnote) }
            }
            if let d {
                if !d.issues.isEmpty {
                    Section("Meldingen nu") {
                        ForEach(d.issues) { i in
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: issueIcon(i.code))
                                    .foregroundStyle(i.isError ? Color.pbBad : (i.isConnection ? Color.secondary : Color.pbWarn))
                                    .font(.title3)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(i.message).font(.headline).foregroundStyle(i.isError ? Color.pbBad : (i.isConnection ? Color.primary : Color.pbWarn))
                                    Text("sinds \(Fmt.dateTime(i.since)) · \(Fmt.since(i.since))").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } else if d.has_status {
                    Section {
                        Label("Geen storingen", systemImage: "checkmark.circle.fill").foregroundStyle(Color.pbGood)
                    }
                }

                if let p = d.printer, let r = p.remaining {
                    Section {
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Nog op de rol").font(.caption).foregroundStyle(.secondary)
                                Text("\(r)").font(.system(size: 44, weight: .bold, design: .rounded))
                                    .foregroundStyle(r <= 50 ? Color.pbBad : (r <= 100 ? Color.pbWarn : .primary))
                                Text("prints").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "printer.fill").font(.system(size: 40)).foregroundStyle(.secondary)
                        }
                    }
                }

                ForEach(d.sections, id: \.title) { s in
                    Section(s.title) {
                        ForEach(s.rows, id: \.self) { r in
                            HStack(alignment: .firstTextBaseline) {
                                Text(r.label).foregroundStyle(.secondary)
                                Spacer(minLength: 16)
                                VStack(alignment: .trailing, spacing: 1) {
                                    Text(r.value.isEmpty ? "–" : r.value).foregroundStyle(Color.tone(r.tone)).multilineTextAlignment(.trailing)
                                    if !r.sub.isEmpty {
                                        Text(r.sub).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                                    }
                                }
                            }
                        }
                    }
                }

                if !d.log_days.isEmpty {
                    Section("Logboek") {
                        ForEach(d.log_days, id: \.self) { day in
                            NavigationLink(Fmt.day(day)) { LogView(deviceId: deviceId, day: day) }
                        }
                    }
                }

                if !d.history.isEmpty {
                    Section("Eerdere storingen") {
                        ForEach(d.history, id: \.self) { h in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(h.message).font(.subheadline)
                                Text("\(Fmt.dateTime(h.since)) – opgelost \(Fmt.dateTime(h.resolved))").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }

                if d.can_control {
                    Section {
                        Button("Synchronisatie forceren") { Task { await send("sync", "De booth synchroniseert bij het volgende contact (binnen een minuut).") } }
                        Button("Volledig logboek opvragen") { Task { await send("full_log", "De booth stuurt zijn hele logboek bij het volgende contact.") } }
                        if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                    }
                } else if let o = d.owner {
                    Section { Text("Gedeeld door \(o). Je kunt meekijken en krijgt de meldingen.").font(.footnote).foregroundStyle(.secondary) }
                }
            } else if error == nil {
                HStack { Spacer(); ProgressView(); Spacer() }
            }
        }
        .navigationTitle(d?.name ?? name)
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .onReceive(timer) { _ in Task { await load() } }
    }

    private func load() async {
        do {
            d = try await state.detail(deviceId)
            error = nil
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }

    private func send(_ cmd: String, _ ok: String) async {
        do {
            try await state.command(deviceId, cmd)
            message = ok
        } catch {
            message = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}

struct LogView: View {
    @EnvironmentObject var state: AppState
    let deviceId: Int
    let day: String
    @State private var text: String?
    @State private var error: String?
    @State private var filter = ""

    private var lines: [String] {
        let all = (text ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init).reversed()
        let f = filter.trimmingCharacters(in: .whitespaces).lowercased()
        return f.isEmpty ? Array(all) : all.filter { $0.lowercased().contains(f) }
    }

    var body: some View {
        Group {
            if let error {
                Text(error).foregroundStyle(Color.pbBad).padding()
            } else if text == nil {
                ProgressView()
            } else if lines.isEmpty {
                Text("Geen regels.").foregroundStyle(.secondary)
            } else {
                List(Array(lines.enumerated()), id: \.offset) { _, l in
                    Text(l)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(l.localizedCaseInsensitiveContains("fout") || l.localizedCaseInsensitiveContains("error") || l.localizedCaseInsensitiveContains("storing") ? Color.pbBad : .primary)
                        .textSelection(.enabled)
                }
                .listStyle(.plain)
            }
        }
        .searchable(text: $filter, prompt: "Zoeken in logboek")
        .navigationTitle(Fmt.day(day))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let text, !text.isEmpty {
                ShareLink(item: text) { Image(systemName: "square.and.arrow.up") }
            }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    private func load() async {
        do {
            text = try await state.log(deviceId, day: day)
        } catch {
            self.error = (error as? APIError)?.message ?? error.localizedDescription
        }
    }
}
