import SwiftUI
import PlayerCore

/// Task 5.3: the brand colours of the rating sources, as tokens (only the source name is coloured, never a foreign
/// logo). Moved here from `InfoBadges`, which forwards to it.
enum RatingColors {
    static let imdb = ThemeValues.rgb(0xF5C518)
    static let letterboxd = ThemeValues.rgb(0x00E054)
    static let trakt = ThemeValues.rgb(0xED1C24)
    static let tmdb = ThemeValues.rgb(0x01D1D9)

    /// Colour of the source name; unknown sources in the text colour.
    static func brand(_ source: String) -> Color {
        switch source {
        case "imdb": imdb
        case "letterboxd": letterboxd
        case "trakt": trakt
        case "tmdb": tmdb
        default: Theme.Palette.primary
        }
    }

    /// The small dot of „Stille Bühne“: also for the sources that have no coloured name.
    static func dot(_ source: String) -> Color {
        switch source {
        case "tomatoes": ThemeValues.rgb(0xE5533D)
        case "popcorn": ThemeValues.rgb(0xE0A93B)
        case "metacritic": ThemeValues.rgb(0x6FB04F)
        case "myanimelist": ThemeValues.rgb(0x5B82D6)
        default: brand(source)
        }
    }

    static func shortName(_ r: RatingBadge) -> String {
        switch r.source {
        case "tomatoes": "RT"
        case "popcorn": "RT Publikum"
        default: r.spokenSource
        }
    }
}

/// Task 5.3 (`detail.ratingStyle`): the ratings of a title in one of three forms.
/// - `symbole`: symbol (or brand name) plus number per source (`ThemeBadge(rating:)`, today's row).
/// - `text`: one meta line „IMDb 7,9   Tomatometer 92 %   Trakt 81 %“ (`DetailLook.ratingLine`).
/// - `kacheln`: a tile per source, the source small on top (white 60 %), the value below; surface white 10 %,
///   inner spacing 10/16, radius 12, at least 110 wide.
/// The row never wraps; the caller drops ratings that do not fit (`ViewThatFits`).
struct RatingRow: View {
    let ratings: [RatingBadge]
    let style: LookRatingStyle
    @Environment(\.theme) private var theme

    var body: some View {
        switch style {
        case .symbole: symbols
        case .text: line
        case .kacheln: tiles
        }
    }

    private var symbols: some View {
        HStack(spacing: theme.stage ? theme.space.xs : theme.space.m) {
            ForEach(ratings) { ThemeBadge(rating: $0, brandColor: RatingColors.brand($0.source)) }
        }
    }

    @ViewBuilder private var line: some View {
        if let text = DetailLook.ratingLine(ratings) {
            Text(text)
                .modifier(StageLineColor())
                .textRole(.rowDetail)
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .accessibilityLabel(text.replacingOccurrences(of: "\u{00A0}", with: " "))
        }
    }

    private var tiles: some View {
        HStack(spacing: theme.space.xs) {
            ForEach(ratings) { RatingTile(rating: $0) }
        }
    }
}

/// One tile of `ratingStyle = kacheln`.
private struct RatingTile: View {
    let rating: RatingBadge
    @Environment(\.theme) private var theme

    private static let minWidth: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.xxs) {
            Text(DetailLook.ratingName(rating))
                .font(theme.type.font(.badge))
                .foregroundStyle(theme.color.secondary)
            Text(rating.displayValue)
                .font(theme.type.font(.rowTitleEmphasis))
                .foregroundStyle(theme.color.primary)
                .monospacedDigit()
        }
        .lineLimit(1)
        .fixedSize()
        .padding(.vertical, 10)
        .padding(.horizontal, 16)
        .frame(minWidth: Self.minWidth, alignment: .leading)
        .background(theme.color.row, in: RoundedRectangle(cornerRadius: theme.radius.row, style: .continuous))
        .stageEdge(RoundedRectangle(cornerRadius: theme.radius.row, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(DesignText.accessibilityLabel([rating.spokenSource,
                                                           rating.displayValue.replacingOccurrences(of: "\u{00A0}", with: " ")]))
    }
}

/// „Stille Bühne“: ratings as text stand on the picture, so they are white, not grey.
private struct StageLineColor: ViewModifier {
    @Environment(\.theme) private var theme

    @ViewBuilder func body(content: Content) -> some View {
        if theme.stage { content.foregroundStyle(.white) } else { content }
    }
}
