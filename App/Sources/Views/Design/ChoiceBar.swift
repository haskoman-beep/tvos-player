import SwiftUI
import PlayerCore

/// One choice out of a few, side by side: Filme / Serien of a studio page, the lists of the library.
struct ChoiceBar<Value: Hashable>: View {
    let values: [Value]
    let selected: Value
    let title: (Value) -> String
    let focus: FocusState<Value?>.Binding
    let choose: (Value) -> Void

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            ForEach(values, id: \.self) { v in
                Button { if v != selected { choose(v) } } label: {
                    HStack(spacing: Theme.Space.xs) {
                        if v == selected { Image(systemName: "checkmark") }
                        Text(title(v))
                    }
                }
                .buttonStyle(ThemeActionButtonStyle(selected: v == selected))
                .focused(focus, equals: v)
                .accessibilityAddTraits(v == selected ? .isSelected : [])
            }
        }
        // Focus lift and shadow of the buttons.
        .padding(.vertical, Theme.Space.s)
        // Down from the menu bar: the chosen one, not the one that lies nearest.
        .defaultFocus(focus, selected, priority: .userInitiated)
    }
}
