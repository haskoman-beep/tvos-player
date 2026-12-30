import Foundation
import Testing
@testable import PlayerCore

// Single episodes marked watched or unwatched by hand: progress book, Continue Watching and what the services get.
// Invented values only.

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)
private let show = MetaPreview(id: "tt1", type: "series", name: "Serie")
private let five = (1...5).map { EpisodeRef(season: 1, episode: $0) }
private func ref(_ e: Int, _ s: Int = 1) -> EpisodeRef { EpisodeRef(season: s, episode: e) }
private func video(_ e: Int, released: String? = "2020-01-01") -> MetaVideo {
    MetaVideo(id: "tt1:1:\(e)", title: nil, name: "F\(e)", season: 1, episode: e, released: released)
}
private func open(_ b: inout ProgressBook, _ e: Int, at: Date) {
    b.record(id: "tt1:1:\(e)", item: show, season: 1, episode: e, position: 1000, duration: 3000, now: at)
}

// MARK: Book

@Test func markedEpisodeIsWatchedAndTheNextOneFollowsInContinueWatching() {
    var b = ProgressBook()
    open(&b, 2, at: t0)
    b.markWatched(item: show, episodes: [ref(2)], all: five, now: t0 + 60)
    #expect(b.isWatched("tt1:1:2") && !b.isWatched("tt1:1:1") && !b.isTileWatched("tt1"))
    #expect(b.continueWatching().map(\.id) == ["tt1:1:3"])
}

@Test func markingAnEarlierEpisodeKeepsTheOneInTheRow() {
    var b = ProgressBook()
    open(&b, 4, at: t0)
    b.markWatched(item: show, episodes: [ref(1)], all: five, now: t0 + 60)
    #expect(b.isWatched("tt1:1:1"))
    #expect(b.continueWatching().map(\.id) == ["tt1:1:4"])
}

@Test func markingTheLastEpisodeTakesTheSeriesOutOfTheRow() {
    var b = ProgressBook()
    open(&b, 3, at: t0)
    b.markWatched(item: show, episodes: [ref(5)], all: five, now: t0 + 60)
    #expect(b.continueWatching().isEmpty)
}

@Test func markingWithoutAnEpisodeListLeavesTheNextOneToTheLookup() {
    var b = ProgressBook()
    b.markWatched(item: show, episodes: [ref(2)], all: [], now: t0)
    #expect(b.pendingNextEpisodes(now: t0).map(\.id) == ["tt1:1:2"])
}

@Test func markingKeepsTheDateOfEpisodesAlreadyWatched() {
    var b = ProgressBook()
    b.markWatched(item: show, episodes: [ref(1)], all: five, now: t0)
    b.markWatched(item: show, episodes: [ref(1), ref(2)], all: five, now: t0 + 500)
    #expect(b.entries["tt1:1:1"]?.updated == t0 && b.entries["tt1:1:2"]?.updated == t0 + 500)
}

@Test func unmarkedEpisodeIsOpenAgainAndHistoryDoesNotBringItBack() {
    var b = ProgressBook()
    b.markWatched(item: show, episodes: [ref(1), ref(2)], all: five, now: t0)
    b.markUnwatched(item: show, episode: ref(2), videos: (1...5).map { video($0) }, now: t0 + 60)
    #expect(b.isWatched("tt1:1:1") && !b.isWatched("tt1:1:2"))
    let old = RemoteProgress(id: "tt1:1:2", item: show, season: 1, episode: 2, fraction: 1, updated: t0)
    #expect(b.merge(history: [old]) == 0)
    b.merge(remote: [RemoteProgress(id: "tt1:1:2", item: show, season: 1, episode: 2, fraction: 0.5, updated: t0)])
    #expect(b.entries["tt1:1:2"] == nil)
}

@Test func unmarkingOneEpisodeOfAWatchedSeriesKeepsTheOthers() {
    var b = ProgressBook()
    b.markWatched(item: show, series: true, now: t0)
    let videos = (1...4).map { video($0) } + [video(5, released: "2099-01-01")]
    b.markUnwatched(item: show, episode: ref(2), videos: videos, now: t0 + 60)
    let seen = videos.map { b.isEpisodeWatched(series: "tt1", season: 1, episode: $0.episode!, released: $0.released) }
    #expect(seen == [true, false, true, true, false])
    #expect(!b.isTileWatched("tt1"))
}

