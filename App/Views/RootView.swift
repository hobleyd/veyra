import SwiftUI

struct RootView: View {
    @ObservedObject private var player = Player.shared
    @State private var tab = RootView.initialTab

    private static var initialTab: Int {
        #if DEBUG
        if let t = ProcessInfo.processInfo.environment["VEYRA_DEBUG_TAB"].flatMap(Int.init) { return t }
        #endif
        return ServerSettings.load().isComplete ? 0 : 3
    }
    @State private var showNowPlaying = RootView.debugNowPlaying
    @State private var showSlideshow = false

    private static var debugNowPlaying: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.environment["VEYRA_DEBUG_NOWPLAYING"] != nil
        #else
        return false
        #endif
    }

    var body: some View {
        TabView(selection: $tab) {
            Tab("Library", systemImage: "music.note.house", value: 0) {
                NavigationStack { LibraryView() }
            }
            Tab("Server", systemImage: "server.rack", value: 1) {
                NavigationStack { BrowseView() }
            }
            Tab("Sync", systemImage: "arrow.triangle.2.circlepath", value: 2) {
                NavigationStack { SyncView() }
            }
            Tab("Settings", systemImage: "gearshape", value: 3) {
                NavigationStack { SettingsView() }
            }
        }
        .tabViewBottomAccessory(isEnabled: player.current != nil) {
            MiniPlayer().onTapGesture { showNowPlaying = true }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .sheet(isPresented: $showNowPlaying) {
            NowPlayingView()
        }
        .photoSlideshow(isPresented: $showSlideshow, active: !showNowPlaying)
    }
}

struct MiniPlayer: View {
    @ObservedObject private var player = Player.shared

    var body: some View {
        if let song = player.current {
            HStack(spacing: 10) {
                CoverImage(path: song.coverPath, url: song.coverUrl, size: 32, corner: 4)
                VStack(alignment: .leading, spacing: 0) {
                    Text(song.title).font(.subheadline).lineLimit(1)
                    if let artist = song.artist {
                        Text(artist).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                Spacer()
                LevelMeter(state: player.tapState, isPlaying: player.isPlaying)
                Button {
                    player.togglePlayPause()
                } label: {
                    Image(systemName: player.isPlaying ? "pause.fill" : "play.fill")
                        .font(.title3)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button {
                    player.next()
                } label: {
                    Image(systemName: "forward.fill").frame(width: 36, height: 36)
                }
                .accessibilityLabel("Next")
            }
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .buttonStyle(.plain)
        }
    }
}
