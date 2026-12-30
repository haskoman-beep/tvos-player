import Foundation

/// Hits of one search.
public struct SearchAnswer: Sendable, Equatable {
    public var titles: [MetaPreview]
    public var people: [CastMember]
    /// The best hit is a person: the people stand above the titles.
    public var peopleFirst: Bool

    public init(titles: [MetaPreview] = [], people: [CastMember] = [], peopleFirst: Bool = false) {
        self.titles = titles; self.people = people; self.peopleFirst = peopleFirst
    }
}

/// What the search page shows. Every search gets a token; only the newest one may set the result, so a slow answer to
/// an older text never replaces newer hits.
public struct SearchState: Sendable {
    public enum Phase: Sendable, Equatable { case idle, searching, shown, empty, failed }

    /// Shorter texts are not searched.
    public static let minimumLength = 2

    public private(set) var phase: Phase = .idle
    /// Hits on screen; those of the previous text stay while the next search runs.
    public private(set) var items: [MetaPreview] = []
    public private(set) var people: [CastMember] = []
    public private(set) var peopleFirst = false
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
        finish(token, answer: hits.map { SearchAnswer(titles: $0) })
    }

    public mutating func finish(_ token: Int, answer: SearchAnswer?) {
        guard token == serial, phase == .searching else { return }
        take(answer ?? SearchAnswer())
        phase = answer == nil ? .failed : items.isEmpty && people.isEmpty ? .empty : .shown
    }

    private mutating func take(_ a: SearchAnswer) {
        items = a.titles; people = a.people; peopleFirst = a.peopleFirst
    }

    public mutating func clear() {
        serial += 1
        text = ""
        take(SearchAnswer())
        phase = .idle
    }
}
