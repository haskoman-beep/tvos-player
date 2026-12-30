import SwiftUI
import PlayerCore

/// Buttons of „Stille Bühne“ (`theme.stage`): one wide main capsule, round symbol buttons and smaller capsules beside
/// it. White filling always means focus. No blur behind them: they stand over the moving backdrop.
enum StageButtonKind {
    /// „Abspielen“, „Weiter · S1 F8“: 340 wide at least.
    case main
    /// One symbol; its name appears below while it has the focus.
    case circle
    /// Capsule beside the main button, as high as it.
    case tall
    /// Small round button below the player's timeline.
    case mini
    /// The other buttons of the app.
    case capsule
}

enum StageMetrics {
    static let height: CGFloat = 84
    static let mini: CGFloat = 52
    static let mainWidth: CGFloat = 340
    static let gap: CGFloat = 24
    /// Between two choices of `StageTabStyle` in „Klassisch“ (text to text; the focus capsule takes 24 on each side).
    static let tabGap: CGFloat = 60
    /// Between two capsules of `StageTabStyle` on the stage.
    static let capsuleGap: CGFloat = 16
    /// Room below a button row for the name of the focused round button.
    static let nameRoom: CGFloat = 46
    /// Heading of a section to its row, and the row to the next heading.
    static let headingGap: CGFloat = 28
    static let sectionGap: CGFloat = 72
    static let cardRadius: CGFloat = 22
    /// Card of an episode (four in a row).
    static let episode = CGSize(width: 396, height: 223)
    static let portrait: CGFloat = 180
}

struct StageButtonStyle: ButtonStyle {
    let kind: StageButtonKind
    /// Name of a round button.
    var name: String? = nil
    /// Its state is on („Gemerkt“, „Gesehen“): inner ring and a heavier symbol.
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        StageSurface(kind: kind, name: name, active: active, pressed: configuration.isPressed) { configuration.label }
    }
}

/// Plate, light edge, focus and name of one button; also the plate of `ThemeButton` and `ThemeActionButtonStyle`.
struct StageSurface<Label: View>: View {
    let kind: StageButtonKind
    let name: String?
    /// One of several choices, the chosen one.
    var chosen = false
    var active = false
    let pressed: Bool
    /// Text colour other than white, black in focus (destructive buttons).
    var text: Color? = nil
    @ViewBuilder let label: Label
    @Environment(\.isFocused) private var focused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.theme) private var theme

    /// The small row takes no focus while the picture has it (`disabled`); that is no disabled look.
    private var enabled: Bool { isEnabled || kind == .mini }

    private var scale: CGFloat {
        if theme.still { return 1 }
        if pressed { return Theme.Stage.pressedScale }
        return focused ? (kind == .circle || kind == .mini ? 1.08 : 1.045) : 1
    }

    private var foreground: Color {
        if !enabled, !focused { return Theme.Stage.disabledText }
        return text ?? (focused ? Theme.Stage.ink : .white)
    }

    var body: some View {
        sized
            .foregroundStyle(foreground)
            .symbolRenderingMode(.monochrome)
            .monospacedDigit()
            .background { background }
            .scaleEffect(scale)
            .overlay(alignment: .bottom) { caption }
            .animation(theme.motion.focusChange(focused), value: focused)
            .animation(theme.motion.pressChange(pressed), value: pressed)
    }

    @ViewBuilder private var sized: some View {
        switch kind {
        case .main:
            label.font(theme.type.stage(30, .semibold)).lineLimit(1).padding(.horizontal, 40)
                .frame(minWidth: StageMetrics.mainWidth, minHeight: StageMetrics.height)
        case .circle:
            label.font(theme.type.stage(34, active ? .semibold : .medium)).labelStyle(.iconOnly)
                .frame(width: StageMetrics.height, height: StageMetrics.height)
        case .mini:
            label.font(theme.type.stage(24, active ? .semibold : .medium)).labelStyle(.iconOnly)
                .frame(width: StageMetrics.mini, height: StageMetrics.mini)
        case .tall:
            label.font(theme.type.stage(30, .semibold)).lineLimit(1).padding(.horizontal, 32)
                .frame(minHeight: StageMetrics.height)
        case .capsule:
            label.font(theme.type.stage(30, .semibold)).padding(.horizontal, 34).padding(.vertical, Theme.Space.s)
                .frame(minHeight: Theme.Layout.rowMinHeight)
        }
    }

    private var background: some View {
        // A label of two lines („Sofort abspielen“) keeps the corner of one line.
        let shape = RoundedRectangle(cornerRadius: StageMetrics.height / 2, style: .continuous)
        let rest: Theme.Stage = !enabled ? .disabled : chosen ? .tabChosen : kind == .circle ? .round : .control
        return StagePlate(shape: shape, rest: theme.plate(rest), focused: focused, pressed: pressed, edgeWidth: 1.2,
                          edgeTop: 0.30, edgeBottom: 0.10)
            .overlay {
                if active {
                    shape.strokeBorder(focused ? Theme.Stage.ink : .white.opacity(0.9), lineWidth: 2.5)
                        .padding(focused ? 5 : 0)
                } else if chosen, !focused {
                    shape.strokeBorder(.white.opacity(0.65), lineWidth: 1.5)
                }
            }
    }

    @ViewBuilder private var caption: some View {
        if let name {
            Text(name).font(theme.type.stage(27, .semibold)).foregroundStyle(.white)
                .fixedSize()
                .padding(.horizontal, 18).padding(.vertical, 4)
                .background(theme.plate(.caption), in: Capsule())
                .overlay { StageEdge(shape: Capsule()) }
                .offset(y: StageMetrics.nameRoom + 4)
                .opacity(focused ? 1 : 0)
                .accessibilityHidden(true)
        }
    }
}

