import SwiftUI
import PlayerCore

/// Task 5.1: diagnosis switch „alte Karte“ (Einstellungen › System › Diagnose). On: the home rows draw cards as in
/// Build 4 (form from the row style, system card focus, no titles below, 350 ms expand rest), so a focus problem of
/// the new cards can be told apart on the device without going back a build. Kept for one build (plan Task 5.1).
enum CardDiagnostics {
    static let oldCardKey = "diagnose.alteKarte"
}

/// Task 5.1: how the cards of one strip look, resolved once per strip from the theme (`ThemeValues.cards`) and the
/// diagnosis switch, and handed to the cards through the environment. Equatable, so a strip pass with unchanged
/// options leaves every card's environment equal (`.equatable()` cards keep skipping).
/// The default (outside a strip: detail, person, genre pages) is `legacy`, today's system card.
struct CardStyle: Equatable {
    /// Build 4 cards (switch „alte Karte“, or outside the home rows).
    var legacy = true
    /// The diagnosis switch itself: system cards also on „Stille Bühne“.
    var oldCard = false
    /// System card style `.buttonStyle(.card)` (glow, or legacy).
    var glow = true
    var titles: LookCardTitles = .aus
    var shape: LookCardShape = .poster
    var size: LookCardSize = .mittel
    var rowTitle: LookRowTitle = .standard
    var rowSpacing: LookRowSpacing = .normal
    /// Custom focus effect (only without glow).
    var scale: CGFloat = 1
    var border: LookFocusBorder = .keiner
    var shadow: LookShadow? = nil
    var radius: CGFloat = 0
    /// Focus rest before a poster expands, and the expand transition (seconds).
    var expandRest: Double = 0.35
    var expandDuration: Double = 0.25
    var focusDuration: Double = Theme.Focus.duration

    static let legacyStyle = CardStyle()

    static func resolve(_ theme: ThemeValues, oldCard: Bool) -> CardStyle {
        guard !oldCard else { return CardStyle(oldCard: true) }
        let h = theme.cards.home
        var s = CardStyle()
        s.legacy = false
        s.glow = h.focusGlow
        s.titles = h.cardTitles
        s.shape = h.cardShape
        s.size = h.cardSize
        s.rowTitle = h.rowTitle
        s.rowSpacing = h.rowSpacing
        s.scale = LookMetrics.focusScale(h.focusScale)
        s.border = FocusHeadroom.effectiveBorder(h)
        s.shadow = LookMetrics.focusShadow(h.focusShadow)
        s.radius = LookMetrics.cornerRadius(h.corners)
        s.expandRest = LookMetrics.rest.expand
        s.expandDuration = theme.motion.expand
        s.focusDuration = theme.motion.focus
        return s
    }

    /// One `karten` line naming the options in effect (logged when it changes, `CardStyleLog`).
    var logLine: String {
        guard !legacy else { return "Karten: alte Karte (Diagnose)" }
        let focus = glow ? "Glanz" : "Skalierung \(scale), Rahmen \(border.rawValue), Schatten \(shadow == nil ? "keiner" : "an")"
        return "Karten: Form \(shape.rawValue), Größe \(size.rawValue), Titel \(titles.rawValue), "
            + "Abstände \(rowSpacing.rawValue), Reihentitel \(rowTitle.rawValue), Fokus \(focus)"
    }
}

private struct CardStyleKey: EnvironmentKey { static let defaultValue = CardStyle.legacyStyle }

extension EnvironmentValues {
    /// Task 5.1: set by `Strip` for its cards.
    var cardStyle: CardStyle {
        get { self[CardStyleKey.self] }
        set { self[CardStyleKey.self] = newValue }
    }
}

/// Task 5.1: one `karten` line per change of the card options (many strips resolve the same style).
@MainActor
enum CardStyleLog {
    private static var last: String?

    static func note(_ style: CardStyle) {
        let line = style.logLine
        guard line != last else { return }
        last = line
        RemoteLog.info("home", line)
    }
}

/// Task 5.1: the button style of a card. Glow (and legacy): the system card style. Otherwise `ThemeCardButtonStyle`
/// with scale, border, shadow and radius of the look. The branch only changes when the option changes (on the
/// settings page), never while the card holds the focus.
struct CardButtonStyleModifier: ViewModifier {
    /// Text tiles bring no picture: „Stille Bühne“ puts them on graphite (the system card has its own plate).
    var plate = false
    @Environment(\.cardStyle) private var style
    @Environment(\.theme) private var theme

    @ViewBuilder func body(content: Content) -> some View {
        if theme.stage, !style.oldCard {
            content.buttonStyle(StageCardStyle(plate: plate))
        } else if style.glow {
            content.buttonStyle(.card)
        } else {
            content.buttonStyle(ThemeCardButtonStyle(style: style))
        }
    }
}

