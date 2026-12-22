import Foundation
import Testing
@testable import PlayerCore

// Apple platforms only: the rule is about SwiftUI and Apple's UserDefaults, not the Linux Foundation of the CI.
#if canImport(Darwin)
/// SwiftUI (`@AppStorage`) listens to changes of `UserDefaults.standard` and takes its own lock in the thread that
/// writes. The storage writes under its lock while the main thread, inside a view body, can wait for that lock: the
/// app froze for good when a player opened during a save (found in the simulator, 21 December).
@Test func blobWritesDoNotCallTheListenersOfTheStandardDefaults() {
    final class Count: @unchecked Sendable { var n = 0 }
    let count = Count(), me = ObjectIdentifier(Thread.current), key = "test.blobs.\(UUID().uuidString)", blobs = UserDefaultsBlobs()
    let token = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: UserDefaults.standard,
                                                       queue: nil) { _ in if ObjectIdentifier(Thread.current) == me { count.n += 1 } }
    defer { NotificationCenter.default.removeObserver(token) }
    blobs.set(Data([1, 2]), forKey: key)
    let seen = UserDefaults.standard.data(forKey: key), read = blobs.data(forKey: key)
    blobs.remove(forKey: key)
    #expect(count.n == 0)
    #expect(seen == Data([1, 2]) && read == Data([1, 2]))   // the same store as before
    #expect(UserDefaults.standard.data(forKey: key) == nil)
}
#endif
