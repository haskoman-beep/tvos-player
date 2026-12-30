import Foundation
import Testing
@testable import PlayerCore

// The detail page asks for the next episode several times per focus step; the plan is worked out once per state.

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)
private let show = MetaPreview(id: "tt1", type: "series", name: "Serie")
private func videos(_ n: Int, lastAhead: Bool = false) -> [MetaVideo] {
    (1...n).map { MetaVideo(id: "tt1:1:\($0)", title: nil, name: "F\($0)", season: 1, episode: $0,
                            released: lastAhead && $0 == n ? "2099-01-01T00:00:00Z" : "2020-01-01T00:00:00Z") }
}

@Test func planIsBuiltOncePerState() {
    let c = EpisodePlanCache(), v = videos(300)
    var b = ProgressBook()
    for _ in 0..<5 { #expect(c.plan(videos: v, book: b, itemID: "tt1", restarts: true, now: t0).next?.episode == 1) }
    #expect(c.builds == 1)
    b.markWatched(item: show, episodes: [EpisodeRef(season: 1, episode: 1)], all: EpisodeRef.list(from: v, now: t0), now: t0)
    #expect(c.plan(videos: v, book: b, itemID: "tt1", restarts: true, now: t0).next?.episode == 2)
    #expect(c.builds == 2)
}

@Test func planFollowsNewEpisodesAndTheClock() {
    let c = EpisodePlanCache(), b = ProgressBook()
    #expect(c.plan(videos: [], book: b, itemID: "tt1", restarts: true, now: t0).next == nil)
    #expect(c.plan(videos: videos(2), book: b, itemID: "tt1", restarts: true, now: t0).next?.episode == 1)
    _ = c.plan(videos: videos(2), book: b, itemID: "tt1", restarts: true, now: t0 + 7200)
    #expect(c.builds == 3)
}

@Test func planOfAWatchedSeriesStartsOverOnlyWhenAsked() {
    let c = EpisodePlanCache(), v = videos(3, lastAhead: true)
    var b = ProgressBook()
    b.markWatched(item: show, episodes: [1, 2].map { EpisodeRef(season: 1, episode: $0) }, all: EpisodeRef.list(from: v, now: t0), now: t0)
    let over = c.plan(videos: v, book: b, itemID: "tt1", restarts: true, now: t0)
    #expect(over.next?.episode == 1 && over.nextAir != nil)
    #expect(c.plan(videos: v, book: b, itemID: "tt1", restarts: false, now: t0).next?.episode == 2)
    #expect(c.plan(videos: v, book: ProgressBook(), itemID: "tt1", restarts: true, now: t0).nextAir == nil)
}

@Test func planNamesTheFirstOpenEpisode() {
    let v = videos(4, lastAhead: true)
    var b = ProgressBook()
    func plan() -> EpisodePlan { EpisodePlan.make(videos: v, book: b, itemID: "tt1", restarts: true, now: t0) }
    #expect(plan().firstOpen?.episode == 1)
    b.markWatched(item: show, episodes: [1, 3].map { EpisodeRef(season: 1, episode: $0) }, all: EpisodeRef.list(from: v, now: t0), now: t0)
    #expect(plan().firstOpen?.episode == 2)
    #expect(plan().offersUpTo(EpisodeRef(season: 1, episode: 3)))
    #expect(!plan().offersUpTo(EpisodeRef(season: 1, episode: 2)))   // only itself: „Als gesehen markieren“ does that
    #expect(!plan().offersUpTo(EpisodeRef(season: 0, episode: 9)))
    b.markWatched(item: show, episodes: [EpisodeRef(season: 1, episode: 2)], all: EpisodeRef.list(from: v, now: t0), now: t0)
    #expect(plan().firstOpen == nil && !plan().offersUpTo(EpisodeRef(season: 1, episode: 3)))
}
