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
    /// Growth of the focused card past its edge when the button style reports it (`.card`).
    var lift: CGFloat = 0
    @ViewBuilder let cards: Cards
    @State private var width: CGFloat = 0
    @State private var cardWidth: CGFloat = 0

    var body: some View {
        let whole = WholeCards(width: Double(cardWidth), gap: Double(gap), lift: Double(lift))
        ScrollView(.horizontal) {
            LazyHStack(alignment: alignment, spacing: gap) { cards }
                .padding(.vertical, padding)
        }
        .scrollClipDisabled()
        .contentMargins(.trailing, CGFloat(whole.trailingMargin(container: Double(width))), for: .scrollContent)
        .scrollTargetBehavior(WholeCardScroll(whole: whole))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .environment(\.wholeCardWidth, $cardWidth)
        .focusRow()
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

/// A row as one focus target: up and down enter it even when none of its cards lies straight above or below, and
/// never on a hidden card (`hiddenOutsideRow`); those can only be reached from inside the row.
private struct FocusRow: ViewModifier {
    @FocusState private var inside: Bool

    func body(content: Content) -> some View {
        content
            .environment(\.focusInRow, inside)
            .focusSection()
            .focused($inside)
    }
}

private struct FocusInRowKey: EnvironmentKey { static let defaultValue = true }

extension EnvironmentValues {
    fileprivate var focusInRow: Bool {
        get { self[FocusInRowKey.self] }
        set { self[FocusInRowKey.self] = newValue }
    }
}

private struct HiddenOutsideRow: ViewModifier {
    @Environment(\.focusInRow) private var focusInRow
    @State private var fits = true

    func body(content: Content) -> some View {
        content
            .visualEffect { content, proxy in
                let row = proxy.bounds(of: .scrollView(axis: .horizontal))
                let shown = row.map {
                    WholeCards.opacity(minX: 0, maxX: Double(proxy.size.width), leading: Double($0.minX), trailing: Double($0.maxX))
                }
                return content.opacity(shown ?? 1)
            }
            .onGeometryChange(for: Bool.self) { proxy in
                guard let row = proxy.bounds(of: .scrollView(axis: .horizontal)) else { return true }
                return WholeCards.fits(minX: 0, maxX: Double(proxy.size.width), leading: Double(row.minX), trailing: Double(row.maxX))
            } action: { fits = $0 }
            // The focus engine takes even a fully transparent card; only a disabled one is skipped.
            .disabled(!fits && !focusInRow)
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
    func hiddenOutsideRow() -> some View { modifier(HiddenOutsideRow()) }

    /// Horizontal scroll view of the detail page as one focus target (`FocusRow`); `WholeCardRow` has it already.
    func focusRow() -> some View { modifier(FocusRow()) }
}
