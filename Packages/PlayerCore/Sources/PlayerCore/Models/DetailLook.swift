import Foundation

// Task 5.3 (Build 5b): the detail page options as pure rules. The app only draws what these return.

// MARK: - Profile-owned extras (ruling 24.11.)

/// „Folgen“: episodes as a horizontal row of cards (default) or as today's list.
public enum LookEpisodes: String, LookOption { case reihe, liste }

/// „Titel oben“: the title logo replaces the poster (default), or always the poster (today).
public enum LookTitleArt: String, LookOption { case logo, poster }

/// „Seitenlook“: today's pages (default), or „Stille Bühne“: capsule and round buttons everywhere; on the home page
/// (full-screen hero) and the detail page (layout „links“) a low stage with a large title logo and free cards.
public enum LookPageStyle: String, LookOption { case klassisch, buehne }

/// „Gesehene Titel“ in the suggestion rows: dimmed below their tick (default), or like every other card.
public enum LookWatchedCards: String, LookOption { case abgedunkelt, normal }

/// The options outside the configurator. Task 5.3: the two detail options of the user's device test (23.11.) that the configurator does not have. Ruling
/// 24.11.: they belong to the profile (`Profile.detailExtras`), outside `LookValues`, so `export.json`, the preset
/// "Mein Look" and the import stay unchanged. Missing in older profiles → defaults; an unknown value falls back
/// alone and is noted. Written only when it differs from the defaults (an untouched profile keeps its bytes).
/// `pageStyle` („Seitenlook“) and `watchedCards` joined them later for the same reason.
public struct LookDetailExtras: Codable, Sendable, Hashable {
    public var episodes: LookEpisodes
    public var titleArt: LookTitleArt
    public var pageStyle: LookPageStyle
    public var watchedCards: LookWatchedCards

    public var dimsWatched: Bool { watchedCards == .abgedunkelt }

    public init(episodes: LookEpisodes = .reihe, titleArt: LookTitleArt = .logo,
                pageStyle: LookPageStyle = .klassisch, watchedCards: LookWatchedCards = .abgedunkelt) {
        self.episodes = episodes; self.titleArt = titleArt; self.pageStyle = pageStyle
        self.watchedCards = watchedCards
    }

    enum CodingKeys: String, CodingKey { case episodes, titleArt, pageStyle, watchedCards }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let r = DecodeReportBox.of(decoder)
        let d = LookDetailExtras()
        episodes = c.decodeLenient(LookEpisodes.self, forKey: .episodes, default: d.episodes, report: r)
        titleArt = c.decodeLenient(LookTitleArt.self, forKey: .titleArt, default: d.titleArt, report: r)
        pageStyle = c.decodeLenient(LookPageStyle.self, forKey: .pageStyle, default: d.pageStyle, report: r)
        watchedCards = c.decodeLenient(LookWatchedCards.self, forKey: .watchedCards, default: d.watchedCards, report: r)
    }

    /// Raw value of a row key (`episodes`, `titleArt`, `pageStyle`, `watchedCards`), `nil` for other keys.
    public func rawValue(_ key: String) -> String? {
        switch key {
        case "episodes": episodes.rawValue
        case "titleArt": titleArt.rawValue
        case "pageStyle": pageStyle.rawValue
        case "watchedCards": watchedCards.rawValue
        default: nil
        }
    }

    /// Sets a row key from its raw value (`nil` = default). False for an unknown key or value (nothing changes).
    @discardableResult
    public mutating func set(_ key: String, to raw: String?) -> Bool {
        let d = LookDetailExtras()
        switch key {
        case "episodes":
            guard let v = raw.map({ LookEpisodes(rawValue: $0) }) ?? d.episodes else { return false }
            episodes = v
        case "titleArt":
            guard let v = raw.map({ LookTitleArt(rawValue: $0) }) ?? d.titleArt else { return false }
            titleArt = v
        case "pageStyle":
            guard let v = raw.map({ LookPageStyle(rawValue: $0) }) ?? d.pageStyle else { return false }
            pageStyle = v
        case "watchedCards":
            guard let v = raw.map({ LookWatchedCards(rawValue: $0) }) ?? d.watchedCards else { return false }
            watchedCards = v
        default:
            return false
        }
        return true
    }
}

/// Which home rows dim watched titles: suggestions only. What the user started, saved or waits for stays as it is.
public enum WatchedDimming {
    /// Black over the picture; the tick stands above it.
    public static let opacity = 0.6

