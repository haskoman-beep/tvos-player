import Foundation

/// Wave 3 (DET-01/02/03): the loading stages of the detail page as pure rules. Each source reports once that it is
/// settled (answered, failed, or not there); the page asks these rules what it may show and use. Nothing is stored.
public struct DetailStages: Sendable, Equatable {
    /// The IMDb ID of the title: still being looked up, known, or not to be found.
    public enum ID: Sendable, Equatable { case pending, known(String), missing }
    /// The movie's „Abspielen“ button: not shown, shown and remembering a press until the ID comes (W3-3), ready.
    public enum Play: Sendable, Equatable { case none, waitingForID, ready }

    public var id: ID
    /// nil: type open, no meta yet.
    public var isSeries: Bool?
    /// Cinemeta answered, failed or hit its limit.
    public var baseSettled = false
    /// TMDB answered, failed, or there is no key.
    public var localizedSettled = false
    /// The metadata addon answered, its 3 s are over, or there is no addon.
    public var addonSettled = false
    public var ratingsSettled = false

    public init(id: ID, isSeries: Bool?) {
        self.id = id
        self.isSeries = isSeries
    }

    private var idKnown: Bool { if case .known = id { true } else { false } }

    /// Movies only. W3-3: while the ID is pending the button looks normal and stays focusable; a press is kept and
    /// carried out when the ID arrives.
    public var moviePlay: Play {
        guard isSeries == false else { return .none }
        switch id {
        case .known: return .ready
        case .pending: return .waitingForID
        case .missing: return .none
        }
    }

    /// Series: the episodes show once the ID is known and Cinemeta settled.
    public var showsEpisodes: Bool { isSeries == true && idKnown && baseSettled }

    /// Cast, trailers and the rest of the localized extras: ID known and TMDB settled.
    public var showsExtras: Bool { idKnown && localizedSettled }

    /// The page can be used: a movie ready to play, a series with its episodes, or no ID to wait for.
    public var usable: Bool { moviePlay == .ready || showsEpisodes || id == .missing }

    /// W3-1: every stage the page waits for is settled (ID, Cinemeta, TMDB, ratings); the addon is not waited for.
    public var complete: Bool { id != .pending && baseSettled && localizedSettled && ratingsSettled }

    /// W3-4: a series (or a title of open type) before its episodes: an invisible focus target in the episode area
    /// holds the focus; it moves once to the next unwatched episode only if still on that target.
    public var needsQuietTarget: Bool { isSeries != false && id != .missing && !showsEpisodes }

    /// The head's images (backdrop, logo) may be drawn. With preferred addon images and an addon, they wait for the
    /// addon (answered or 3 s over); otherwise Cinemeta or TMDB is enough.
    public func imagesSettled(preferAddonImages: Bool, hasAddon: Bool) -> Bool {
        if preferAddonImages && hasAddon { return addonSettled }
        return baseSettled || localizedSettled
    }

    /// W3-2: takes only imdbRating from the addon.
    /// A late addon answer (after its 3 s) swaps no images on the open page; the full answer is only cached for the
    /// next visit. An addon without a rating keeps the current one.
    public static func lateAddon(_ current: MetaDetail, addon: MetaDetail) -> MetaDetail {
        var merged = current
        if let rating = addon.imdbRating { merged.imdbRating = rating }
        return merged
    }
}