/// Text of a main or tall button with its symbol, the symbol sized to the text. The triangle of „play“ carries its weight
/// on the left, so it stands a little to the right of its geometric centre.
struct StageLabel: View {
    let symbol: String
    let text: String
    @Environment(\.theme) private var theme

    init(_ text: String, symbol: String) { self.text = text; self.symbol = symbol }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: symbol).font(theme.type.stage(26, .semibold))
                .offset(x: symbol == "play.fill" ? 1.5 : 0)
                .accessibilityHidden(true)
            Text(text)
        }
    }
}

extension ThemeValues.TypeScale {
    /// Fixed size of the stage, times the look's type scale.
    func stage(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        .system(size: size * stageFactor, weight: weight)
    }

    /// 1 at the preset's type scale.
    var stageFactor: CGFloat {
        LookTheme.type(.body, scale: scale, character: .neutral).size
            / LookTheme.type(.body, scale: .standard, character: .neutral).size
    }
}

/// A choice among few (seasons, `ChoiceBar`). „Klassisch“: text, the chosen one underlined, the focus draws the white
/// capsule. „Stille Bühne“: a graphite capsule each, so no text lies bare on a bright picture.
struct StageTabStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View { TabBody(label: configuration.label, selected: selected, pressed: configuration.isPressed) }

    private struct TabBody<Label: View>: View {
        let label: Label
        let selected: Bool
        let pressed: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            if theme.stage { capsule } else { classic }
        }

        private var capsule: some View {
            label.font(theme.type.stage(30, selected ? .semibold : .medium)).monospacedDigit().lineLimit(1)
                .foregroundStyle(focused ? Theme.Stage.ink : .white)
                .padding(.horizontal, 26).padding(.vertical, 8)
                // Reaches past the line, which keeps its height (the episodes below keep their place).
                .background {
                    StagePlate(shape: Capsule(), rest: theme.plate(selected ? .tabChosen : .tab), focused: focused,
                               pressed: pressed, edge: !selected, edgeTop: 0.16, edgeBottom: 0.16)
                        .overlay { if selected, !focused { Capsule().strokeBorder(.white.opacity(0.65), lineWidth: 1.5) } }
                        .padding(.vertical, -5)
                }
                .scaleEffect(theme.still ? 1 : pressed ? Theme.Stage.pressedScale : focused ? 1.05 : 1)
                .animation(theme.motion.focusChange(focused), value: focused)
                .animation(theme.motion.pressChange(pressed), value: pressed)
        }

        private var classic: some View {
            label.font(theme.type.stage(31, .semibold)).lineLimit(1)
                .foregroundStyle(focused ? Color.black : Color.white.opacity(selected ? 1 : 0.65))
                .padding(.vertical, 8)
                .overlay(alignment: .bottom) {
                    Capsule().fill(Color.white).frame(height: 4).opacity(selected && !focused ? 1 : 0)
                }
                // The capsule reaches past the text, the text keeps its place.
                .background { Capsule().fill(Color.white).padding(.horizontal, -24).padding(.vertical, -4).opacity(focused ? 1 : 0) }
                .animation(theme.motion.gated(.easeOut(duration: 0.12)), value: focused)
        }
    }
}

