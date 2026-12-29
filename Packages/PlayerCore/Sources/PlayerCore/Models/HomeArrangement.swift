import Foundation

/// Fixed order of the home page: „Weiterschauen“ first, the watchlist second, then the rows as the user arranged them.
/// Lists known to be empty are left out.
extension HomeLayout {
    /// 0: „Weiterschauen“, 1: watchlist, nil: free.
    private static func fixedPlace(_ row: HomeRow) -> Int? {
        guard case .list(let s) = row.content else { return nil }
        return switch s.kind {
        case .continueWatching: 0
        case .watchlist: 1
        default: nil
        }
    }

    public static func arranged(_ rows: [HomeRow]) -> [HomeRow] {
        (0...1).flatMap { place in rows.filter { fixedPlace($0) == place } } + rows.filter { fixedPlace($0) == nil }
    }

    /// The row can go further up: it is free and another free row stands above it.
    public func canMoveUp(_ id: UUID) -> Bool {
        let free = rows.filter { Self.fixedPlace($0) == nil }
        return free.dropFirst().contains { $0.id == id }
    }

    /// Rows without the lists whose source is in `empty`; all of them when nothing else is left (no blank page).
    public static func filled(_ rows: [HomeRow], empty: Set<String>) -> [HomeRow] {
        let out = rows.filter { row in
            guard case .list(let s) = row.content else { return true }
            return !empty.contains(s.id)
        }
        return out.isEmpty ? rows : out
    }

    /// Row that takes the focus when the focused one left the page: the one after it, else the one before.
    /// nil: it is still there.
    public static func neighbour<ID: Hashable>(of focused: ID, old: [ID], new: [ID]) -> ID? {
        guard !new.contains(focused), let at = old.firstIndex(of: focused) else { return nil }
        let left = Set(new)
        return old[(at + 1)...].first(where: left.contains) ?? old[..<at].last(where: left.contains)
    }
}

extension RowItems {
    /// A row keeps at least this many cards, even if some of them stand further up already.
    public static let onceMinimum = 6

    /// A list above a row and how many of its titles are shown (nil: all).
    public struct Above: Sendable, Equatable {
        public let source: CatalogSource
        public let shown: Int?
    }

    /// The lists above `row`. None for a ranked row: without a title its numbers would be wrong.
    public static func sourcesAbove(_ row: UUID, rows: [HomeRow]) -> [Above] {
        guard let at = rows.firstIndex(where: { $0.id == row }), rows[at].style != .top10 else { return [] }
        return rows[..<at].compactMap { r in
            guard case .list(let s) = r.content else { return nil }
            return Above(source: s, shown: r.style == .top10 ? 10 : nil)
        }
    }

    /// `items` without the titles that already stand in a row above (`above`). Order stays, and so does the
    /// title `keeping` (`rowKey` of the card focused last).
    public static func once(_ items: [MetaPreview], above: [MetaPreview], keeping: String? = nil) -> [MetaPreview] {
        guard !above.isEmpty else { return items }
        let keys = Set(above.flatMap(titleKeys))
        let repeated = items.map { $0.rowKey != keeping && !keys.isDisjoint(with: titleKeys($0)) }
        var spare = onceMinimum - repeated.filter { !$0 }.count
        return zip(items, repeated).compactMap { item, again in
            guard again else { return item }
            spare -= 1
            return spare >= 0 ? item : nil
        }
    }

    /// Type and id; across services (IMDb and TMDB numbers) type, name and year.
    private static func titleKeys(_ m: MetaPreview) -> [String] {
        guard let year = m.releaseInfo?.prefix(4), year.count == 4 else { return [m.rowKey] }
        return [m.rowKey, "\(m.type)|\(m.name.lowercased())|\(year)"]
    }
}

/// Frames of the rows by the place that drew them. „Stille Bühne“ draws the first row in a stack of its own; when
/// another row becomes the first one, both copies report for a moment and the old one last.
public struct HomeRowPlaces<ID: Hashable & Sendable>: Sendable {
    public enum Place: Sendable {
        /// The stack of the first row.
        case head
        /// The list below it.
        case list
        /// One list for all rows.
        case whole
    }

    private var head: (id: ID, span: HomeRowSpan)?
    private var list: [ID: HomeRowSpan] = [:]
    private var first: ID?

    public init() {}

    public mutating func report(_ id: ID, _ span: HomeRowSpan, from place: Place) {
        switch place {
        case .head: head = (id, span)
        case .list: list[id] = span
        case .whole: head = nil; list[id] = span
        }
    }

    /// The rows now shown, in order.
    public mutating func ordered(_ ids: [ID]) {
        first = ids.first
        let shown = Set(ids)
        list = list.filter { shown.contains($0.key) && !($0.key == first && head?.id == first) }
    }

    public func span(_ id: ID) -> HomeRowSpan? {
        if id == first, let head, head.id == id { return head.span }
        return list[id]
    }
}
