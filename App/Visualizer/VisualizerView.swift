import MetalKit
import SwiftUI

/// What the slideshow screen holds on to while it's open.
@MainActor
final class VisualizerModel: ObservableObject {
    /// Nil if Metal couldn't start.
    private(set) var renderer: VisualizerRenderer?
    /// Set when the listener has said no to photos: cover art shows instead.
    @Published private(set) var photosDenied = false

    private let player = Player.shared
    private let photos = PhotoSource()
    private var opening: Task<Void, Never>?
    /// The slideshows that are up: the phone's, a TV's, or both.
    private static var open = Set<ObjectIdentifier>()

    init() {
        renderer = try? VisualizerRenderer(player: player, settings: .shared) { [weak self] in
            await self?.nextPicture()
        }
    }

    func start() {
        Self.open.insert(ObjectIdentifier(self))
        player.tapState.analysing.store(1, ordering: .relaxed)
        Self.keepAwake()
        guard opening == nil else { return }
        opening = Task {
            let choice = PhotoSource.Choice.current
            if choice.place.includesIPhone {
                let allowed = await PhotoSource.requestAccess()
                photosDenied = !allowed && (choice.place == .iPhone || choice.login == nil)
            }
            photos.open(choice)
        }
    }

    func stop() {
        Self.open.remove(ObjectIdentifier(self))
        if Self.open.isEmpty { player.tapState.analysing.store(0, ordering: .relaxed) }
        Self.keepAwake()
    }

    /// Keeps the screen on, but only while there's music to watch.
    static func keepAwake() {
        UIApplication.shared.isIdleTimerDisabled = !open.isEmpty && Player.shared.isPlaying
    }

    /// The next photo, or the song's cover when there are no photos.
    private func nextPicture() async -> CGImage? {
        guard let opening else { return nil }
        await opening.value
        if let photo = await photos.next() { return photo }
        guard let song = player.current,
              let cover = await Artwork.image(path: song.coverPath, url: song.coverUrl) else { return nil }
        return await PhotoSource.upright(cover)
    }
}

/// Photos from the library, full screen, with effects that follow the music.
/// Tap for the controls.
struct VisualizerView: View {
    @StateObject private var model = VisualizerModel()
    @StateObject private var lyrics = LyricsModel()
    @ObservedObject private var player = Player.shared
    @ObservedObject private var settings = VisualizerSettings.shared
    @ObservedObject private var cast = CastController.shared
    @ObservedObject private var tv = ExternalDisplay.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var showControls = true
    /// Bumped by every touch of the controls, to put off hiding them.
    @State private var touches = 0

