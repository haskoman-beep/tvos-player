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
    /// Cinemeta gave no real answer (error, limit): an empty episode list then says nothing about the series.
    public private(set) var baseFailed = false
    /// TMDB answered, failed, or there is no key. With the ID `.missing` TMDB is never fetched; the rules then treat
    /// it as settled (`imagesSettled`, `complete`) whatever this flag says.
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

    /// Series: the episodes show once the ID is known and Cinemeta settled. After a failed Cinemeta the list may be
    /// empty; the page then shows its empty episode state.
    public var showsEpisodes: Bool { isSeries == true && idKnown && baseSettled }

    /// Why a series shows no episodes.
    public enum EpisodeGap: Sendable, Equatable { case loading, failed, empty }

    /// For an empty episode list: the metadata addon may still bring episodes; after it a failed Cinemeta is an error
    /// to try again, a real answer without episodes is an empty series.
    public var episodeGap: EpisodeGap { addonSettled ? (baseFailed ? .failed : .empty) : .loading }

    /// „Erneut versuchen“: Cinemeta and the addon are asked again; the page keeps its type and its episode area.
    public mutating func retryEpisodes() {
        baseFailed = false
        addonSettled = false
    }

    /// Cast, trailers and the rest of the localized extras: ID known and TMDB settled.
    public var showsExtras: Bool { idKnown && localizedSettled }

    /// The page can be used: a movie ready to play, a series with its episodes, or no ID to wait for.
    public var usable: Bool { moviePlay == .ready || showsEpisodes || id == .missing }

    /// W3-1: every stage the page waits for is settled (ID, Cinemeta, TMDB, ratings); the addon is not waited for.
    /// With the ID `.missing` TMDB and the ratings are never fetched (both need the ID), so only the base meta, which
    /// decides the type (`settleBase`), is waited for.
    public var complete: Bool {
        switch id {
        case .pending: false
        case .missing: baseSettled
        case .known: baseSettled && localizedSettled && ratingsSettled
        }
    }

    /// Cinemeta answered (`meta`) or failed/hit its limit (`nil`). A title without a fixed type gets it here with the
    /// page's old rule: episodic by `catalogType`, or by more than one video in the meta; no meta → movie.
    /// `failed`: no real answer came (`AddonMetaFetch.Base.complete` is false).
    public mutating func settleBase(meta: MetaDetail?, catalogType: String, failed: Bool = false) {
        baseSettled = true
        baseFailed = failed
        isSeries = isSeries ?? ContentKind.isEpisodic(type: catalogType, hasVideos: (meta?.videos?.count ?? 0) > 1)
    }

    /// W3-4: a series (or a title of open type) before its episodes: an invisible focus target in the episode area
    /// holds the focus; it moves once to the next unwatched episode only if still on that target.
    public var needsQuietTarget: Bool { isSeries != false && id != .missing && !showsEpisodes }

    /// The head's images (backdrop, logo) may be drawn. Cinemeta and TMDB must both be settled (the merge prefers
    /// TMDB's logo over Cinemeta's, so an early TMDB answer without a logo would flash the poster before Cinemeta's
    /// logo); with preferred addon images and an addon, the addon too (answered or 3 s over).
    /// With the ID `.missing` TMDB is never fetched and counts as settled.
    public func imagesSettled(preferAddonImages: Bool, hasAddon: Bool) -> Bool {
        let tmdbSettled = localizedSettled || id == .missing
        return baseSettled && tmdbSettled && (!(preferAddonImages && hasAddon) || addonSettled)
    }

    /// W3-2: takes only imdbRating from the addon.
    /// A late addon answer (after its 3 s) swaps no images on the open page; the full answer is only cached for the
    /// next visit. An addon without a rating keeps the current one.
    public static func lateAddon(_ current: MetaDetail, addon: MetaDetail) -> MetaDetail {
        var merged = current
        if let rating = addon.imdbRating { merged.imdbRating = rating }
        merged.videos = MetaImageChoice.episodes(base: current.videos, addon: addon.videos)
        return merged
    }
}
