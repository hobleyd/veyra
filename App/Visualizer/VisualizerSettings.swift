import Combine
import Foundation

/// The photo slideshow's settings, kept in UserDefaults.
@MainActor
final class VisualizerSettings: ObservableObject {
    static let shared = VisualizerSettings()

    static let photoLengths = [5, 10, 20, 30, 60]

    private let defaults: UserDefaults

    /// Whether the slideshow opens by itself when music starts.
    @Published var opensWithMusic: Bool {
        didSet { defaults.set(opensWithMusic, forKey: "visualizer.opensWithMusic") }
    }
    @Published var effect: VisualizerEffect {
        didSet { defaults.set(effect.rawValue, forKey: "visualizer.effect") }
    }
    /// How strong the effects are, 0...1.
    @Published var intensity: Double {
        didSet { defaults.set(intensity, forKey: "visualizer.intensity") }
    }
    @Published var secondsPerPhoto: Int {
        didSet { defaults.set(secondsPerPhoto, forKey: "visualizer.secondsPerPhoto") }
    }
    /// The Photos album to show (its local identifier); nil for all photos.
    @Published var albumID: String? {
        didSet { defaults.set(albumID, forKey: "visualizer.album") }
    }

    /// Whether to show lyrics, which looks songs up on LRCLIB.
    @Published var showsLyrics: Bool {
        didSet { defaults.set(showsLyrics, forKey: "visualizer.lyrics") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        opensWithMusic = defaults.bool(forKey: "visualizer.opensWithMusic")
        effect = defaults.string(forKey: "visualizer.effect").flatMap(VisualizerEffect.init) ?? .surprise
        intensity = defaults.object(forKey: "visualizer.intensity") as? Double ?? 0.7
        secondsPerPhoto = defaults.object(forKey: "visualizer.secondsPerPhoto") as? Int ?? 10
        albumID = defaults.string(forKey: "visualizer.album")
        showsLyrics = defaults.object(forKey: "visualizer.lyrics") as? Bool ?? true
    }
}
