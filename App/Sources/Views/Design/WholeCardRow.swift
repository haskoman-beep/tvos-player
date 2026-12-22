import SwiftUI
import PlayerCore

/// Horizontal row of equal cards that shows whole cards only (user decision, 22 Dec 2026), for rows that start at
/// their own leading edge (detail page). The home rows (`Strip`) run to the screen edge and have their own margins.
/// Every card carries `.wholeCard()`: it reports its width (the button style's padding belongs to it) and is hidden
/// while it does not fit into the row.
struct WholeCardRow<Cards: View>: View {
    var alignment: VerticalAlignment = .center
    let gap: CGFloat
    /// Room above and below for the lifted card.
    let padding: CGFloat
    @ViewBuilder let cards: Cards
    @State private var width: CGFloat = 0
    @State private var cardWidth: CGFloat = 0

    var body: some View {
        let whole = WholeCards(width: Double(cardWidth), gap: Double(gap))
        ScrollView(.horizontal) {
            LazyHStack(alignment: alignment, spacing: gap) { cards }
                .padding(.vertical, padding)
        }
        .scrollClipDisabled()
        .contentMargins(.trailing, CGFloat(whole.trailingMargin(container: Double(width))), for: .scrollContent)
        .scrollTargetBehavior(WholeCardScroll(whole: whole))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .environment(\.wholeCardWidth, $cardWidth)
    }
}

/// Every focus scroll of a `WholeCardRow` stops at a card start.
private struct WholeCardScroll: ScrollTargetBehavior {
    let whole: WholeCards

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        guard context.axes.contains(.horizontal) else { return }
        target.rect.origin.x = CGFloat(whole.target(proposed: Double(target.rect.minX),
                                                    current: Double(context.originalTarget.rect.minX)))
    }
}

private struct WholeCardWidthKey: EnvironmentKey { static let defaultValue: Binding<CGFloat>? = nil }

extension EnvironmentValues {
    fileprivate var wholeCardWidth: Binding<CGFloat>? {
        get { self[WholeCardWidthKey.self] }
        set { self[WholeCardWidthKey.self] = newValue }
    }
}

private struct WholeCard: ViewModifier {
    @Environment(\.wholeCardWidth) private var width

    func body(content: Content) -> some View {
        content
            .hiddenOutsideRow()
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                if let width, abs(width.wrappedValue - w) > 0.5 { width.wrappedValue = w }
            }
    }
}

extension View {
    /// Card of a `WholeCardRow`.
    func wholeCard() -> some View { modifier(WholeCard()) }

    /// Hidden while it does not fit into its horizontal scroll view as a whole (also for rows of unequal buttons).
    func hiddenOutsideRow() -> some View {
        visualEffect { content, proxy in
            let row = proxy.bounds(of: .scrollView(axis: .horizontal))
            let shown = row.map {
                WholeCards.opacity(minX: 0, maxX: Double(proxy.size.width), leading: Double($0.minX), trailing: Double($0.maxX))
            }
            return content.opacity(shown ?? 1)
        }
    }
}
