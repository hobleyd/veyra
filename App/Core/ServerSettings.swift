import Foundation
import Security

/// The AirSonic server and account. The address and username live in
/// UserDefaults; the password in the Keychain, readable after the first
/// unlock so CarPlay can sync and stream with the phone locked in a pocket.
struct ServerSettings: Equatable {
    static let defaultURL = "https://airsonic.sharpblue.com.au"
    static let defaultUsername = "david.hobley"

    var url: String
    var username: String
    var password: String

    var isComplete: Bool { !url.isEmpty && !username.isEmpty && !password.isEmpty }

    static func load() -> ServerSettings {
        #if DEBUG
        // For the simulator and tools/mock_airsonic.py:
        //   SIMCTL_CHILD_VEYRA_DEBUG_SERVER=http://127.0.0.1:4041 xcrun simctl launch booted au.com.sharpblue.veyra
        let env = ProcessInfo.processInfo.environment
        if let url = env["VEYRA_DEBUG_SERVER"] {
            return ServerSettings(url: url, username: env["VEYRA_DEBUG_USER"] ?? "mock",
                                  password: env["VEYRA_DEBUG_PASSWORD"] ?? "mock")
        }
        #endif
        let d = UserDefaults.standard
        let username = d.string(forKey: "server.username") ?? defaultUsername
        return ServerSettings(
            url: d.string(forKey: "server.url") ?? defaultURL,
            username: username,
            password: Keychain.password(for: username) ?? ""
        )
    }

    func save() {
        let d = UserDefaults.standard
        let old = d.string(forKey: "server.username")
        if let old, old != username { Keychain.delete(for: old) }
        d.set(url, forKey: "server.url")
        d.set(username, forKey: "server.username")
        Keychain.setPassword(password, for: username)
    }
}

enum Keychain {
    private static let service = "au.com.sharpblue.veyra.airsonic"

    static func password(for account: String) -> String? {
        guard !account.isEmpty else { return nil }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    static func setPassword(_ password: String, for account: String) {
        guard !account.isEmpty else { return }
        delete(for: account)
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(password.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        SecItemAdd(item as CFDictionary, nil)
    }

    static func delete(for account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
