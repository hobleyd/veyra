import UIKit
import XCTest
@testable import Veyra

/// Answers in order from a script; the last answer repeats.
private final class FakePhotoService: PhotoService, @unchecked Sendable {
    var checks: [Result<JellyfinLogin?, Error>] = []
    var photoError: Error?
    var signOutError: Error?
    private(set) var askedFor: [String?] = []
    private(set) var signedOut: [JellyfinLogin] = []

    func jellyfinStart(url: String, device: String) async throws -> JellyfinCode {
        JellyfinCode(code: "246810", waiting: .init(url: url, device: device, deviceId: "d", secret: "s"))
    }
    func jellyfinCheck(_ code: JellyfinCode) async throws -> JellyfinLogin? {
        try (checks.count > 1 ? checks.removeFirst() : checks[0]).get()
    }
    func jellyfinAlbums(_ login: JellyfinLogin) async throws -> [PhotoAlbum] { [] }
    func jellyfinRandom(_ login: JellyfinLogin, album: String?, year: Int?) async throws -> [String] {
        askedFor.append(album)
        return ["a", "b"]
    }
    func jellyfinPhoto(_ login: JellyfinLogin, id: String) async throws -> Data {
        if let photoError { throw photoError }
        return await MainActor.run {
            UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).jpegData(withCompressionQuality: 0.8) { $0.fill(CGRect(x: 0, y: 0, width: 8, height: 4)) }
        }
    }
    func jellyfinSignOut(_ login: JellyfinLogin) async throws {
        signedOut.append(login)
        if let signOutError { throw signOutError }
    }
    func immichAlbums(_ immich: ImmichKey) async throws -> [PhotoAlbum] { [] }
    func immichRandom(_ immich: ImmichKey, album: String?, year: Int?) async throws -> [String] { [] }
    func immichMatches(_ immich: ImmichKey, title: String, lyrics: [String], album: String?, shown: [String]) async throws -> [String] { [] }
    func immichPhoto(_ immich: ImmichKey, id: String) async throws -> Data { Data() }
}

@MainActor
final class JellyfinTests: XCTestCase {
    private let login = JellyfinLogin(url: "https://j", user: "Lounge", device: "iPhone", deviceId: "d", token: "t")
    private let service = FakePhotoService()
    private var kept: JellyfinLogin?

    private func makeAccount(_ saved: JellyfinLogin? = nil) -> JellyfinAccount {
        kept = saved
        return JellyfinAccount(service: service, load: { saved }, store: { [unowned self] in kept = $0 }, interval: .milliseconds(1))
    }

    func testSignsInOnceTheCodeIsApproved() async {
        // (One lost connection on the way.)
        service.checks = [.success(nil), .failure(EngineError(code: nil, message: "offline")), .success(nil), .success(login)]
        let account = makeAccount()
        await account.signIn(to: "j")
        XCTAssertEqual(account.login, login)
        XCTAssertEqual(kept, login)
        XCTAssertNil(account.code)
        XCTAssertNil(account.note)
    }

    func testStopsWhenTheCodeRunsOut() async {
        service.checks = [.failure(EngineError(code: 404, message: "ran out"))]
        let account = makeAccount()
        await account.signIn(to: "j")
        XCTAssertNil(account.login)
        XCTAssertNil(account.code)
        XCTAssertEqual(account.note, "ran out")
    }

    func testSigningOutForgetsTheLoginEvenOffline() async {
        service.signOutError = EngineError(code: nil, message: "offline")
        let account = makeAccount(login)
        await account.signOut()
        XCTAssertNil(account.login)
        XCTAssertNil(kept)
        XCTAssertEqual(service.signedOut, [login])
        XCTAssertNotNil(account.note)
    }

    func testShowsPhotosFromTheAlbumPicked() async {
        let photos = PhotoSource(account: makeAccount(login))
        photos.open(.init(place: .jellyfin, jellyfinAlbum: "zoo", login: login))
        let photo = await photos.next()
        XCTAssertEqual(photo.map { $0.width > $0.height }, true)
        XCTAssertEqual(service.askedFor, ["zoo"])
    }

    func testLetsGoOfALoginTheServerRefuses() async {
        service.photoError = EngineError(code: 401, message: "signed out")
        let account = makeAccount(login)
        let photos = PhotoSource(account: account)
        photos.open(.init(place: .jellyfin, login: login))
        let photo = await photos.next()
        XCTAssertNil(photo)
        XCTAssertNil(account.login)
        XCTAssertNil(kept)
    }

    /// The real engine refuses before anything is sent.
    func testTheEngineOnlySignsInOverHttps() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("veyra-jellyfin-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let service = EngineMusicService(engine: Engine(dataDir: dir))
        do {
            _ = try await service.jellyfinStart(url: "http://192.168.1.10:8096", device: "iPhone")
            XCTFail("signed in over http")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("https"))
        }
        // The login crosses to the engine as it expects it.
        do {
            _ = try await service.jellyfinAlbums(JellyfinLogin(url: "http://192.168.1.10", user: "u", device: "d", deviceId: "i", token: "t"))
            XCTFail("sent a login over http")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("https"))
        }
    }
}