    public static func applies(to content: RowContent) -> Bool {
        guard case .list(let s) = content else { return false }
        return s != .continueWatching && s != .watchlist && s != .upcoming
    }
}

// MARK: - Layout

/// One stop of a picture shade: `location` 0…1 from the edge the shade starts at, `opacity` of `bg.base`.
public struct DetailShadeStop: Sendable, Hashable {
    public var location: Double
    public var opacity: Double
    public init(_ location: Double, _ opacity: Double) { self.location = location; self.opacity = opacity }
}

/// A shade over the backdrop, always in the background tone (never pure black, 07 §3.1).
public enum DetailShade: Sendable, Hashable {
    /// From the bottom edge upwards.
    case fromBottom([DetailShadeStop])
    /// From the leading edge to the right.
    case fromLeading([DetailShadeStop])

    /// 92 % → 68 % → 56 % → 0 % at 0 → 38 % → 63 % → 86 % of the width. A line of the description ends at 63 %
    /// (beside the poster) and stays above 4.5:1 there, also over a white picture.
    public static let leading = DetailShade.fromLeading([.init(0, 0.92), .init(0.38, 0.68), .init(0.63, 0.56), .init(0.86, 0)])
    /// `image.gradient.bottom`: 0 % → 75 % → 100 % at 55 % → 78 % → 100 % of the height (here from the bottom).
    public static let bottom = DetailShade.fromBottom([.init(0, 1.0), .init(0.22, 0.75), .init(0.45, 0)])
}

/// Horizontal placement of the head block.
public enum DetailAlignment: String, Sendable, Hashable { case leading, center }

/// Measures of one `detail.layout` value (plan Task 5.3, configurator scene "Detailseite").
public struct DetailLayoutSpec: Sendable, Hashable {
    public var variant: LookDetailLayout
    public var alignment: DetailAlignment
    public var leadingInset: Double
    public var trailingInset: Double
    /// Largest width of tagline and description.
    public var infoWidth: Double
    /// Distance of the info block from the bottom edge when it is anchored there (`anchorsBottom`).
    public var bottomInset: Double
    /// Kino: the head fills the first screen and its info sits at the bottom over the picture.
    public var anchorsBottom: Bool
    /// Width of the cast row (`nil` = the page width).
    public var castWidth: Double?
    public var shades: [DetailShade]
}

public enum DetailLook {
    /// The layout of a `detail.layout` value. `contentLeading` = `LookMetrics.contentLeading(navigation)`.
    public static func layout(_ l: LookDetailLayout, contentLeading: Double) -> DetailLayoutSpec {
        switch l {
        case .links:
            DetailLayoutSpec(variant: .links, alignment: .leading, leadingInset: contentLeading, trailingInset: 80,
                             infoWidth: 860, bottomInset: 0, anchorsBottom: false, castWidth: nil,
                             shades: [DetailShade.leading, DetailShade.bottom])
        case .zentriert:
            DetailLayoutSpec(variant: .zentriert, alignment: .center, leadingInset: 260, trailingInset: 260,
                             infoWidth: 1100, bottomInset: 0, anchorsBottom: false, castWidth: 860,
                             shades: [.fromBottom([.init(0, 1.0), .init(0.45, 0.8), .init(1.0, 0.25)])])
        case .kino:
            DetailLayoutSpec(variant: .kino, alignment: .leading, leadingInset: contentLeading, trailingInset: 80,
                             infoWidth: 900, bottomInset: 70, anchorsBottom: true, castWidth: nil,
                             shades: [.fromBottom([.init(0, 0.96), .init(0.30, 0.5), .init(0.55, 0)])])
        }
    }

    /// Lines of the description shown at once; the cinema layout keeps it at most 3 over the picture.
    public static func descriptionLineLimit(_ lines: LookDescriptionLines, layout: LookDetailLayout) -> Int {
        let n = LookMetrics.descriptionLines(lines)
        return layout == .kino ? min(n, 3) : n
    }

    /// `cast = text`: „Mit A, B, C“ (at most `limit` names, one line); `nil` without names.
    public static func castLine(_ names: [String], limit: Int = 5) -> String? {
        let shown = names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.prefix(limit)
        return shown.isEmpty ? nil : "Mit " + shown.joined(separator: ", ")
    }

    /// The badge style drawn: the player shows `logos` as `gefuellt` (plan Task 5.3).
    public static func badgeStyle(_ style: LookBadgeStyle, inPlayer: Bool) -> LookBadgeStyle {
        inPlayer && style == .logos ? .gefuellt : style
    }

