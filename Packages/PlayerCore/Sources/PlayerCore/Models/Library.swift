import Foundation

/// The lists of the library page, in the order of its bar.
public enum LibrarySection: String, CaseIterable, Sendable, Hashable {
    case continueWatching, watchlist, history, files

    public var title: String {
        switch self {
        case .continueWatching: "Weiterschauen"
        case .watchlist: "Merkliste"
        case .history: "Verlauf"
        case .files: "TorBox"
        }
    }

    /// „Merkliste · 48“; without a number while it is unknown or nothing is there.
    public func label(count: Int?) -> String {
        guard let count, count > 0 else { return title }
        return "\(title) · \(count)"
    }
}

public enum LibrarySort: String, CaseIterable, Sendable, Hashable {
    /// The order the list comes in.
    case recent
    case title, year, rating

    public func title(in section: LibrarySection) -> String {
        switch self {
        case .recent: section == .watchlist ? "Zuletzt gemerkt" : "Zuletzt gesehen"
        case .title: "Titel A–Z"
        case .year: "Neueste zuerst"
        case .rating: "Beste Bewertung"
        }
    }

    /// Titles without a year or rating go last; equal ones keep the order of the list.
    public func apply(_ items: [MetaPreview]) -> [MetaPreview] {
        switch self {
        case .recent: return items
        case .title:
            let german = Locale(identifier: "de_DE")
            let sorted: [Int] = items.indices.sorted { a, b in
                let o = items[a].name.compare(items[b].name, options: [.caseInsensitive, .numeric], locale: german)
                return o == .orderedSame ? a < b : o == .orderedAscending
            }
            return sorted.map { items[$0] }
        case .year: return Self.descending(items) { $0.releaseInfo.flatMap { Double($0.prefix(4)) } }
        case .rating: return Self.descending(items) { $0.imdbRating.flatMap { Double($0.replacingOccurrences(of: ",", with: ".")) } }
        }
    }

    private static func descending(_ items: [MetaPreview], by value: (MetaPreview) -> Double?) -> [MetaPreview] {
        let keyed: [(offset: Int, value: Double)] = items.enumerated().map { (offset: $0.offset, value: value($0.element) ?? -1) }
        let sorted = keyed.sorted { a, b in a.value == b.value ? a.offset < b.offset : a.value > b.value }
        return sorted.map { items[$0.offset] }
    }
}
