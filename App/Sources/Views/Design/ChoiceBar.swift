import SwiftUI
import PlayerCore

/// One choice out of a few, side by side: Filme / Serien of a studio page, the lists of the library.
/// „Klassisch“: text with a line under the chosen one. „Stille Bühne“: capsules like its seasons.
struct ChoiceBar<Value: Hashable>: View {
    let values: [Value]
    let selected: Value
    let title: (Value) -> String
    let focus: FocusState<Value?>.Binding
    let choose: (Value) -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: theme.stage ? StageMetrics.capsuleGap : StageMetrics.tabGap) {
            ForEach(values, id: \.self) { v in
                Button(title(v)) { if v != selected { choose(v) } }
                    .buttonStyle(StageTabStyle(selected: v == selected))
                    .focused(focus, equals: v)
                    .accessibilityAddTraits(v == selected ? .isSelected : [])
            }
        }
        // The white capsule of the focus reaches past the text.
        .padding(.vertical, Theme.Space.s)
        // Down from the menu bar: the chosen one, not the one that lies nearest.
        .defaultFocus(focus, selected, priority: .userInitiated)
    }
}
