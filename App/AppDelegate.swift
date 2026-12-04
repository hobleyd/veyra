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
                                            as: Int.self)
        }
        // VEYRA_DEBUG_PLAY=1 plays what's downloaded; =album:<id> streams that album from the server.
        if let what = ProcessInfo.processInfo.environment["VEYRA_DEBUG_PLAY"] {
            Task { @MainActor in
                if what.hasPrefix("album:") {
                    let id = String(what.dropFirst(6))
                    if let a = try? await Engine.shared.call("album", ["id": id], as: AlbumDetail.self) { Player.shared.play(a.songs) }
                } else if let songs = try? await Engine.shared.call("lib_songs", as: [Song].self) {
                    Player.shared.play(songs)
                }
            }
        }
        #endif
        _ = Player.shared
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