@Test func upToHereTakesOnlyRegularUnwatchedEpisodes() {
    let list = [ref(1, 0)] + five + [ref(1, 2), ref(2, 2)]
    let out = EpisodeMarks.upTo(ref(1, 2), in: list) { $0 == ref(3) }
    #expect(out == [ref(1), ref(2), ref(4), ref(5), ref(1, 2)])
}

@Test func seriesGoesOnAfterTheFurthestOfManyMarkedEpisodes() {
    var b = ProgressBook()
    b.markWatched(item: show, episodes: [ref(1), ref(2), ref(3)], all: five, now: t0)
    #expect(b.entries["tt1:1:1"]!.updated < b.entries["tt1:1:3"]!.updated)
    #expect(b.nextOpenEpisode(seriesID: "tt1", in: five) == ref(4))
}

// MARK: Queue

@Test func episodeMarksReplaceEachOtherInTheQueue() {
    var q = SyncQueue()
    q.recordEpisodesWatched(["tt1:1:1", "tt1:1:2"], services: ["trakt"], now: t0)
    q.recordEpisodeUnwatched("tt1:1:2", services: ["trakt"], now: t0 + 1)
    #expect(q.dueActions(for: "trakt").map(\.action)
            == [.episodesWatched(ids: ["tt1:1:1"], at: t0), .episodeUnwatched(id: "tt1:1:2", at: t0 + 1)])
    q.recordEpisodesWatched(["tt1:1:2"], services: ["trakt"], now: t0 + 2)
    #expect(q.dueActions(for: "trakt").map(\.action)
            == [.episodesWatched(ids: ["tt1:1:1"], at: t0), .episodesWatched(ids: ["tt1:1:2"], at: t0 + 2)])
}

@Test func wholeSeriesMarksDropWaitingEpisodeMarks() {
    var q = SyncQueue()
    q.recordEpisodesWatched(["tt1:1:1"], services: ["trakt"], now: t0)
    q.recordEpisodesWatched(["tt2:1:1"], services: ["trakt"], now: t0)
    q.record(.markUnwatched, item: show, imdb: "tt1", series: true, services: ["trakt"], now: t0 + 1)
    #expect(q.dueActions(for: "trakt").map(\.action) == [.episodesWatched(ids: ["tt2:1:1"], at: t0)])
    q.recordEpisodeUnwatched("tt1:1:1", services: ["trakt"], now: t0 + 2)
    q.record(.markWatched, item: show, imdb: "tt1", series: true, services: ["trakt"], now: t0 + 3)
    #expect(q.dueActions(for: "trakt").map(\.action) == [.episodesWatched(ids: ["tt2:1:1"], at: t0)])
}

@Test func episodeMarksSurviveTheQueueFile() throws {
    var q = SyncQueue()
    q.recordEpisodesWatched(["tt1:1:1"], services: ["simkl"], now: t0)
    q.recordEpisodeUnwatched("tt1:1:3", services: ["simkl"], now: t0)
    #expect(try JSONDecoder().decode(SyncQueue.self, from: JSONEncoder().encode(q)) == q)
}

// MARK: Services

private final class Sender: APISending, @unchecked Sendable {
    var sent: [APIRequest] = []
    func send(_ r: APIRequest) async throws -> (status: Int, data: Data) { sent.append(r); return (200, Data("[]".utf8)) }
    func body(_ i: Int) -> [String: Any] { (try? JSONSerialization.jsonObject(with: sent[i].body ?? Data())) as? [String: Any] ?? [:] }
}
/// "season:episode" of the only show in a body.
private func episodes(_ body: [String: Any]) -> [String] {
    let shows = body["shows"] as? [[String: Any]] ?? []
    return shows.flatMap { s in
        (s["seasons"] as? [[String: Any]] ?? []).flatMap { n in
            (n["episodes"] as? [[String: Any]] ?? []).map { "\((s["ids"] as? [String: String])?["imdb"] ?? "?"):\(n["number"] ?? 0):\($0["number"] ?? 0)" }
        }
    }
}

