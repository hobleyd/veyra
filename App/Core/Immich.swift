import Foundation

/// An Immich server and its API key, as the engine wants them
/// (core/src/immich.rs). The key is a secret: kept in the Keychain only.
struct ImmichKey: Codable, Equatable {
    let url: String
    let key: String

    private static let service = "au.com.sharpblue.veyra.immich"

    /// The key saved for Immich, or "" if there isn't one.
    nonisolated static func savedKey() -> String {
        Keychain.password(for: "key", service: service) ?? ""
    }

    nonisolated static func save(key: String) {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            Keychain.delete(for: "key", service: service)
        } else {
            Keychain.setPassword(key, for: "key", service: service)
        }
    }
}

extension EngineMusicService {
    private func photoData(_ base64: String) throws -> Data {
        guard let data = Data(base64Encoded: base64) else { throw EngineError(code: nil, message: "That photo couldn't be read.") }
        return data
    }

    func immichAlbums(_ immich: ImmichKey) async throws -> [PhotoAlbum] {
        try await engine.call("immich_albums", ["immich": object(immich)], as: [PhotoAlbum].self)
    }

    func immichRandom(_ immich: ImmichKey, album: String?, year: Int?) async throws -> [String] {
        var args: [String: Any] = ["immich": try object(immich)]
        if let album { args["album"] = album }
        if let year { args["year"] = year }
        return try await engine.call("immich_random", args, as: [String].self)
    }

    func immichMatches(_ immich: ImmichKey, title: String, lyrics: [String], album: String?, shown: [String]) async throws -> [String] {
        var args: [String: Any] = ["immich": try object(immich), "title": title, "lyrics": lyrics, "shown": shown]
        if let album { args["album"] = album }
        return try await engine.call("immich_matches", args, as: [String].self)
    }

    func immichPhoto(_ immich: ImmichKey, id: String) async throws -> Data {
        try photoData(try await engine.call("immich_photo", ["immich": object(immich), "id": id], as: String.self))
    }

    /// What to search a photo library for, to go with a song (core/src/song_words.rs).
    func songWords(title: String, lyrics: [String]) async throws -> SongWords {
        try await engine.call("song_words", ["title": title, "lyrics": lyrics], as: SongWords.self)
    }
}

/// A song's tidied title, and the things its lyrics mention that a photo could show.
struct SongWords: Codable, Equatable {
    let title: String?
    let words: [String]
}
