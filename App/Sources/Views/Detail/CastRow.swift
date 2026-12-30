import SwiftUI
import PlayerCore

/// Task 5.3 (`detail.cast`): the cast of a title.
/// - `kreise`: round portrait 150×150, the name below in up to two lines (meta), 26 apart.
/// - `karten`: card 170 wide with a portrait 170×220 (rounded), name and role.
/// - `text`: one line „Mit A, B, C“ (meta, not focusable; the people stay reachable through the other styles).
/// - `aus`: nothing (the caller drops the header too).
/// A portrait or card opens the person's page, as before.
struct CastRow: View {
    let cast: [CastMember]
    let style: LookCast
    /// Search: the best hit comes first, so the row is entered there and not on the portrait below the wide field.
    var entersAtStart = false
    @FocusState private var person: Int?
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme

    var body: some View {
        switch style {
        case .kreise: portraits(circles: true)
        case .karten: portraits(circles: false)
        case .text: line
        case .aus: EmptyView()
        }
    }

    @ViewBuilder private var line: some View {
        if let text = DetailLook.castLine(cast.map(\.name)) {
            Text(text)
                .textRole(.rowDetail)
                .lineLimit(1)
                .frame(maxWidth: Theme.Layout.contentMaxWidth, alignment: .leading)
        }
    }

    private func portraits(circles: Bool) -> some View {
        let stage = theme.stage && circles
        let spacing: CGFloat = stage ? 70 : circles ? 26 : theme.space.m
        // Tile style lifts by `focus.tileScale`; the vertical room keeps tile and shadow out of the next row.
        return WholeCardRow(alignment: .top, gap: spacing, padding: Theme.Focus.tileRowPadding) {
            ForEach(cast) { c in
                let portrait = Button { navigate(.person(id: c.id, name: c.name)) } label: {
                    if stage { StagePortrait(member: c) } else { CastPortrait(member: c, circle: circles) }
                }
                if stage {
                    portrait.buttonStyle(StagePortraitStyle()).focused($person, equals: c.id).wholeCard()
                } else {
                    portrait.buttonStyle(ThemeTileButtonStyle()).focused($person, equals: c.id).wholeCard()
                }
            }
        }
        .modifier(EntersAt(focus: $person, id: entersAtStart ? cast.first?.id : nil))
    }
}

private struct EntersAt: ViewModifier {
    let focus: FocusState<Int?>.Binding
    let id: Int?

    @ViewBuilder func body(content: Content) -> some View {
        if let id { content.defaultFocus(focus, id, priority: .userInitiated) } else { content }
    }
}

/// „Stille Bühne“: a free round portrait, the name below on the picture.
private struct StagePortrait: View {
    let member: CastMember
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    var body: some View {
        let side = StageMetrics.portrait
        VStack(spacing: Theme.Space.m) {
            RemoteImage(url: member.photo, maxPixels: 400)
                .frame(width: side, height: side)
                .clipShape(Circle())
                .overlay { if member.photo == nil { Text(String(member.name.prefix(1))).font(theme.type.stage(60, .semibold)) } }
                .overlay { Circle().strokeBorder(.white, lineWidth: 4).opacity(focused ? 1 : 0) }
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, y: 10)
            Text(member.name).font(theme.type.stage(29, focused ? .semibold : .regular)).lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.center)
                .frame(width: side + 50)
                .foregroundStyle(.white.opacity(focused ? 1 : 0.65))
        }
        .frame(width: side)
        .foregroundStyle(.white)
    }
}

/// One portrait of `CastRow` (circle or card).
private struct CastPortrait: View {
    let member: CastMember
    let circle: Bool
    @Environment(\.theme) private var theme

    private static let circleSide: CGFloat = 150
    private static let cardWidth: CGFloat = 170
    private static let cardHeight: CGFloat = 220

    var body: some View {
        VStack(spacing: theme.space.xs) {
            picture
            // Two lines, always reserved: names break instead of ending in „…“, and all tiles stay equally high.
            Text(member.name).textRoleInRow(.rowDetail).lineLimit(2, reservesSpace: true).multilineTextAlignment(.center)
            if !circle, let role = member.role {
                Text(role).font(theme.type.font(.badge)).foregroundStyle(theme.color.secondary).lineLimit(1)
            }
        }
        .frame(width: circle ? Self.circleSide : Self.cardWidth)
    }

    @ViewBuilder private var picture: some View {
        if circle {
            RemoteImage(url: member.photo, maxPixels: 320)
                .frame(width: Self.circleSide, height: Self.circleSide)
                .clipShape(Circle())
                .overlay { initial }
        } else {
            RemoteImage(url: member.photo, maxPixels: 460)
                .frame(width: Self.cardWidth, height: Self.cardHeight)
                .clipShape(RoundedRectangle(cornerRadius: theme.radius.row, style: .continuous))
                .overlay { initial }
        }
    }

    @ViewBuilder private var initial: some View {
        if member.photo == nil { Text(String(member.name.prefix(1))).font(theme.type.font(.sectionTitle)) }
    }
}
