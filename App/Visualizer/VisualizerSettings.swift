import Combine
import Foundation

/// Where the slideshow's photos come from.
enum PhotoPlace: String, CaseIterable, Identifiable {
    // (`both` is the iPhone and Jellyfin, as it was before there was Immich.)
    case iPhone, jellyfin, both, immich
    var id: Self { self }
    var name: String {
        switch self {
        case .iPhone: "This iPhone"
        case .jellyfin: "Jellyfin"
        case .both: "iPhone and Jellyfin"
        case .immich: "Immich"
        }
    }
    var includesIPhone: Bool { self == .iPhone || self == .both }
    var includesJellyfin: Bool { self == .jellyfin || self == .both }
    var includesImmich: Bool { self == .immich }
}

/// Which photos go with the song that's playing.
enum PhotoMatch: String, CaseIterable, Identifiable {
    case off, words, year
    var id: Self { self }
    var name: String {
        switch self {
        case .off: "Off"
        case .words: "Title and Lyrics"
        case .year: "The Song's Year"
        }
    }
}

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

    @Published var photoPlace: PhotoPlace {
        didSet { defaults.set(photoPlace.rawValue, forKey: "visualizer.photoPlace") }
    }
    /// The Jellyfin library or album to show; nil for all photos.
    @Published var jellyfinAlbum: String? {
        didSet { defaults.set(jellyfinAlbum, forKey: "visualizer.jellyfinAlbum") }
    }
    /// The address last typed. (The login has its own copy.)
    @Published var jellyfinAddress: String {
        didSet { defaults.set(jellyfinAddress, forKey: "visualizer.jellyfinAddress") }
    }

    /// The Immich server's address. (Its key is in the Keychain.)
    @Published var immichAddress: String {
        didSet { defaults.set(immichAddress, forKey: "visualizer.immichAddress") }
    }
    /// The Immich album to show; nil for all photos.
    @Published var immichAlbum: String? {
        didSet { defaults.set(immichAlbum, forKey: "visualizer.immichAlbum") }
    }
    @Published var photoMatch: PhotoMatch {
        didSet { defaults.set(photoMatch.rawValue, forKey: "visualizer.photoMatch") }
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
        photoPlace = defaults.string(forKey: "visualizer.photoPlace").flatMap(PhotoPlace.init) ?? .iPhone
        jellyfinAlbum = defaults.string(forKey: "visualizer.jellyfinAlbum")
        jellyfinAddress = defaults.string(forKey: "visualizer.jellyfinAddress") ?? ""
        showsLyrics = defaults.object(forKey: "visualizer.lyrics") as? Bool ?? true
        immichAddress = defaults.string(forKey: "visualizer.immichAddress") ?? ""
        immichAlbum = defaults.string(forKey: "visualizer.immichAlbum")
        photoMatch = defaults.string(forKey: "visualizer.photoMatch").flatMap(PhotoMatch.init) ?? .off
    }
}
