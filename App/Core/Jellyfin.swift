import Foundation
import UIKit

/// Photos from a Jellyfin or Immich server, over the engine
/// (core/src/jellyfin.rs, core/src/immich.rs), which only connects to them
/// over https and sends a login or key nowhere but its server.
protocol PhotoService: Sendable {
    func jellyfinStart(url: String, device: String) async throws -> JellyfinCode
    /// The login once the code has been approved; nil until then.
    func jellyfinCheck(_ code: JellyfinCode) async throws -> JellyfinLogin?
    func jellyfinAlbums(_ login: JellyfinLogin) async throws -> [PhotoAlbum]
    /// Taken in `year`, if it's given.
    func jellyfinRandom(_ login: JellyfinLogin, album: String?, year: Int?) async throws -> [String]
    func jellyfinPhoto(_ login: JellyfinLogin, id: String) async throws -> Data
    func jellyfinSignOut(_ login: JellyfinLogin) async throws

    func immichAlbums(_ immich: ImmichKey) async throws -> [PhotoAlbum]
    /// Taken in `year`, if it's given.
    func immichRandom(_ immich: ImmichKey, album: String?, year: Int?) async throws -> [String]
    /// Photos like the song's title and the things its lyrics mention, leaving out `shown`.
    func immichMatches(_ immich: ImmichKey, title: String, lyrics: [String], album: String?, shown: [String]) async throws -> [String]
    func immichPhoto(_ immich: ImmichKey, id: String) async throws -> Data
}

/// A Quick Connect code to show, and what the engine needs to see whether
/// it's been approved.
struct JellyfinCode: Codable, Equatable {
    struct Waiting: Codable, Equatable {
        let url, device, deviceId, secret: String
    }
    let code: String
    let waiting: Waiting
}

/// A secret: kept in the Keychain only.
struct JellyfinLogin: Codable, Equatable {
    let url, user, device, deviceId, token: String
}

struct PhotoAlbum: Codable, Equatable, Identifiable {
    let id, name: String
}

extension EngineMusicService: PhotoService {
    func object(_ value: some Encodable) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
    }

    func jellyfinStart(url: String, device: String) async throws -> JellyfinCode {
        try await engine.call("jellyfin_start", ["url": url, "device": device], as: JellyfinCode.self)
    }
    func jellyfinCheck(_ code: JellyfinCode) async throws -> JellyfinLogin? {
        try await engine.call("jellyfin_check", ["waiting": object(code.waiting), "allowAdmin": true], as: JellyfinLogin?.self)
    }
    func jellyfinAlbums(_ login: JellyfinLogin) async throws -> [PhotoAlbum] {
        try await engine.call("jellyfin_albums", ["login": object(login)], as: [PhotoAlbum].self)
    }
    func jellyfinRandom(_ login: JellyfinLogin, album: String?, year: Int?) async throws -> [String] {
        var args: [String: Any] = ["login": try object(login)]
        if let album { args["album"] = album }
        if let year { args["year"] = year }
        return try await engine.call("jellyfin_random", args, as: [String].self)
    }
    func jellyfinPhoto(_ login: JellyfinLogin, id: String) async throws -> Data {
        let base64 = try await engine.call("jellyfin_photo", ["login": object(login), "id": id], as: String.self)
        guard let data = Data(base64Encoded: base64) else { throw EngineError(code: nil, message: "That photo couldn't be read.") }
        return data
    }
    func jellyfinSignOut(_ login: JellyfinLogin) async throws {
        _ = try await engine.call("jellyfin_sign_out", ["login": object(login)], as: Nothing.self)
    }
}

/// Signing in to Jellyfin and out again.
@MainActor
final class JellyfinAccount: ObservableObject {
    static let shared = JellyfinAccount(service: EngineMusicService.shared)

    @Published private(set) var login: JellyfinLogin?
    /// The code to approve, while there is one.
    @Published private(set) var code: String?
    @Published private(set) var connecting = false
    @Published private(set) var note: String?

    let service: PhotoService
    private let store: (JellyfinLogin?) -> Void
    private let interval: Duration

    init(service: PhotoService, load: () -> JellyfinLogin? = JellyfinAccount.saved,
         store: @escaping (JellyfinLogin?) -> Void = JellyfinAccount.save, interval: Duration = .seconds(2)) {
        self.service = service
        self.store = store
        self.interval = interval
        login = load()
    }

    nonisolated static func saved() -> JellyfinLogin? {
        Keychain.password(for: "login", service: "au.com.sharpblue.veyra.jellyfin")
            .flatMap { try? JSONDecoder().decode(JellyfinLogin.self, from: Data($0.utf8)) }
    }

    nonisolated static func save(_ login: JellyfinLogin?) {
        let service = "au.com.sharpblue.veyra.jellyfin"
        if let login, let data = try? JSONEncoder().encode(login) {
            Keychain.setPassword(String(decoding: data, as: UTF8.self), for: "login", service: service)
        } else {
            Keychain.delete(for: "login", service: service)
        }
    }

    private func set(_ new: JellyfinLogin?) {
        store(new)
        login = new
    }

    /// Gets a code and waits for it to be approved (or `cancel`).
    func signIn(to address: String) async {
        guard !connecting, code == nil else { return }
        connecting = true
        note = nil
        let started: JellyfinCode
        do {
            started = try await service.jellyfinStart(url: address, device: UIDevice.current.name)
            connecting = false
        } catch {
            connecting = false
            note = error.localizedDescription
            return
        }
        code = started.code
        var failures = 0
        while code == started.code {
            try? await Task.sleep(for: interval)
            guard code == started.code else { return }
            do {
                if let new = try await service.jellyfinCheck(started) {
                    // (Kept even if it was cancelled just now, or there'd be
                    // a login given out that nobody has.)
                    set(new)
                    code = nil
                }
                failures = 0
            } catch {
                // iOS cuts connections when Veyra is left to approve the
                // code, so one failure means nothing.
                failures += 1
                if failures == 5 || (error as? EngineError)?.code != nil {
                    note = error.localizedDescription
                    code = nil
                }
            }
        }
    }

    func cancel() { code = nil }

    func signOut() async {
        guard let old = login else { return }
        set(nil)
        do {
            try await service.jellyfinSignOut(old)
            note = nil
        } catch {
            note = "Signed out on this iPhone, but Jellyfin couldn't be told. Remove this iPhone there too, under Dashboard → Devices."
        }
    }

    /// Lets go of a login the server no longer takes.
    func failed(_ error: Error, with used: JellyfinLogin) {
        guard (error as? EngineError)?.code == 401, login == used else { return }
        set(nil)
        note = error.localizedDescription
    }
}
