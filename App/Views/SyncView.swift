import SwiftUI

struct SyncView: View {
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var items: [SyncItem] = []
    @State private var storage: Storage?
    @State private var confirmRemoveAll = false

    var body: some View {
        List {
            Section {
                statusRow
                if sync.status.running {
                    Button("Stop Syncing", role: .destructive) { sync.cancel() }
                } else {
                    Button("Sync Now", systemImage: "arrow.triangle.2.circlepath") { sync.start() }
                        .disabled(items.isEmpty)
                }
            } footer: {
                if let storage {
                    Text("\(storage.songs) songs on this phone · \(Format.bytes(storage.bytes))")
                }
            }

            if !sync.status.errors.isEmpty {
                Section("Problems last time") {
                    ForEach(sync.status.errors, id: \.self) { Text($0).font(.caption) }
                }
            }

            Section {
                if items.isEmpty {
                    Text("Nothing is set to sync. Open an album, artist, playlist or smart list on the Server tab and tap Sync.")
                        .foregroundStyle(.secondary)
                }
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        CoverImage(path: item.coverPath, url: item.coverUrl, size: 44,
                                   symbol: item.kind == "smart" ? "wand.and.stars" : "square.stack")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.name).lineLimit(1)
                            Text(detail(item)).font(.caption).foregroundStyle(item.error == nil ? Color.secondary : .red)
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
                if !items.isEmpty {
                    Text("Swipe to stop syncing something; its songs are deleted unless something else here still includes them.")
                }
            }

            Section {
                Toggle("Sync when Veyra opens", isOn: Binding(get: { sync.autoSync }, set: { sync.autoSync = $0 }))
                if sync.autoSync {
                    Toggle("Only on Wi-Fi", isOn: Binding(get: { sync.wifiOnly }, set: { sync.wifiOnly = $0 }))
                }
                Button("Remove All Downloads", role: .destructive) { confirmRemoveAll = true }
                    .disabled(items.isEmpty || sync.status.running)
            }
        }
        .navigationTitle("Sync")
        .task(id: sync.revision) { await reload() }
        .refreshable { await reload() }
        .confirmationDialog("Remove everything from this phone?", isPresented: $confirmRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) {
                Task {
                    try? await Engine.shared.run("remove_all_downloads")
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
                if s.phase == "downloading", s.bytesTotal > 0 {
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

    private func detail(_ item: SyncItem) -> String {
        if let e = item.error { return "\(item.kindTitle) · \(e)" }
        if item.songCount == 0 { return "\(item.kindTitle) · waiting for the next sync" }
        var parts = [item.kindTitle]
        parts.append(item.downloaded == item.songCount ? "\(item.songCount) songs" : "\(item.downloaded) of \(item.songCount)")
        if item.bytes > 0 { parts.append(Format.bytes(item.bytes)) }
        return parts.joined(separator: " · ")
    }

    private func reload() async {
        items = (try? await Engine.shared.call("sync_items", as: [SyncItem].self)) ?? items
        storage = try? await Engine.shared.call("storage", as: Storage.self)
    }
}
