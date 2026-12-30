import SwiftUI
import PlayerCore

/// One choice out of a few, side by side: Filme / Serien of a studio page, the lists of the library.
/// Text with a line under the chosen one, in both looks, like the seasons of „Stille Bühne“.
struct ChoiceBar<Value: Hashable>: View {
    let values: [Value]
    let selected: Value
    let title: (Value) -> String
    let focus: FocusState<Value?>.Binding
    let choose: (Value) -> Void

    var body: some View {
        HStack(spacing: StageMetrics.tabGap) {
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