    /// A TV that's showing the lyrics does the finding of them too.
    private var showsLyrics: Bool { settings.showsLyrics && !cast.showsPhotos && !tv.isConnected }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let renderer = model.renderer {
                MetalView(renderer: renderer)
                    .ignoresSafeArea()
                    .onTapGesture {
                        touches += 1
                        withAnimation { showControls.toggle() }
                    }
                    .accessibilityHidden(true)
            } else {
                ContentUnavailableView("Can't Show the Slideshow", systemImage: "photo.on.rectangle.angled",
                                       description: Text("The graphics couldn't be started on this iPhone."))
            }
            if showsLyrics { LyricsOverlay(lyrics: lyrics, player: player) }
            if showControls || voiceOver || model.renderer == nil {
                controls.transition(.opacity)
            }
        }
        .environment(\.colorScheme, .dark)
        .statusBarHidden(!showControls)
        .persistentSystemOverlays(showControls ? .automatic : .hidden)
        .task(id: touches) {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { withAnimation { showControls = false } }
        }
        // Starts again when the song changes, and stops when this closes.
        .task(id: showsLyrics ? player.current?.id : nil) {
            await lyrics.load(showsLyrics ? player.current : nil)
        }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .onChange(of: player.isPlaying) { VisualizerModel.keepAwake() }
        .onChange(of: settings.effect) { touches += 1 }
        .onChange(of: settings.intensity) { touches += 1 }
    }

    private var lyricsNote: String? {
        switch lyrics.status {
        case .looking: "Finding lyrics…"
        case .generating: "Generating lyrics…"
        case .unavailable: "No lyrics"
        case .idle, .ready: nil
        }
    }

    private var controls: some View {
        VStack(spacing: 16) {
            HStack {
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .overPhoto()
                Spacer()
                if showsLyrics, let note = lyricsNote {
                    Text(note).font(.footnote).foregroundStyle(.secondary)
                }
                CastButton(tint: .white).overPhoto()
                RoutePicker(tint: .white).overPhoto()
                Toggle("Lyrics", systemImage: settings.showsLyrics ? "quote.bubble.fill" : "quote.bubble", isOn: $settings.showsLyrics)
                    .toggleStyle(.button)
                    .buttonStyle(.plain)
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .overPhoto()
            }
            Spacer()
            VStack(spacing: 14) {
                if model.photosDenied {
                    Button("Showing cover art. Allow photos in Settings.") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .font(.footnote)
                }
                if let song = player.current {
                    VStack(spacing: 2) {
                        Text(song.title).font(.headline).lineLimit(1)
                        Text(song.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                HStack(spacing: 40) {
                    Button("Previous", systemImage: "backward.fill") { touches += 1; player.previous() }
                    Button(player.isPlaying ? "Pause" : "Play", systemImage: player.isPlaying ? "pause.fill" : "play.fill") {
                        touches += 1
                        player.togglePlayPause()
                    }
                    .font(.largeTitle)
                    Button("Next", systemImage: "forward.fill") { touches += 1; player.next() }
                }
                .labelStyle(.iconOnly)
                .font(.title2)
                HStack {
                    Picker("Effect", selection: $settings.effect) {
                        ForEach(VisualizerEffect.allCases) { Text($0.name).tag($0) }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                    Slider(value: $settings.intensity, in: 0...1) {
                        Text("Effect strength")
                    } minimumValueLabel: {
                        Image(systemName: "circle.dotted")
                    } maximumValueLabel: {
                        Image(systemName: "sparkles")
                    }
                }
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 24))
        }
        .foregroundStyle(.white)
        .padding()
    }
}

private extension View {
    /// A dark disc behind a button, so it shows up on any photo. (A see-through
    /// material takes on the photo's colours, and bright ones drown the icon.)
    func overPhoto() -> some View {
        frame(width: 44, height: 44)
            .background(.black.opacity(0.6), in: Circle())
            .overlay(Circle().strokeBorder(.white.opacity(0.35)))
    }
}

struct MetalView: UIViewRepresentable {
    let renderer: VisualizerRenderer

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = VisualizerRenderer.Pipelines.screenFormat
        view.preferredFramesPerSecond = 60
        view.delegate = renderer
        return view
    }

    func updateUIView(_ view: MTKView, context: Context) {}
}

extension View {
    /// Presents the slideshow, and with "Open When Music Plays" on, opens it
    /// as music starts. `active` is false while another screen that also has
    /// this is on top, so only one of them opens it.
    func photoSlideshow(isPresented: Binding<Bool>, active: Bool = true) -> some View {
        modifier(PhotoSlideshow(isPresented: isPresented, active: active))
    }
}

private struct PhotoSlideshow: ViewModifier {
    @Binding var isPresented: Bool
    let active: Bool
    @ObservedObject private var player = Player.shared

    func body(content: Content) -> some View {
        content
            .fullScreenCover(isPresented: $isPresented) { VisualizerView() }
            .onChange(of: player.isPlaying) { _, playing in
                // Not when the car or the lock screen started it.
                guard playing, active, VisualizerSettings.shared.opensWithMusic,
                      UIApplication.shared.applicationState == .active,
                      // Nor when it's already on a TV.
                      !CastController.shared.showsPhotos, !ExternalDisplay.shared.isConnected else { return }
                isPresented = true
            }
    }
}

/// Settings → Photo Slideshow.
struct VisualizerSettingsView: View {
    @ObservedObject private var settings = VisualizerSettings.shared
    @State private var albums: [PhotoSource.Album] = []
    @State private var allowed = PhotoSource.isAllowed

    var body: some View {
        Form {
            Section {
                Toggle("Open When Music Plays", isOn: $settings.opensWithMusic)
            } footer: {
                Text("Fills the screen with your photos when you start playing something, and keeps the screen on while it plays. You can also open it from Now Playing.")
            }

            Section {
                Picker("Show", selection: $settings.photoPlace) {
                    ForEach(PhotoPlace.allCases) { Text($0.name).tag($0) }
                }
                if settings.photoPlace.includesIPhone {
                    if allowed {
                        Picker("iPhone album", selection: $settings.albumID) {
                            Text("All Photos").tag(String?.none)
                            ForEach(albums) { Text($0.name).tag(String?.some($0.id)) }
                        }
                    } else {
                        Button("Allow Photos…") { Task { await allow() } }
                    }
                }
                Picker("Change photo", selection: $settings.secondsPerPhoto) {
                    ForEach(VisualizerSettings.photoLengths, id: \.self) { Text("Every \($0) seconds").tag($0) }
                }
            } header: {
                Text("Photos")
            } footer: {
                Text("Photos change on the beat. The iPhone's own stay on it, unless you play to a Chromecast or Apple TV: then they're sent straight to it, and not kept there.")
            }

            if settings.photoPlace.includesJellyfin { JellyfinSection() }
            if settings.photoPlace.includesImmich { ImmichSection() }

            Section {
                Picker("Match the Song", selection: $settings.photoMatch) {
                    ForEach(PhotoMatch.allCases) { Text($0.name).tag($0) }
                }
            } footer: {
                switch settings.photoMatch {
                case .off:
                    Text("Photos come at random.")
                case .words where settings.photoPlace.includesImmich:
                    Text("Immich's smart search finds photos like the song's title and the things its lyrics mention, such as the sea or a church. They take turns with random ones.")
                case .words where settings.photoPlace.includesIPhone && PhwotoIndex.exists:
                    Text("The iPhone's photos of the things the song's title and lyrics mention, such as the sea or a dog, found in the index Phwoto keeps. They take turns with random ones.")
                case .words where settings.photoPlace.includesIPhone:
                    Text("iOS doesn't let apps search your photos by what's in them, so Veyra uses the index that the Phwoto app builds. Install Phwoto and let it scan your photos; until then these come at random.")
                case .words:
                    Text("Jellyfin can't search photos by what's in them, so these come at random. Choose Immich or This iPhone above, or The Song's Year.")
                case .year:
                    Text("Photos taken the year the song came out, or random ones if there are none from then.")
                }
            }

            Section {
                Toggle("Show Lyrics", isOn: $settings.showsLyrics)
            } header: {
                Text("Lyrics")
            } footer: {
                Text("Veyra looks each song up once on LRCLIB, a free public lyrics database, which is sent its title, artist, album and length. If it isn't there and the song is downloaded, the iPhone writes the lyrics down by listening to the file. Those are marked auto-generated, and will have mistakes. Lyrics are kept on the iPhone.")
            }

            Section {
                Picker("Effect", selection: $settings.effect) {
                    ForEach(VisualizerEffect.allCases) { Text($0.name).tag($0) }
                }
                LabeledContent("Strength") {
                    Slider(value: $settings.intensity, in: 0...1) { Text("Effect strength") }
                }
            } header: {
                Text("Effects")
            } footer: {
                Text("Surprise Me gives each photo a different effect. The effects pulse and shift colour with the music; turn the strength down if you're sensitive to that. Reduce Motion in the iPhone's settings calms them too.")
            }
        }
        .navigationTitle("Photo Slideshow")
        .onAppear { refresh() }
        .onChange(of: settings.opensWithMusic) { _, on in
            // Ask now, rather than in the middle of the first song.
            if on, settings.photoPlace.includesIPhone { Task { await PhotoSource.requestAccess(); refresh() } }
        }
    }

    private func refresh() {
        allowed = PhotoSource.isAllowed
        albums = PhotoSource.albums()
        // An album deleted since would leave the picker with nothing chosen.
        if allowed, let id = settings.albumID, !albums.contains(where: { $0.id == id }) { settings.albumID = nil }
    }

    /// iOS only asks once; after a no, the only way is its Settings app.
    private func allow() async {
        let granted = await PhotoSource.requestAccess()
        refresh()
        if !granted, let url = URL(string: UIApplication.openSettingsURLString) { await UIApplication.shared.open(url) }
    }
}
