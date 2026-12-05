import SwiftUI

extension EnvironmentValues {
    /// The engine, typed. Previews and tests can put a fake here.
    @Entry var music: MusicService = EngineMusicService.shared
}

final class HostingController: UIHostingController<RootView> {
    init() { super.init(rootView: RootView()) }
    @MainActor required dynamic init?(coder: NSCoder) { super.init(coder: coder, rootView: RootView()) }
}

/// Cover art: the downloaded file if there is one, else from the server.
struct CoverImage: View {
    var path: String?
    var url: String?
    var size: CGFloat = 48
    var corner: CGFloat = 6
    var symbol = "music.note"

    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(.quaternary)
                Image(systemName: symbol)
                    .font(.system(size: size * 0.4))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .task(id: (path ?? "") + (url ?? "")) {
            image = Artwork.cached(path: path, url: url)
            if image == nil { image = await Artwork.image(path: path, url: url) }
        }
    }
}

struct SongRow: View {
    let song: Song
    var showCover = true
    var showTrack = false
    @ObservedObject private var player = Player.shared

    var body: some View {
        HStack(spacing: 12) {
            if showTrack {
                Text(song.track.map(String.init) ?? "")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(width: 24, alignment: .trailing)
            } else if showCover {
                CoverImage(path: song.coverPath, url: song.coverUrl, size: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title)
                    .lineLimit(1)
                    .foregroundStyle(player.current?.id == song.id ? Color.accentColor : .primary)
                if !showTrack, !song.subtitle.isEmpty {
                    Text(song.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 4)
            if song.isDownloaded {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Downloaded")
            }
            Text(Format.duration(song.duration))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(song) }
            Button("Add to Queue", systemImage: "text.append") { player.addToQueue([song]) }
        }
    }
}

/// A row for an album, artist or playlist.
struct CollectionRow: View {
    var title: String
    var subtitle: String?
    var coverPath: String?
    var coverUrl: String?
    var symbol = "square.stack"
    var synced = false

    var body: some View {
        HStack(spacing: 12) {
            CoverImage(path: coverPath, url: coverUrl, size: 52, symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if synced {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityLabel("Syncing to this phone")
            }
        }
    }
}

/// The buttons at the top of a list of songs. An album gets Play (in order)
/// and Shuffle; anything else plays in shuffle cycles, so it gets one Play
/// button that says so.
struct PlayButtons: View {
    let songs: [Song]
    let source: PlaySource

    var body: some View {
        Group {
            if source == .album {
                HStack(spacing: 12) {
                    Button {
                        Player.shared.play(songs, from: .album)
                    } label: {
                        Label("Play", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    Button {
                        Player.shared.play(songs, from: .once)
                    } label: {
                        Label("Shuffle", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                }
            } else {
                VStack(spacing: 6) {
                    Button {
                        Player.shared.play(songs, from: source)
                    } label: {
                        Label("Play", systemImage: "shuffle").frame(maxWidth: .infinity)
                    }
                    if case .cycle = source {
                        Text("Plays every song once, in random order, before any repeats.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .disabled(songs.isEmpty)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
        .listRowSeparator(.hidden)
    }
}

/// The rows of a song list; tapping one plays the list from that song.
struct SongRows: View {
    let songs: [Song]
    let source: PlaySource
    var showTrack = false

    var body: some View {
        ForEach(Array(songs.enumerated()), id: \.offset) { i, song in
            SongRow(song: song, showTrack: showTrack)
                .onTapGesture { Player.shared.play(songs, startAt: i, from: source) }
        }
    }
}

/// "Sync to iPhone" / "Synced" toggle for something on the server.
struct SyncToggle: View {
    let kind: String
    let ref: String
    let name: String
    var subtitle: String?
    var coverArt: String?
    @Binding var syncedId: Int?
    @ObservedObject private var sync = SyncMonitor.shared
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        Button {
            Task { await toggle() }
        } label: {
            if busy {
                ProgressView()
            } else if let id = syncedId, let progress = sync.progress(itemId: id) {
                switch progress {
                case .counting:
                    ProgressView().accessibilityLabel("Syncing")
                case .downloading(let fraction):
                    ProgressRing(fraction: fraction)
                        .accessibilityLabel("Syncing")
                        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
                }
            } else if syncedId != nil {
                Label("Synced", systemImage: "arrow.down.circle.fill")
            } else {
                Label("Sync", systemImage: "arrow.down.circle")
            }
        }
        .disabled(busy)
        .accessibilityHint(syncedId != nil ? "Stops syncing it and removes the downloaded copy" : "Downloads it to this phone")
        .alert("Couldn't change sync", isPresented: .constant(error != nil)) {
            Button("OK") { error = nil }
        } message: {
            Text(error ?? "")
        }
    }

    private func toggle() async {
        busy = true
        defer { busy = false }
        do {
            if let id = syncedId {
                try await SyncMonitor.shared.remove(itemId: id)
                syncedId = nil
            } else {
                syncedId = try await SyncMonitor.shared.add(
                    kind: kind, ref: ref, name: name, subtitle: subtitle, coverArt: coverArt)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

/// A ring that fills as a download progresses, the size of a toolbar icon.
struct ProgressRing: View {
    var fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.accentColor.opacity(0.25), lineWidth: 2.5)
            Circle()
                // A sliver even at 0%, so it reads as started.
                .trim(from: 0, to: max(0.04, min(1, fraction)))
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 20, height: 20)
        .padding(2)
        .animation(.easeOut(duration: 0.3), value: fraction)
    }
}

/// Loads something from the engine, showing progress and errors.
struct Loader<T, Content: View>: View {
    let load: () async throws -> T
    var reloadKey: Int = 0
    @ViewBuilder let content: (T) -> Content

    @State private var value: T?
    @State private var error: String?

    var body: some View {
        Group {
            if let value {
                content(value)
            } else if let error {
                ContentUnavailableView {
                    Label("Couldn't load", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("Try Again") { Task { await run() } }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: reloadKey) { await run() }
        .refreshable { await run() }
    }

    private func run() async {
        do {
            value = try await load()
            error = nil
        } catch {
            if value == nil { self.error = error.localizedDescription }
        }
    }
}
