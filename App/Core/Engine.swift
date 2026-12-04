import Foundation

/// An error the Rust engine reported.
struct EngineError: LocalizedError {
    let code: Int?
    let message: String
    var errorDescription: String? { message }
}

/// Stands in for "no result" in `Engine.call`.
struct Nothing: Decodable {
    init() {}
    init(from decoder: Decoder) throws {}
}

/// The Rust engine (core/). One per process; every call is a method name plus
/// JSON arguments, run off the main thread because it blocks on the network.
final class Engine: @unchecked Sendable {
    static let shared = Engine()

    /// Where the database, music and covers live. Application Support, so
    /// iOS doesn't purge it like Caches; kept out of iCloud backups because
    /// it can all be downloaded again.
    let dataDir: URL
    private let core: OpaquePointer?
    let openError: String?
    private let queue = DispatchQueue(label: "veyra.engine", qos: .userInitiated, attributes: .concurrent)

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var dir = support.appendingPathComponent("Veyra", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? dir.setResourceValues(values)
        dataDir = dir

        var error: UnsafeMutablePointer<CChar>?
        let handle = vy_open(dir.path, &error)
        if let error {
            openError = String(cString: error)
            vy_string_free(error)
        } else {
            openError = handle == nil ? "The library couldn't be opened." : nil
        }
        core = handle
    }

    private struct Envelope<T: Decodable>: Decodable {
        struct Failure: Decodable {
            let code: Int?
            let message: String
        }
        let value: T
        enum Keys: String, CodingKey { case ok, error }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            if let failure = try c.decodeIfPresent(Failure.self, forKey: .error) {
                throw EngineError(code: failure.code, message: failure.message)
            }
            if T.self == Nothing.self {
                value = Nothing() as! T
            } else {
                value = try c.decode(T.self, forKey: .ok)
            }
        }
    }

    /// Calls the engine synchronously. Prefer the async `call`.
    func callSync<T: Decodable>(_ method: String, _ args: [String: Any] = [:], as: T.Type = T.self) throws -> T {
        guard let core else { throw EngineError(code: nil, message: openError ?? "engine not open") }
        let json = try JSONSerialization.data(withJSONObject: args)
        let argString = String(data: json, encoding: .utf8) ?? "{}"
        guard let out = vy_call(core, method, argString) else {
            throw EngineError(code: nil, message: "no reply from the engine")
        }
        defer { vy_string_free(out) }
        let data = Data(bytes: out, count: strlen(out))
        do {
            return try JSONDecoder().decode(Envelope<T>.self, from: data).value
        } catch let e as EngineError {
            throw e
        } catch {
            throw EngineError(code: nil, message: "Couldn't read the engine's answer to \(method): \(error)")
        }
    }

    func call<T: Decodable>(_ method: String, _ args: [String: Any] = [:], as type: T.Type = T.self) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                cont.resume(with: Result { try self.callSync(method, args, as: T.self) })
            }
        }
    }

    func run(_ method: String, _ args: [String: Any] = [:]) async throws {
        _ = try await call(method, args, as: Nothing.self)
    }

    /// A path saved by an older install points into a container iOS has since
    /// moved; this finds the same file under the current one.
    func resolveLocal(_ path: String?) -> URL? {
        guard let path else { return nil }
        if FileManager.default.fileExists(atPath: path) { return URL(fileURLWithPath: path) }
        guard let range = path.range(of: "/Veyra/") else { return nil }
        let moved = dataDir.appendingPathComponent(String(path[range.upperBound...]))
        return FileManager.default.fileExists(atPath: moved.path) ? moved : nil
    }

    /// Hands the saved server and password to the engine.
    func configure(from settings: ServerSettings) {
        _ = try? callSync("configure", [
            "url": settings.url,
            "username": settings.username,
            "password": settings.password,
        ], as: Nothing.self)
    }
}