@Test func servicesGetEveryMarkedEpisodeInOneRequest() async {
    let ids = ["tt1:1:1", "tt1:1:2", "tt1:2:1"]
    let e = SyncQueue.Entry(action: .episodesWatched(ids: ids, at: t0), createdAt: t0, pending: ["trakt", "simkl"])
    let a = Sender(), b = Sender()
    #expect(await TraktClient(clientID: "C", clientSecret: "S", http: a).apply(e, token: SyncToken(accessToken: "A")) == .confirmed)
    #expect(await SimklClient(clientID: "C", http: b).apply(e, token: SyncToken(accessToken: "A")) == .confirmed)
    // Trakt keeps every play, so it is asked first whether the mark arrived before.
    #expect(a.sent.map(\.method) == ["GET", "POST"] && a.sent[1].url.path == "/sync/history")
    #expect(b.sent.map(\.url.path) == ["/sync/history"])
    #expect(episodes(a.body(1)) == ids && episodes(b.body(0)) == ids)
}

@Test func servicesRemoveOnlyTheUnmarkedEpisode() async {
    let e = SyncQueue.Entry(action: .episodeUnwatched(id: "tt1:1:2", at: t0), createdAt: t0, pending: ["trakt", "simkl"])
    let a = Sender(), b = Sender()
    #expect(await TraktClient(clientID: "C", clientSecret: "S", http: a).apply(e, token: SyncToken(accessToken: "A")) == .confirmed)
    #expect(await SimklClient(clientID: "C", http: b).apply(e, token: SyncToken(accessToken: "A")) == .confirmed)
    for s in [a, b] {
        #expect(s.sent.map(\.url.path) == ["/sync/history/remove"])
        #expect(episodes(s.body(0)) == ["tt1:1:2"])
    }
}

// MARK: Nuvio

private func chosen() -> NuvioState {
    var s = NuvioState()
    s.userID = "u"
    s.choose(NuvioProfile(id: "p", userID: "u", profileIndex: 2, name: "Zwei"))
    return s
}

@Test func nuvioGetsTheEpisodesBeforeWithTheirAirDate() {
    var s = chosen()
    var m = MetaDetail(id: "tt1", type: "series", name: "Serie")
    m.runtime = "45 min"
    m.videos = (1...3).map { video($0) }
    #expect(s.noteEpisodesWatched(item: show, episodes: [ref(1), ref(2)], meta: m, markedAt: t0, now: t0) == 2)
    let sent = s.outbox.batch().map(\.entry)
    #expect(sent.map(\.episode) == [1, 2])
    #expect(sent.allSatisfy { $0.position == $0.duration })
    // The pressed episode carries the time of the mark, so it wins over an open position in the account.
    #expect(sent.map { $0.lastWatched == NuvioMapping.epochMS(t0) } == [false, true])
}

@Test func nuvioRemovalOfOneEpisodeBlocksOnlyThatOne() {
    var s = chosen()
    var m = MetaDetail(id: "tt1", type: "series", name: "Serie")
    m.runtime = "45 min"
    m.videos = (1...3).map { video($0) }
    s.noteEpisodesWatched(item: show, episodes: [ref(1), ref(2)], meta: m, markedAt: t0, now: t0)
    s.noteEpisodeRemoval(itemID: "tt1", episode: ref(2), now: t0 + 1)
    #expect(s.outbox.batch().map(\.entry.episode) == [1])
    #expect(s.blocks(itemID: "tt1:1:2", updated: t0, finished: true) && !s.blocks(itemID: "tt1:1:1", updated: t0, finished: true))
}

// MARK: Tile menu

@Test func continueCardOffersEpisodeAndSeriesApart() {
    let m = TileMenuAction.menu(watchlistAvailable: false, onWatchlist: false, watched: false, inContinueRow: true, episode: true)
    #expect(m == [.markEpisodeWatched, .markWatched, .removeFromContinue, .openDetail])
    #expect(TileMenuAction.markEpisodeWatched.title(series: true) == "Folge als gesehen markieren")
    #expect(TileMenuAction.markWatched.title(series: true) == "Ganze Serie als gesehen markieren")
    #expect(TileMenuAction.markUnwatched.title(series: true) == "Ganze Serie als ungesehen markieren")
    #expect(TileMenuAction.markWatched.title(series: false) == "Als gesehen markieren")
}

// MARK: Equal dates

@Test func onEqualDatesTheLaterEpisodeIsTheLatest() {
    // Dictionary order differs per instance: many series, so a random pick cannot pass.
    var b = ProgressBook()
    for i in 1...40 {
        let item = MetaPreview(id: "tt\(i)", type: "series", name: "Serie")
        b.markWatched(item: item, episodes: [ref(1)], all: five, now: t0)
        #expect(b.latest(forItem: item.id)?.episode == 2)
    }
}
