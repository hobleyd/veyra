import AVFoundation
import CarPlay
import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
    ) -> Bool {
        // Everything both scenes need is set up here, because CarPlay can
        // launch the app without the phone scene ever connecting.
        URLCache.shared = URLCache(memoryCapacity: 32 << 20, diskCapacity: 512 << 20)
        Player.configureAudioSession()
        Engine.shared.configure(from: ServerSettings.load())
        #if DEBUG
        // e.g. VEYRA_DEBUG_SYNC="playlist:p1,album:al3,smart:3" (smart list 3 is the 80s preset)
        for entry in (ProcessInfo.processInfo.environment["VEYRA_DEBUG_SYNC"] ?? "").split(separator: ",") {
            let parts = entry.split(separator: ":").map(String.init)
            guard parts.count == 2 else { continue }
            _ = try? Engine.shared.callSync("sync_add", ["kind": parts[0], "ref": parts[1], "name": "\(parts[0]) \(parts[1])"],
                                            as: Int.self)  // (synchronous on purpose: before the first sync starts)
        }
        // VEYRA_DEBUG_RESUME=1 presses play on the restored queue (as a
        // driver would), and =next presses play then skips once.
        if let resume = ProcessInfo.processInfo.environment["VEYRA_DEBUG_RESUME"] {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(2))
                print("[veyra] restored \(Player.shared.current?.title ?? "nothing") at \(Int(Player.shared.elapsed))s, cycle \(Player.shared.state.cycleKey ?? "-")")
                Player.shared.resume()
                if resume == "next" {
                    try? await Task.sleep(for: .seconds(6))
                    Player.shared.next()
                }
            }
        }
        // VEYRA_DEBUG_PLAY=1 plays what's downloaded (as the library's shuffle
        // cycle); =album:<id> streams that album from the server, in order.
        if let what = ProcessInfo.processInfo.environment["VEYRA_DEBUG_PLAY"] {
            let music = EngineMusicService.shared
            Task { @MainActor in
                if ProcessInfo.processInfo.environment["VEYRA_DEBUG_LEVELLING"] == "0" { Player.shared.setLevelling(false) }
                if ProcessInfo.processInfo.environment["VEYRA_DEBUG_LEVELLING"] == "1" { Player.shared.setLevelling(true) }
                if what.hasPrefix("song:") {
                    let id = String(what.dropFirst(5))
                    if let song = try? await music.librarySongs().first(where: { $0.id == id }) {
                        Player.shared.play([song], from: .album)
                    }
                } else if what.hasPrefix("album:") {
                    if let a = try? await music.album(id: String(what.dropFirst(6))) { Player.shared.play(a.songs, from: .album) }
                } else if let songs = try? await music.librarySongs() {
                    Player.shared.play(songs, from: .cycle(Collection.library))
                }
            }
        }
        #endif
        _ = Player.shared
        CastController.shared.start()
        SyncMonitor.shared.autoStart()
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if connectingSceneSession.role == .carTemplateApplication {
            let config = UISceneConfiguration(name: "CarPlay", sessionRole: connectingSceneSession.role)
            config.sceneClass = CPTemplateApplicationScene.self
            config.delegateClass = CarPlaySceneDelegate.self
            return config
        }
        if connectingSceneSession.role == .windowExternalDisplayNonInteractive {
            let config = UISceneConfiguration(name: "TV", sessionRole: connectingSceneSession.role)
            config.delegateClass = ExternalDisplaySceneDelegate.self
            return config
        }
        let config = UISceneConfiguration(name: "Phone", sessionRole: connectingSceneSession.role)
        config.delegateClass = PhoneSceneDelegate.self
        return config
    }
}

final class PhoneSceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        window.rootViewController = HostingController()
        window.tintColor = UIColor(named: "AccentColor")
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillEnterForeground(_ scene: UIScene) {
        SyncMonitor.shared.refresh()
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        Task { @MainActor in Player.shared.save(force: true) }
    }
}