/// Task 5.1 (D-16): focus effect of a card without glow: `focusScale` around the centre, `focusBorder` 4 pt at
/// 4 pt distance (white or accent; white when the look shows no other focus sign), `focusShadow`, `corners`.
struct ThemeCardButtonStyle: ButtonStyle {
    let style: CardStyle

    func makeBody(configuration: Configuration) -> some View {
        ThemeCardBody(label: configuration.label, pressed: configuration.isPressed, style: style)
    }
}

private struct ThemeCardBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let style: CardStyle
    /// Focus of the button this style draws.
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: style.radius, style: .continuous)
        let lifted: CGFloat = focused ? style.scale : 1
        let scale: CGFloat = pressed ? lifted * theme.focus.pressedScale : lifted
        label
            .clipShape(shape)
            .overlay { border }
            .shadow(color: .black.opacity(focused ? (style.shadow?.opacity ?? 0) : 0),
                    radius: style.shadow?.radius ?? 0, y: style.shadow?.y ?? 0)
            .scaleEffect(scale)
            .animation(style.focusDuration > 0 ? .easeOut(duration: style.focusDuration) : nil, value: focused)
            .animation(theme.motion.pressChange(pressed), value: pressed)
    }

    @ViewBuilder private var border: some View {
        if focused, style.border != .keiner {
            let width: CGFloat = LookMetrics.focusBorderWidth
            let out: CGFloat = LookMetrics.focusBorderGap + width / 2
            RoundedRectangle(cornerRadius: style.radius + out, style: .continuous)
                .stroke(style.border == .akzent ? theme.color.accent : Color.white, lineWidth: width)
                .padding(-out)
        }
    }
}

/// Outline of a card on „Stille Bühne“: 16 for posters, 18 for wide cards, or the look's own corners.
struct StageCardShape: InsettableShape {
    var radius: CGFloat?
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let r = radius ?? (rect.width > rect.height ? Theme.Stage.radius : Theme.Stage.posterRadius)
        return RoundedRectangle(cornerRadius: max(0, r - inset), style: .continuous).path(in: rect.insetBy(dx: inset, dy: inset))
    }

    func inset(by amount: CGFloat) -> StageCardShape { StageCardShape(radius: radius, inset: inset + amount) }
}

/// The one card focus of „Stille Bühne“ („Präzise Doppel-Kante“), on every page: a white edge outside the card, a black
/// channel right inside it (the edge stays sharp on a white poster too), a still sheen, a small lift. The look's
/// options go on working: no glow = no sheen, then its scale, shadow, corners and an accent-coloured edge count.
/// Nothing blurs, and only the focused card has a shadow, which does not animate.
struct StageCardStyle: ButtonStyle {
    var plate = false

    func makeBody(configuration: Configuration) -> some View {
        StageCardBody(label: configuration.label, pressed: configuration.isPressed, plate: plate)
    }
}

private struct StageCardBody<Label: View>: View {
    let label: Label
    let pressed: Bool
    let plate: Bool
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    private var scale: CGFloat {
        if theme.still { return 1 }
        if pressed { return Theme.Stage.pressedScale }
        return focused ? FocusHeadroom.stageLift(theme.cards.home).scale : 1
    }

    var body: some View {
        let home = theme.cards.home
        let shape = StageCardShape(radius: home.focusGlow ? nil : LookMetrics.cornerRadius(home.corners))
        label
            .background { if plate { theme.color.row } }
            .clipShape(shape)
            .overlay {
                ZStack {
                    if focused {
                        if home.focusGlow {
                            shape.fill(LinearGradient(colors: [.white.opacity(0.22), .clear], startPoint: .topLeading, endPoint: .center))
                        }
                        if pressed { shape.fill(.black.opacity(0.14)) }
                        shape.strokeBorder(.black.opacity(0.92), lineWidth: FocusHeadroom.stageChannel)
                        shape.inset(by: -FocusHeadroom.stageEdge)
                            .strokeBorder(!home.focusGlow && home.focusBorder == .akzent ? theme.color.accent : .white,
                                          lineWidth: FocusHeadroom.stageEdge)
                    } else {
                        shape.strokeBorder(.white.opacity(0.16), lineWidth: 1)
                    }
                }
                .allowsHitTesting(false)
            }
            .background {
                if focused, home.focusGlow || home.focusShadow != .keiner {
                    shape.fill(.black).shadow(color: .black.opacity(0.5), radius: 18, y: 10).transition(.identity)
                }
            }
            .scaleEffect(scale)
            .animation(theme.motion.focusChange(focused), value: focused)
            .animation(theme.motion.pressChange(pressed), value: pressed)
    }
}

