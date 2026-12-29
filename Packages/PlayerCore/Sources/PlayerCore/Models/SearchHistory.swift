import Foundation

/// The last searches of a profile, newest first (start view of the search page). Kept on the device only. The page adds
/// a text when a hit was opened or the keyboard's search key found something, so half typed words do not end up here.
public struct SearchHistory: Sendable, Equatable {
    public static let limit = 5

    public private(set) var texts: [String]

    /// Stored texts, checked again: trimmed, no duplicates, at most `limit`.
    public init(_ stored: [String] = []) {
        texts = []
        for t in stored.reversed() { add(t) }
    }

    /// Puts `raw` first. The same text in another spelling of upper and lower case moves up instead of standing twice.
    public mutating func add(_ raw: String) {
        let new = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new.count >= SearchState.minimumLength else { return }
        texts.removeAll { $0.caseInsensitiveCompare(new) == .orderedSame }
        texts.insert(new, at: 0)
        if texts.count > Self.limit { texts.removeLast(texts.count - Self.limit) }
    }
}
