import SwiftUI
import UIKit

/// Fills an Apple TV (Screen Mirroring) or a plugged-in screen with the
/// slideshow, while the phone keeps its own screen.
final class ExternalDisplaySceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var model: VisualizerModel?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let model = VisualizerModel()
        self.model = model
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = UIHostingController(rootView: TVSlideshow(model: model))
        window.isHidden = false
        self.window = window
        ExternalDisplay.shared.isConnected = true
        model.start()
    }

    func sceneDidDisconnect(_ scene: UIScene) {
        model?.stop()
        model = nil
        window = nil
        ExternalDisplay.shared.isConnected = false
    }
}

@MainActor
final class ExternalDisplay: ObservableObject {
    static let shared = ExternalDisplay()
    @Published fileprivate(set) var isConnected = false
}

/// The slideshow without its controls, which stay on the phone.
private struct TVSlideshow: View {
    @ObservedObject var model: VisualizerModel
    @StateObject private var lyrics = LyricsModel()
    @ObservedObject private var player = Player.shared
    @ObservedObject private var settings = VisualizerSettings.shared
    @State private var showsTitle = false

    private var songForLyrics: Song? { settings.showsLyrics ? player.current : nil }

    var body: some View {
        GeometryReader { screen in
            let unit = screen.size.height / 100
            ZStack(alignment: .bottomLeading) {
                Color.black
                if let renderer = model.renderer { MetalView(renderer: renderer) }
                if settings.showsLyrics { LyricsOverlay(lyrics: lyrics, player: player, fontSize: unit * 9) }
                if showsTitle, let song = player.current {
                    VStack(alignment: .leading, spacing: unit) {
                        Text(song.title).font(.system(size: unit * 4.5, weight: .bold))
                        Text(song.subtitle).font(.system(size: unit * 3)).opacity(0.8)
                    }
                    .foregroundStyle(.white)
                    .shadow(radius: 8)
                    .padding(unit * 7)
                    .transition(.opacity)
                }
            }
        }
        .ignoresSafeArea()
        .task(id: songForLyrics?.id) { await lyrics.load(songForLyrics) }
        .task(id: player.current?.id) {
            withAnimation { showsTitle = true }
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { withAnimation { showsTitle = false } }
        }
        .onChange(of: player.isPlaying) { VisualizerModel.keepAwake() }
    }
}
