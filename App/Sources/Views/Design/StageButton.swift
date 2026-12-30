import SwiftUI
import PlayerCore

/// Buttons of „Stille Bühne“ (`theme.stage`): one wide main capsule, round symbol buttons and smaller capsules beside
/// it. White filling always means focus. No blur behind them: they stand over the moving backdrop.
enum StageButtonKind {
    /// „Abspielen“, „Weiter · S1 F8“: 340 wide at least, a little lighter than the others.
    case main
    /// One symbol; its name appears below while it has the focus.
    case circle
    /// Capsule beside the main button, as high as it.
    case tall
    /// The other buttons of the app.
    case capsule
}

enum StageMetrics {
    static let height: CGFloat = 84
    static let mainWidth: CGFloat = 340
    static let gap: CGFloat = 24
    /// Between two choices of `StageTabStyle` (text to text; the focus capsule takes 24 on each side).
    static let tabGap: CGFloat = 60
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

    func makeBody(configuration: Configuration) -> some View {
        StageSurface(kind: kind, name: name, strong: kind == .main, pressed: configuration.isPressed) { configuration.label }
    }
}

/// Plate, light edge, focus and name of one button; also the plate of `ThemeButton` and `ThemeActionButtonStyle`.
struct StageSurface<Label: View>: View {
    let kind: StageButtonKind
    let name: String?
    let strong: Bool
    let pressed: Bool
    /// Text colour other than white, black in focus (destructive buttons).
    var text: Color? = nil
    @ViewBuilder let label: Label
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    private static var plate: Color { Color(red: 0.227, green: 0.227, blue: 0.235) }        // #3A3A3C
    private static var strongPlate: Color { Color(red: 0.353, green: 0.353, blue: 0.369) }  // #5A5A5E

    private var still: Bool { theme.system.reduceMotion || !theme.motion.isOn }

    private var scale: CGFloat {
        if still { return 1 }
        if pressed { return theme.focus.pressedScale }
        return focused ? (kind == .circle ? 1.08 : 1.06) : 1
    }

    var body: some View {
        sized
            .foregroundStyle(text ?? (focused ? Color.black : Color.white))
            .background { background }
            .scaleEffect(scale)
            .overlay(alignment: .bottom) { caption }
            .animation(theme.motion.gated(.easeOut(duration: focused ? 0.12 : 0.2)), value: focused)
            .animation(theme.motion.pressAnimation, value: pressed)
    }

    @ViewBuilder private var sized: some View {
        switch kind {
        case .main:
            label.font(theme.type.stage(34, .semibold)).lineLimit(1).padding(.horizontal, 40)
                .frame(minWidth: StageMetrics.mainWidth, minHeight: StageMetrics.height)
        case .circle:
            label.font(theme.type.stage(34, .semibold)).labelStyle(.iconOnly)
                .frame(width: StageMetrics.height, height: StageMetrics.height)
        case .tall:
            label.font(theme.type.stage(32, .semibold)).lineLimit(1).padding(.horizontal, 32)
                .frame(minHeight: StageMetrics.height)
        case .capsule:
            label.font(theme.type.stage(31, .semibold)).padding(.horizontal, 34).padding(.vertical, Theme.Space.s)
                .frame(minHeight: Theme.Layout.rowMinHeight)
        }
    }

    private var background: some View {
        // A label of two lines („Sofort abspielen“) keeps the corner of one line.
        let shape = RoundedRectangle(cornerRadius: StageMetrics.height / 2, style: .continuous)
        let rest = (strong ? Self.strongPlate : Self.plate).opacity(theme.system.reduceTransparency ? 1 : 0.88)
        return shape.fill(focused ? Color.white : rest)
            .overlay {
                shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.34), .white.opacity(0.1)],
                                                  startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
                    .opacity(focused ? 0 : 1)
            }
            .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: focused ? 24 : 0, y: focused ? 10 : 0)
    }

    @ViewBuilder private var caption: some View {
        if let name {
            Text(name).font(theme.type.stage(29, .regular)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.6), radius: 6)
                .fixedSize()
                .offset(y: StageMetrics.nameRoom)
                .opacity(focused ? 1 : 0)
                .accessibilityHidden(true)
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

/// A choice among few (seasons of the stage, `ChoiceBar`): text on the picture, the chosen one underlined; the focus draws the white capsule.
struct StageTabStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View { TabBody(label: configuration.label, selected: selected) }

    private struct TabBody<Label: View>: View {
        let label: Label
        let selected: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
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

/// A free picture of the stage without the system card (portraits): grows a little, white edge and shadow.
struct StagePortraitStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { PortraitBody(label: configuration.label) }

    private struct PortraitBody<Label: View>: View {
        let label: Label
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            label
                .scaleEffect(focused && !theme.system.reduceMotion && theme.motion.isOn ? 1.08 : 1, anchor: .center)
                .animation(theme.motion.focusAnimation, value: focused)
        }
    }
}

/// Soft shade under two lines of text and a bar in a picture.
struct StageCardShade: View {
    var body: some View {
        LinearGradient(stops: [.init(color: .clear, location: 0.2), .init(color: .black.opacity(0.55), location: 0.55),
                               .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom)
            .allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// White progress bar, 6 pt.
struct StageBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3))
                Capsule().fill(Color.white).frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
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
