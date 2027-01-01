import AVKit
import SwiftUI

struct NowPlayingView: View {
    @ObservedObject private var player = Player.shared
    @ObservedObject private var cast = CastController.shared
    @Environment(\.dismiss) private var dismiss
    @State private var scrubbing: Double?
    @State private var showQueue = false
    @State private var showSlideshow = false

    var body: some View {
        NavigationStack {
            Group {
                if let song = player.current {
                    if showQueue { queue } else { nowPlaying(song) }
                } else {
                    ContentUnavailableView("Nothing Playing", systemImage: "music.note")
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Close", systemImage: "chevron.down") { dismiss() }
                }
                if player.current != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Photo Slideshow", systemImage: "photo.on.rectangle.angled") { showSlideshow = true }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(showQueue ? "Now Playing" : "Queue", systemImage: showQueue ? "music.note" : "list.bullet") {
                        withAnimation { showQueue.toggle() }
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .photoSlideshow(isPresented: $showSlideshow)
    }

    private func nowPlaying(_ song: Song) -> some View {
        VStack(spacing: 22) {
            Spacer(minLength: 0)
            CoverImage(path: song.coverPath, url: song.coverUrl, size: 290, corner: 16)
                .shadow(radius: 16, y: 8)
                .scaleEffect(player.isPlaying ? 1 : 0.9)
                .animation(.spring(duration: 0.4), value: player.isPlaying)
            VStack(spacing: 4) {
                Text(song.title).font(.title2.bold()).lineLimit(2).multilineTextAlignment(.center)
                Text(song.subtitle).font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal)

            VStack(spacing: 6) {
                if let waveform = player.analysis?.waveform, !waveform.isEmpty {
                    // The whole song: drag along it to move through the song.
                    WaveformScrubber(
                        waveform: waveform,
                        progress: player.duration > 0 ? player.elapsed / player.duration : 0,
                        onSeek: { player.seek(to: $0 * player.duration) }
                    )
                    .frame(height: 56)
                } else {
                    // Not measured (streamed, or still syncing): what's
                    // playing right now, and a plain slider.
                    LiveWaveform(state: player.tapState, isPlaying: player.isPlaying)
                        .frame(height: 40)
                    Slider(value: Binding(
                        get: { scrubbing ?? player.elapsed },
                        set: { scrubbing = $0 }
                    ), in: 0...max(player.duration, 1)) { editing in
                        if !editing, let s = scrubbing {
                            player.seek(to: s)
                            scrubbing = nil
                        }
                    }
                }
                HStack {
                    Text(Format.time(scrubbing ?? player.elapsed))
                    Spacer()
                    Text("-" + Format.time(max(0, player.duration - (scrubbing ?? player.elapsed))))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 24)

            HStack(spacing: 36) {
                Button { player.setShuffle(!player.shuffle) } label: {
                    Image(systemName: "shuffle").font(.title3)
                        .foregroundStyle(player.shuffle ? Color.accentColor : .secondary)
                }
                .accessibilityLabel(player.shuffle ? "Shuffle on" : "Shuffle off")
                Button { player.previous() } label: { Image(systemName: "backward.fill").font(.title) }
                    .accessibilityLabel("Previous")
                Button { player.togglePlayPause() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 72))
                }
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                Button { player.next() } label: { Image(systemName: "forward.fill").font(.title) }
                    .accessibilityLabel("Next")
                Button { player.cycleRepeat() } label: {
                    Image(systemName: player.repeatMode == .one ? "repeat.1" : "repeat").font(.title3)
                        .foregroundStyle(player.repeatMode == .off ? .secondary : Color.accentColor)
                }
                .accessibilityLabel("Repeat \(player.repeatMode.rawValue)")
            }
            .buttonStyle(.plain)

            HStack {
                if let e = player.lastError {
                    Text(e).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else if let name = cast.deviceName {
                    Text("Playing on \(name)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                CastButton().frame(width: 36, height: 36)
                RoutePicker().frame(width: 36, height: 36)
            }
            .padding(.horizontal, 24)
            Spacer(minLength: 0)
        }
        .padding(.bottom)
    }

    private var queue: some View {
        List {
            ForEach(Array(player.queue.enumerated()), id: \.offset) { i, song in
                SongRow(song: song)
                    .opacity(i < player.index ? 0.5 : 1)
                    .onTapGesture { player.skip(to: i) }
            }
            .onDelete { player.removeFromQueue(at: $0) }
            .onMove { player.moveInQueue(from: $0, to: $1) }
        }
        .listStyle(.plain)
        .environment(\.editMode, .constant(.active))
    }
}

/// AirPlay / Bluetooth output picker.
struct RoutePicker: UIViewRepresentable {
    /// Nil for the system's own colour.
    var tint: UIColor?

    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.prioritizesVideoDevices = false
        if let tint {
            v.tintColor = tint
            v.activeTintColor = tint
        }
        return v
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
