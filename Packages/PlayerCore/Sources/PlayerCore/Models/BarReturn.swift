import Foundation

/// The way back from the top tab bar. The Menu button leads from any row to the bar while the list stays where it is;
/// the focus engine then takes whatever lies nearest below the bar, which is a row scrolled out above the visible one.
/// While the bar holds the focus, and until a row has it again, everything above the row the focus came from is out of
/// reach, so „down“ leads there (and to the card that row remembers).
/// With the focus in a row the one above it stays within reach and those further up do not: a lazy list drops a row
/// that is scrolled out, and „up“ would jump over it to the first row, which is always loaded.
public struct BarReturn<Row: Hashable & Sendable>: Sendable, Equatable {
    private enum Place: Sendable { case page, bar, between }

    /// The row the focus was in last; nil: the button row, or no row yet.
    private var last: Row?
    private var place = Place.page

    public init() {}

    public mutating func focused(row: Row) { last = row; place = .page }
    public mutating func focusedButtons() { last = nil; place = .page }

    public mutating func bar(entered: Bool) {
        if entered { place = .bar } else if place == .bar { place = last == nil ? .page : .between }
    }

    /// The page is covered or another tab is shown; the row stays remembered.
    public mutating func pageLeft() { place = .page }

    /// The row that has to get the focus: it left the bar and has not reached a row yet (tvOS stops on an invisible
    /// filler of a focus section first).
    public var returning: Row? { place == .between ? last : nil }

    /// The row that has the focus; nil in the bar, on the buttons and on the way back.
    public var focusedRow: Row? { place == .page ? last : nil }

    /// `order`: the rows of the page from the top. A row that left the page blocks nothing.
    public func isBlocked(row: Row, order: [Row]) -> Bool {
        guard let last, let goal = order.firstIndex(of: last), let i = order.firstIndex(of: row) else { return false }
        return i < (place == .page ? goal - 1 : goal)
    }

    public func blocksButtons(order: [Row]) -> Bool {
        guard place != .page, let last else { return false }
        return order.contains(last)
    }
}
