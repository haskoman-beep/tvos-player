import Foundation

/// What the search page shows. Every search gets a token; only the newest one may set the result, so a slow answer to
/// an older text never replaces newer hits.
public struct SearchState: Sendable {
    public enum Phase: Sendable, Equatable { case idle, searching, shown, empty, failed }

    /// Shorter texts are not searched.
    public static let minimumLength = 2

    public private(set) var phase: Phase = .idle
    /// Hits on screen; those of the previous text stay while the next search runs.
    public private(set) var items: [MetaPreview] = []
    /// Text of the newest search (trimmed).
    public private(set) var text = ""
    private var context = ""
    private var serial = 0

    public init() {}

    /// Starts a search. `context`: what else decides the hits (profile, language). nil when there is nothing to search:
    /// the text is too short (hits are cleared), or its hits are on screen already (back from a detail page).
    public mutating func begin(text raw: String, context: String) -> Int? {
        let new = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard new.count >= Self.minimumLength else {
            clear()
            return nil
        }
        if new == text, context == self.context, phase == .shown || phase == .empty { return nil }
        text = new
        self.context = context
        phase = .searching
        serial += 1
        return serial
    }

    /// The answer to `token`; nil hits: the search failed. Ignored when a newer search or `clear` came in between.
    public mutating func finish(_ token: Int, hits: [MetaPreview]?) {
        guard token == serial, phase == .searching else { return }
        items = hits ?? []
        phase = hits == nil ? .failed : items.isEmpty ? .empty : .shown
    }

    public mutating func clear() {
        serial += 1
        text = ""
        items = []
        phase = .idle
    }
}