/// Label of a season chip: a tick before the name of a finished season, a short bar of fixed width below a begun one.
/// The bar lies in the padding of the capsule, so every chip has the same height.
struct SeasonChipLabel: View {
    let title: String
    let progress: SeasonProgress
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    static let bar = CGSize(width: 92, height: 3.5)

    var body: some View {
        HStack(spacing: 10) {
            if progress == .complete {
                Image(systemName: ActionSymbol.seen(true)).font(theme.type.stage(22, .semibold)).accessibilityHidden(true)
            }
            Text(title)
        }
        .overlay(alignment: .bottom) {
            if case .started(let share) = progress {
                ZStack(alignment: .leading) {
                    Capsule().fill(focused ? Color.black.opacity(0.22) : Color.white.opacity(0.28))
                    Capsule().fill(focused ? Theme.Stage.ink : .white)
                        .frame(width: max(Self.bar.height * 2, Self.bar.width * CGFloat(share)))
                }
                .frame(width: Self.bar.width, height: Self.bar.height)
                .offset(y: 6)
                .accessibilityHidden(true)
            }
        }
    }
}

/// A free picture of the stage without the system card (portraits): grows a little, white edge and shadow.
struct StagePortraitStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PortraitBody(label: configuration.label, pressed: configuration.isPressed) }

    private struct PortraitBody<Label: View>: View {
        let label: Label
        let pressed: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            label
                .brightness(pressed ? -0.1 : 0)
                .scaleEffect(theme.still ? 1 : pressed ? Theme.Stage.pressedScale : focused ? 1.08 : 1, anchor: .center)
                .animation(theme.motion.pressChange(pressed), value: pressed)
                .animation(theme.motion.focusChange(focused), value: focused)
        }
    }
}

/// Soft shade under two lines of text and a bar in a picture. It is steep where the first line begins (58 %): white
/// text keeps 4.5:1 there even on snow.
struct StageCardShade: View {
    var tone: Color = .black
    /// A title of two lines starts higher.
    var tall = false

    var body: some View {
        LinearGradient(stops: [.init(color: tone.opacity(0), location: tall ? 0.14 : 0.38), .init(color: tone.opacity(0.24), location: tall ? 0.28 : 0.46),
                               .init(color: tone.opacity(0.68), location: tall ? 0.44 : 0.58), .init(color: tone.opacity(0.9), location: 1)],
                       startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// White progress bar, 5 pt, on a dark track with a hairline: readable on bright and dark pictures.
struct StageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.black.opacity(0.55))
                Capsule().fill(Color.white).frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
                Capsule().strokeBorder(Color.white.opacity(0.4), lineWidth: 0.5)
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }
}

/// Heading of a section (detail page, library, person); on the stage 34 semibold like the home rows.
struct SectionHeading: View {
    let title: String
    @Environment(\.theme) private var theme

    var body: some View {
        if theme.stage {
            Text(title).font(theme.type.stage(34, .semibold)).foregroundStyle(.white).accessibilityAddTraits(.isHeader)
        } else {
            Text(title).textRole(.sectionTitle).accessibilityAddTraits(.isHeader)
        }
    }
}