/// Task 5.1 (D-6, D-24): a home card with its title below (`cardTitles`): „immer“ shows it, „fokus“ keeps the room
/// and fades it in on the focused card (`motion.fade`), „aus“ drops the room for the whole row. `content` is the
/// focusable card itself (focus and menu modifiers already applied), so the title never takes part in focus.
/// While the card is lifted the title moves down by the card's growth (`CardRowGeometry.titleShift`), so the lifted
/// card never covers it.
struct ThemeCard<Content: View>: View {
    let title: String
    let titleMode: LookCardTitles
    let focused: Bool
    let width: CGFloat
    let shift: CGFloat
    @ViewBuilder let content: Content
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: CardLayout.titleGap) {
            content
            if titleMode != .aus {
                CardTitleLine(title: title, width: width,
                              opacity: CardLayout.titleOpacity(titleMode, focused: focused),
                              shift: focused ? shift : 0, fade: theme.motion.fade)
            }
        }
    }
}

/// The title line below a card. Own view: only the two cards whose focus changed redraw it.
private struct CardTitleLine: View {
    let title: String
    let width: CGFloat
    let opacity: Double
    let shift: CGFloat
    let fade: Double

    var body: some View {
        Text(title).textRole(.rowTitle).lineLimit(1)
            .frame(width: width, alignment: .leading)
            .opacity(opacity)
            .offset(y: shift)
            .animation(fade > 0 ? .easeInOut(duration: fade) : nil, value: opacity)
            .animation(fade > 0 ? .easeOut(duration: min(fade, 0.22)) : nil, value: shift)
            .accessibilityHidden(true)
    }
}

/// Task 5.1: line height of the card title font (`TextRole.rowTitle`), for the title strip of `CardLayout.row`.
enum CardTitleMetrics {
    static func line(_ type: ThemeValues.TypeScale) -> CGFloat {
        let font: UIFont
        if type.isToday {
            font = UIFont.preferredFont(forTextStyle: .body)
        } else {
            let r = LookTheme.type(ThemeValues.TypeScale.tableRole(.rowTitle), scale: type.scale,
                                   character: type.character)
            font = UIFont.systemFont(ofSize: r.size)
        }
        return font.lineHeight.rounded(.up)
    }
}

/// Task 5.1: title room of one row's cards (from `CardLayout.row`), handed from `HomeRowView` to `ThemeCard`.
struct CardTitleSlot: Equatable {
    var mode: LookCardTitles
    /// Width of the title line (the card's width).
    var width: CGFloat
    /// Downward move of the title while its card is lifted.
    var shift: CGFloat
    /// Gap + one line (placeholders keep the same room).
    var strip: CGFloat
}

/// Task 5.1 (`rowTitle`): heading of a home row. „standard“ keeps today's section role (the hero collapse estimates
/// the heading from it); „dezent“ and „groß“ are the plan's type roles `sectionLabel` (27) / `sectionLarge` (44),
/// times the look's type scale and character (fix round m5). One `Text`, only its font changes with the option.
struct RowHeading: View {
    let title: String
    let size: LookRowTitle
    @Environment(\.theme) private var theme
    private var stage: Bool { theme.cards.home.stage && size == .standard }

    var body: some View {
        Text(title).font(stage ? theme.type.stage(34, .semibold) : RowHeading.font(size, theme.type))
            .tracking(stage ? 0 : RowHeading.tracking(size, theme.type))
            .foregroundStyle(theme.color.primary)
            .lineLimit(1).accessibilityAddTraits(.isHeader)
    }

    /// The plan role of a non-standard size (nil: today's `sectionTitle` role).
    static func role(_ size: LookRowTitle) -> LookTheme.Role? {
        switch size {
        case .dezent: .sectionLabel
        case .standard: nil
        case .gross: .sectionLarge
        }
    }

    static func font(_ size: LookRowTitle, _ type: ThemeValues.TypeScale) -> Font {
        guard let role = role(size) else { return type.font(.sectionTitle) }
        let r = LookTheme.type(role, scale: type.scale, character: type.character)
        return .system(size: r.size, weight: ThemeValues.TypeScale.weight(r.weight))
    }

    static func tracking(_ size: LookRowTitle, _ type: ThemeValues.TypeScale) -> CGFloat {
        guard let role = role(size) else { return type.tracking(.sectionTitle) }
        let r = LookTheme.type(role, scale: type.scale, character: type.character)
        return r.size * r.tracking
    }

    /// Line height of the heading (for `CardLayout.tallestHomeRow`; at „standard“ use `HeroCollapse.headingLine`).
    static func line(_ size: LookRowTitle, _ type: ThemeValues.TypeScale) -> CGFloat {
        guard let role = role(size) else { return 0 }
        let r = LookTheme.type(role, scale: type.scale, character: type.character)
        return UIFont.systemFont(ofSize: r.size).lineHeight.rounded(.up)
    }
}
