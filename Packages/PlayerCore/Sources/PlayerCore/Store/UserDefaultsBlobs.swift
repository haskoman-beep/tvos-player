import Foundation

/// UserDefaults of the app as key-value store for `TieredBlobStorage`.
public struct UserDefaultsBlobs: KeyValueBlobs, @unchecked Sendable {
    /// An instance of its own on the same data: a write informs the listeners of the instance written to, and SwiftUI
    /// listens to `.standard`. It would take its lock inside the write, which happens under the lock of the storage;
    /// a view body that reads the storage then waits for good.
    private let defaults: UserDefaults
    private let domain: String?

    public init(domain: String? = Bundle.main.bundleIdentifier) {
        defaults = UserDefaults()
        self.domain = domain
    }

    public func data(forKey key: String) -> Data? { defaults.data(forKey: key) }
    public func set(_ data: Data, forKey key: String) { defaults.set(data, forKey: key) }
    public func remove(forKey key: String) { defaults.removeObject(forKey: key) }
    public func keys(withPrefix prefix: String) -> [String] {
        guard let domain, let d = defaults.persistentDomain(forName: domain) else { return [] }
        return d.keys.filter { $0.hasPrefix(prefix) }
    }
}
