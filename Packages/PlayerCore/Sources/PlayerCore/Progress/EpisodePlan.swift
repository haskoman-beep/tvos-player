import Foundation

/// What a series' detail page goes on with.
public struct EpisodePlan: Sendable, Equatable {
    /// The next unwatched episode after the one played last (`EpisodeFocus`), also in the next season.
    public var next: MetaVideo?
    /// The next episode still to come, once every aired one is seen (or none has aired yet).
    public var nextAir: NextAir?

    /// The first aired regular episode that is not watched.
    public var firstOpen: EpisodeRef?

    public init(next: MetaVideo? = nil, nextAir: NextAir? = nil, firstOpen: EpisodeRef? = nil) {
        self.next = next; self.nextAir = nextAir; self.firstOpen = firstOpen
    }

    /// „Alle bis hier“ makes sense for `ref`: an episode before it is still open.
    public func offersUpTo(_ ref: EpisodeRef) -> Bool {
        guard ref.season > 0, let firstOpen else { return false }
        return (firstOpen.season, firstOpen.episode) < (ref.season, ref.episode)
    }

    /// `restarts`: with everything seen, `next` is the first episode (the main button starts the series over).
    public static func make(videos: [MetaVideo], book: ProgressBook, itemID: String, restarts: Bool, now: Date) -> EpisodePlan {
        let list = EpisodeRef.list(from: videos, now: now)
        let byNumber = Dictionary(videos.compactMap { v in v.season.flatMap { s in v.episode.map { ([s, $0], v) } } }) { a, _ in a }
        func video(_ r: EpisodeRef) -> MetaVideo? { byNumber[[r.season, r.episode]] }
        func watched(_ v: MetaVideo) -> Bool {
            book.isEpisodeWatched(series: itemID, season: v.season ?? 1, episode: v.episode ?? 0, released: v.released)
        }
        let anchor = book.latest(forItem: itemID).flatMap { p in
            p.season.flatMap { s in p.episode.map { EpisodeRef(season: s, episode: $0) } }
        }
        let target = EpisodeFocus.target(episodes: list, anchor: anchor, isWatched: { video($0).map(watched) ?? false })
        let next = target.flatMap(video)
        let open = list.first { $0.season > 0 && video($0).map(watched) == false }
        if let next, !watched(next) { return EpisodePlan(next: next, firstOpen: open) }
        return EpisodePlan(next: restarts && next != nil ? list.first.flatMap(video) : next,
                           nextAir: NextAir.of(videos, now: now), firstOpen: open)
    }
}

/// The plan of one page, worked out once per state: the page asks for it several times on every focus step, and a long
/// series means thousands of dates. A new hour counts as a new state (episodes air).
public final class EpisodePlanCache {
    private struct Key: Equatable {
        var videos: [MetaVideo]
        var entries: [String: WatchProgress]
        var itemID: String
        var restarts: Bool
        var hour: Int
    }

    private var key: Key?
    private var held = EpisodePlan()
    /// How often a plan was worked out (tests).
    private(set) var builds = 0

    public init() {}

    public func plan(videos: [MetaVideo], book: ProgressBook, itemID: String, restarts: Bool, now: Date = Date()) -> EpisodePlan {
        // Unchanged arrays and dictionaries share their storage, so this comparison is quick.
        let k = Key(videos: videos, entries: book.entries, itemID: itemID, restarts: restarts,
                    hour: Int(now.timeIntervalSince1970 / 3600))
        if k == key { return held }
        held = EpisodePlan.make(videos: videos, book: book, itemID: itemID, restarts: restarts, now: now)
        key = k
        builds += 1
        return held
    }
}