    /// The rating style drawn: the cinema layout shows tiles as symbols (configurator), the info block stays low.
    public static func ratingStyle(_ style: LookRatingStyle, layout: LookDetailLayout) -> LookRatingStyle {
        layout == .kino && style == .kacheln ? .symbole : style
    }

    /// Name of a rating source written out (`ratingStyle` text and tiles): „Tomatometer“ instead of „🍅“.
    public static func ratingName(_ r: RatingBadge) -> String {
        switch r.source {
        case "tomatoes": "Tomatometer"
        case "popcorn": "Popcornmeter"
        default: r.label
        }
    }

    /// `ratingStyle = text`: „IMDb 7,9   Tomatometer 92 %   Trakt 81 %“; `nil` without ratings.
    public static func ratingLine(_ ratings: [RatingBadge]) -> String? {
        let parts = ratings.map { ratingName($0) + " " + $0.displayValue }
        return parts.isEmpty ? nil : parts.joined(separator: "   ")
    }

    /// `episodes = reihe`: the episode the row of a season starts at (scrolled to on entry and on a season change):
    /// the first unwatched one, else the first. `episodes` are the season's episodes in order.
    public static func episodeRowStart(_ episodes: [EpisodeRef], isWatched: (EpisodeRef) -> Bool) -> EpisodeRef? {
        episodes.first { !isWatched($0) } ?? episodes.first
    }

    /// `titleArt`: what the head shows (see `DetailTitleArt`).
    public static func titleArt(_ choice: LookTitleArt, logo: String?) -> DetailTitleArt {
        let logo = logo.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        switch choice {
        case .logo: return DetailTitleArt(logo: logo, showsPoster: logo == nil)
        case .poster: return DetailTitleArt(logo: logo, showsPoster: true)
        }
    }

    /// Review W1/W4: `titleArt` while the page loads. `metaKnown`: the images are settled (the caller passes
    /// `DetailStages.imagesSettled(…)`, so an open addon keeps the slot); `logoFailed`: the logo address could not be
    /// loaded.
    /// - `logo`, meta not known: neither poster nor logo, the logo's slot is kept (`reservesLogoSlot`) and shows the
    ///   title as text (`textInSlot`, wave 3), so the poster never shows only to vanish when the logo comes.
    /// - `logo` with a logo: the logo in its slot. Without one, or failed: poster and text title (today's page).
    /// - `poster`: never waits; a failed logo gives the text title.
    public static func titleArt(_ choice: LookTitleArt, logo: String?, metaKnown: Bool, logoFailed: Bool) -> DetailTitleArt {
        let usable = logoFailed ? nil : logo
        switch choice {
        case .logo:
            if !metaKnown {
                return DetailTitleArt(logo: nil, showsPoster: false, reservesLogoSlot: true, textInSlot: true)
            }
            var art = titleArt(.logo, logo: usable)
            art.reservesLogoSlot = art.logo != nil
            return art
        case .poster:
            return titleArt(.poster, logo: usable)
        }
    }

    /// Review W3: minimum height of the kino head, from the measured scroll area (`area`, inside the safe area)
    /// minus the top padding and the info's bottom inset; a series leaves 420 pt for the season bar and the first
    /// episodes. nil while not measured or when less than 200 pt would remain.
    public static func kinoHeadHeight(area: Double, topPadding: Double, bottomInset: Double, series: Bool) -> Double? {
        let h = area - topPadding - bottomInset - (series ? 420 : 0)
        return area > 0 && h >= 200 ? h : nil
    }
}

/// What the head of the detail page shows: the title logo (else the title as text) and whether the poster stands
/// next to the info block. `logo`: the logo takes the poster's place; without a logo the poster comes back.
/// `poster`: always the poster (today's page, a logo still replaces the text title).
public struct DetailTitleArt: Sendable, Hashable {
    public var logo: String?
    public var showsPoster: Bool
    /// Review W4: the title keeps the logo's height (logo shown, or the meta still loading), so nothing moves.
    public var reservesLogoSlot: Bool
    /// Wave 3 (DET-03): the title stands as text in the kept logo slot while the images are not settled.
    public var textInSlot: Bool
    public init(logo: String?, showsPoster: Bool, reservesLogoSlot: Bool = false, textInSlot: Bool = false) {
        self.logo = logo
        self.showsPoster = showsPoster
        self.reservesLogoSlot = reservesLogoSlot
        self.textInSlot = textInSlot
    }
}
