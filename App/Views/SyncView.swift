import SwiftUI

struct SyncView: View {
    @ObservedObject private var sync = SyncMonitor.shared
    @StateObject private var model = SyncScreenModel()
    @State private var confirmRemoveAll = false

    var body: some View {
        List {
            Section {
                statusRow
                if sync.status.running {
                    Button("Stop Syncing", role: .destructive) { sync.cancel() }
                } else {
                    Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { sync.start() }
                        .disabled(model.items.isEmpty)
                }
            } footer: {
                if let storage = model.storage {
                    Text("\(storage.songs) songs on this phone · \(Format.bytes(storage.bytes))")
                }
            }

            if !sync.status.errors.isEmpty {
                Section("Problems last time") {
                    ForEach(sync.status.errors, id: \.self) { Text($0).font(.caption) }
                }
            }

            Section {
                if model.items.isEmpty {
                    Text("Nothing is set to sync. Open an album, artist, playlist or smart list on the Server tab and tap Sync.")
                        .foregroundStyle(.secondary)
                }
                ForEach(model.items) { item in
                    HStack(spacing: 12) {
                        CoverImage(path: item.coverPath, url: item.coverUrl, size: 44,
                                   symbol: item.kind == "smart" ? "wand.and.stars" : "square.stack")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).lineLimit(1)
                            Text(SyncScreenModel.detail(item)).font(.caption)
                                .foregroundStyle(item.error == nil ? Color.secondary : .red)
                                .lineLimit(2)
                        }
                        Spacer()
                        if item.songCount > 0 && item.downloaded < item.songCount {
                            Gauge(value: Double(item.downloaded), in: 0...Double(item.songCount)) {}
                                .gaugeStyle(.accessoryCircularCapacity)
                                .scaleEffect(0.5)
                                .frame(width: 28, height: 28)
                        }
                    }
                    .swipeActions {
                        Button("Remove", role: .destructive) {
                            Task { try? await sync.remove(itemId: item.id) }
                        }
                    }
                }
            } header: {
                Text("Syncing to this phone")
            } footer: {
                if !model.items.isEmpty {
                    Text("Swipe to stop syncing something; its songs are deleted unless something else here still includes them.")
                }
            }

            if !model.damaged.isEmpty {
                Section {
                    ForEach(model.damaged) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.song.title).lineLimit(1)
                            Text([d.song.artist, SyncScreenModel.damage(d)].compactMap { $0 }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                } header: {
                    Text("Damaged files")
                } footer: {
                    Text("These files are damaged on your server (Veyra downloads them exactly as they are), so they stop or skip part way through. Once a day, sync downloads each of them again and keeps the new copy if it plays further, so replacing a file on the server fixes it here.")
                }
            }

            Section {
                Toggle("Sync when Veyra opens", isOn: Binding(get: { sync.autoSync }, set: { sync.autoSync = $0 }))
                if sync.autoSync {
                    Toggle("Only on Wi-Fi", isOn: Binding(get: { sync.wifiOnly }, set: { sync.wifiOnly = $0 }))
                }
                Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                    .disabled(model.items.isEmpty || sync.status.running)
            }
        }
        .navigationTitle("Sync")
        .task(id: sync.revision) { await model.reload() }
        .refreshable { await model.reload() }
        .confirmationDialog("Remove everything from this phone?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) {
                Task {
                    await model.removeAll()
                    sync.changed()
                }
            }
        } message: {
            Text("Nothing will be set to sync, and every downloaded song is deleted. Your server isn't touched.")
        }
    }

    @ViewBuilder private var statusRow: some View {
        let s = sync.status
        if s.running {
            VStack(alignment: .leading, spacing: 6) {
                Text(s.phaseTitle).font(.headline)
                if let current = s.current { Text(current).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                ProgressView(value: s.fraction)
                if s.phase == "downloading" || s.phase == "rechecking", s.bytesTotal > 0 {
                    Text("\(Format.bytes(s.bytesDone)) of about \(Format.bytes(s.bytesTotal))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text(s.result ?? "Not synced yet")
                if let t = s.finishedAt {
                    Text("\(Date(timeIntervalSince1970: TimeInterval(t)), style: .relative) ago")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let e = sync.lastError { Text(e).font(.caption).foregroundStyle(.red) }
            }
        }
    }
}
