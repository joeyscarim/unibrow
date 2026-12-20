import Foundation

/// A `UserDefaults` that keeps what it's given in memory and nowhere else, so
/// a test of something saved in the app's settings leaves no file behind and
/// never sees the real ones.
nonisolated final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    private let lock = NSLock()

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { values[defaultName] }
    }

    override func set(_ value: Any?, forKey defaultName: String) {
        lock.withLock { values[defaultName] = value }
    }

    override func removeObject(forKey defaultName: String) {
        lock.withLock { values[defaultName] = nil }
    }

    override func data(forKey defaultName: String) -> Data? {
        object(forKey: defaultName) as? Data
    }

    /// What's saved under `key`, as the text it is: the stores here save JSON.
    func text(forKey key: String) -> String {
        data(forKey: key).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }
}
