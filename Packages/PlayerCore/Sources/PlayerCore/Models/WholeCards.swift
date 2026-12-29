import Foundation

/// Rows show whole cards only (user decision, 22 Dec 2026): the row always stops with a card on the title line, and a
/// card that does not fit on the screen is hidden. Positions are content coordinates, 0 = start of the row.
public struct WholeCards: Sendable, Equatable {
    /// Rows of equal cards: width of one; ranked rows: every card with its numeral.
    private enum Cards: Sendable, Equatable { case even(Double), each([Double]) }
    private let cards: Cards
    private let gap: Double
    /// How far a focused card grows past its edge (`.card` style): a scroll left by no more than that is only the
    /// lift of a card that already stands whole, or of the revealed one.
    private var lift: Double = 0

    public init(width: Double, gap: Double, lift: Double = 0) { cards = .even(width); self.gap = gap; self.lift = min(lift, gap) }
    public init(widths: [Double], gap: Double) { cards = .each(widths); self.gap = gap }

    /// Closer than this counts as the same position (points).
    static let slack: Double = 1

    /// Where the row stops for a focus scroll to `proposed`: moving right at the next card start (the focused card
    /// stays whole), moving left at the start of the revealed card.
    public func target(proposed: Double, current: Double) -> Double {
        if proposed > current + FocusScrollTarget.directionSlack { return start(atOrAfter: proposed) ?? proposed }
        if proposed < current - FocusScrollTarget.directionSlack { return start(atOrBefore: proposed + lift) }
        return proposed
    }

    /// Width of the whole cards that fit into `room`, at the row's end (sets the trailing margin, so the last stop is
    /// a card start too). At least one card.
    public func visibleWidth(room: Double) -> Double {
        switch cards {
        case .even(let w):
            guard w > 0 else { return room }
            let n = max(1, ((room + gap) / (w + gap)).rounded(.down))
            return n * (w + gap) - gap
        case .each(let widths):
            guard let last = widths.last else { return room }
            var sum = last
            for w in widths.dropLast().reversed() {
                guard sum + gap + w <= room else { break }
                sum += gap + w
            }
            return sum
        }
    }

    /// Room behind the last card of a row `container` wide, so its last stop is a card start too.
    public func trailingMargin(container: Double) -> Double {
        container > 0 ? max(0, container - visibleWidth(room: container)) : 0
    }

    private func start(atOrAfter x: Double) -> Double? {
        switch cards {
        case .even(let w):
            guard w + gap > 0 else { return nil }
            return max(0, ((x - Self.slack) / (w + gap)).rounded(.up) * (w + gap))
        case .each: return starts.first { $0 >= x - Self.slack }
        }
    }

    private func start(atOrBefore x: Double) -> Double {
        switch cards {
        case .even(let w):
            guard w + gap > 0 else { return x }
            return max(0, ((x + Self.slack) / (w + gap)).rounded(.down) * (w + gap))
        case .each: return starts.last { $0 <= x + Self.slack } ?? 0
        }
    }

    private var starts: [Double] {
        guard case .each(let widths) = cards else { return [] }
        var x = 0.0
        return widths.map { w in defer { x += w + gap }; return x }
    }

    // MARK: visibility

    /// Opacity of a hidden card: not to be seen, but above UIKit's limit (0.01), so the focus can still move to it.
    public static let hidden: Double = 0.011
    /// A card fades out over this distance past the edge.
    static let fade: Double = 40

    public static func opacity(minX: Double, maxX: Double, leading: Double, trailing: Double) -> Double {
        let over = max(leading - minX, maxX - trailing, 0)
        return over <= slack ? 1 : max(hidden, 1 - over / fade)
    }

    /// The card is on the screen as a whole.
    public static func fits(minX: Double, maxX: Double, leading: Double, trailing: Double) -> Bool {
        max(leading - minX, maxX - trailing) <= slack
    }
}
