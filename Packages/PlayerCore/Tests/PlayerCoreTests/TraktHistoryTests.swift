import Foundation
import Testing
@testable import PlayerCore

private let t0 = Date(timeIntervalSince1970: 1_790_000_000)
private let day: TimeInterval = 86400
private let show = MetaPreview(id: "tt14452776", type: "series", name: "The Bear")
private let film = MetaPreview(id: "tt1160419", type: "movie", name: "Dune")
private let tok = SyncToken(accessToken: "A")

private func ep(_ s: Int, _ e: Int, finished: Bool, at: TimeInterval) -> WatchProgress {
    WatchProgress(id: "\(show.id):\(s):\(e)", item: show, season: s, episode: e, position: finished ? 0 : 900, duration: 1800,
                  updated: t0.addingTimeInterval(at), finished: finished)
}
private func watched(_ s: Int, _ e: Int, at: TimeInterval) -> RemoteProgress {
    RemoteProgress(id: "\(show.id):\(s):\(e)", item: show, season: s, episode: e, fraction: 1, updated: t0.addingTimeInterval(at))
}
private func book(_ list: WatchProgress...) -> ProgressBook {
    var b = ProgressBook()
    for e in list { b.entries[e.id] = e }
    return b
}
private let list = (1...4).map { EpisodeRef(season: 1, episode: $0) }

/// History in pages; `failing` answers 503 (type and page).
private final class PagedHistory: APISending, @unchecked Sendable {
    var sent: [URL] = []
    let pages: [String: [String]]
    let failing: String?
    let header: Bool
    init(_ pages: [String: [String]], failing: String? = nil, header: Bool = true) { self.pages = pages; self.failing = failing; self.header = header }
    func send(_ r: APIRequest) async throws -> (status: Int, data: Data) { let a = try await sendFull(r); return (a.status, a.data) }
    func sendFull(_ r: APIRequest) async throws -> APIResponse {
        sent.append(r.url)
        let q = URLComponents(url: r.url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let type = r.url.lastPathComponent, page = Int(q.first { $0.name == "page" }?.value ?? "") ?? 0
        if failing == "\(type)\(page)" { return APIResponse(status: 503, data: Data()) }
        let p = pages[type] ?? []
        let body = p.indices.contains(page - 1) ? p[page - 1] : "[]"
        return APIResponse(status: 200, data: Data(body.utf8), headers: header ? ["X-Pagination-Page-Count": "\(p.count)"] : [:])
    }
}
private func episodeRow(_ e: Int, _ at: Date) -> String {
    #"{"id":\#(e),"watched_at":"\#(SyncWriteBody.iso(at))","type":"episode","episode":{"season":1,"number":\#(e)},"show":{"title":"The Bear","ids":{"imdb":"tt14452776"}}}"#
}
private func client(_ h: APISending) -> TraktClient { TraktClient(clientID: "C", clientSecret: "S", http: h, sleep: { _ in }) }

@Test func historyReadsEveryPageOfBothTypes() async throws {
    let movie = #"{"watched_at":"\#(SyncWriteBody.iso(t0))","type":"movie","movie":{"title":"Dune","ids":{"imdb":"tt1160419"}}}"#
    let h = PagedHistory(["episodes": ["[\(episodeRow(2, t0))]", "[\(episodeRow(1, t0)),{\"watched_at\":\"x\"}]"], "movies": ["[\(movie)]"]])
    let r = try await client(h).history(since: t0.addingTimeInterval(-day), token: tok)
    #expect(Set(r.map(\.id)) == ["\(show.id):1:2", "\(show.id):1:1", film.id])
    #expect(r.allSatisfy { $0.fraction == 1 && $0.updated == t0 })
    #expect(h.sent.count == 3 && h.sent.allSatisfy { $0.query?.contains("start_at=\(SyncWriteBody.iso(t0.addingTimeInterval(-day)))") == true })
}

/// A page that fails: nothing is taken, so the pull is repeated with the same window.
@Test func historyWithAFailedPageThrows() async {
    let h = PagedHistory(["episodes": ["[\(episodeRow(2, t0))]", "[\(episodeRow(1, t0))]"]], failing: "episodes2")
    await #expect(throws: APIError.status(503)) { try await client(h).history(since: t0, token: tok) }
}

@Test func historyWithoutPageHeaderStopsAtAShortPage() async throws {
    let h = PagedHistory(["episodes": ["[\(episodeRow(2, t0))]"]], header: false)
    let r = try await client(h).history(since: t0, token: tok)
    #expect(r.count == 1 && h.sent.count == 2)
}

@Test func historyWindowReachesTheOldestOpenTitleOnceThenOnlyNews() {
    let empty = TraktHistoryWindow.start(book: ProgressBook(), lastPull: nil, now: t0)
    let open = TraktHistoryWindow.start(book: book(ep(1, 1, finished: false, at: -90 * day), ep(1, 2, finished: true, at: -200 * day)), lastPull: nil, now: t0)
    let ancient = TraktHistoryWindow.start(book: book(ep(1, 1, finished: false, at: -900 * day)), lastPull: nil, now: t0)
    let later = TraktHistoryWindow.start(book: book(ep(1, 1, finished: false, at: -90 * day)), lastPull: t0.addingTimeInterval(-600), now: t0)
    #expect(empty == t0.addingTimeInterval(-30 * day) && open == t0.addingTimeInterval(-90 * day))
    #expect(ancient == t0.addingTimeInterval(-365 * day) && later == t0.addingTimeInterval(-600 - day))
}

@Test func historyFinishesAnOpenEpisodeButNotANewerLocalOne() {
    var b = book(ep(1, 3, finished: false, at: 0), ep(1, 4, finished: false, at: 5000))
    let n = b.merge(history: [watched(1, 3, at: 100), watched(1, 4, at: 100)])
    #expect(n == 1 && b.isWatched("\(show.id):1:3") && !b.isWatched("\(show.id):1:4"))
}

/// The service reports our own play a few seconds later: the entry stays as it is.
@Test func historyLeavesAFinishedEntryAlone() {
    var b = book(ep(1, 4, finished: true, at: 0))
    b.markLastEpisode(id: "\(show.id):1:4")
    let before = b
    let n = b.merge(history: [watched(1, 4, at: 20)])
    #expect(n == 0 && b == before)
}

@Test func nuvioEchoKeepsTheLastEpisodeMark() {
    var b = book(ep(1, 4, finished: true, at: 0))
    b.markLastEpisode(id: "\(show.id):1:4")
    b.merge(nuvio: [NuvioProgressEntry(id: "\(show.id):1:4", item: show, season: 1, episode: 4, position: 0, duration: 1800,
                                       updated: t0.addingTimeInterval(20), watched: true)])
    #expect(b.entries["\(show.id):1:4"]?.lastEpisode == true)
}

private func pending(_ b: ProgressBook, after: TimeInterval = 300) -> [String] {
    b.pendingNextEpisodes(now: t0.addingTimeInterval(after)).map(\.id)
}

@Test func anEpisodeFinishedElsewhereWaitsForItsNextOneUntilNoted() throws {
    var b = book(ep(1, 1, finished: true, at: -500), ep(1, 2, finished: false, at: 0))
    b.merge(history: [watched(1, 2, at: 100), watched(1, 3, at: 200)])
    b = try JSONDecoder().decode(ProgressBook.self, from: JSONEncoder().encode(b))   // a restart in between loses nothing
    b.recordNext(after: b.entries["\(show.id):1:3"]!, episodes: [])                  // nor a lookup that failed
    #expect(pending(b) == ["\(show.id):1:3"] && pending(b, after: 40 * day).isEmpty)
    b.recordNext(after: b.entries["\(show.id):1:3"]!, episodes: list)
    #expect(pending(b).isEmpty && b.continueWatching().map(\.id) == ["\(show.id):1:4"])
}

@Test func theNuvioEchoOfATraktPlayStillWaitsForTheNextEpisode() {
    var b = book(ep(1, 3, finished: false, at: 0))
    b.merge(history: [watched(1, 3, at: 100)])
    b.merge(nuvio: [NuvioProgressEntry(id: "\(show.id):1:3", item: show, season: 1, episode: 3, position: 0, duration: 1800,
                                       updated: t0.addingTimeInterval(120), watched: true)])
    #expect(pending(b) == ["\(show.id):1:3"])
}

@Test func onlyAVisibleLaterEpisodeMakesTheLookupUnneeded() {
    var b = book(ep(1, 3, finished: false, at: 0), ep(1, 4, finished: false, at: 10))
    b.merge(history: [watched(1, 3, at: 100)])
    var peeked = b
    peeked.entries["\(show.id):1:4"]?.position = 20   // opened for a moment: not in the row
    #expect(b.isWatched("\(show.id):1:3") && pending(b).isEmpty && pending(peeked) == ["\(show.id):1:3"])
}

@Test func anOlderEpisodeFromTheHistoryIsNoReasonForALookup() {
    var b = book(ep(1, 4, finished: true, at: 0))
    b.merge(history: [watched(1, 2, at: 100)])
    #expect(b.isWatched("\(show.id):1:2") && pending(b).isEmpty)
}

@Test func aSeriesRemovedFromTheRowStaysOutUntilItIsWatchedAgain() {
    var b = book(ep(1, 2, finished: false, at: 0))
    b.removeFromContinueWatching(itemID: show.id, now: t0.addingTimeInterval(500))
    var later = b
    b.merge(history: [watched(1, 2, at: 100)])
    later.merge(history: [watched(1, 2, at: 900)])
    #expect(b.isWatched("\(show.id):1:2") && pending(b, after: 1000).isEmpty)
    #expect(pending(later, after: 1000) == ["\(show.id):1:2"])
}

@Test func theHistoryDoesNotUndoUnwatched() throws {
    var b = book(ep(1, 2, finished: true, at: 0))
    b.markUnwatched(itemID: show.id, now: t0.addingTimeInterval(500))
    b = try JSONDecoder().decode(ProgressBook.self, from: JSONEncoder().encode(b))
    b.merge(history: [watched(1, 2, at: 2), watched(1, 3, at: 900)])
    #expect(!b.isWatched("\(show.id):1:2") && b.isWatched("\(show.id):1:3"))
}

@Test func theHistoryDoesNotUndoUnwatchedFromTheNuvioAccount() {
    var b = book(ep(1, 2, finished: true, at: 0), ep(1, 1, finished: true, at: -10))
    b.applyNuvio(deletedProgress: [], watchedRemoved: ["\(show.id):1:2"], protected: [], before: t0.addingTimeInterval(500))
    b.merge(history: [watched(1, 2, at: 30)])
    #expect(!b.isWatched("\(show.id):1:2") && b.isWatched("\(show.id):1:1"))
}

/// Our own "whole series watched" comes back as one row per episode, stamped a moment later.
@Test func theEchoOfAWholeSeriesMarkKeepsTheMark() {
    var b = ProgressBook()
    b.markWatched(item: show, series: true, now: t0)
    var again = b
    b.merge(history: [watched(1, 1, at: 1), watched(1, 2, at: 1)])
    again.merge(history: [watched(1, 1, at: 600)])
    #expect(b.isTileWatched(show.id) && b.entries.count == 1 && !again.isTileWatched(show.id))
}

@Test func unwatchedDropsAQueuedWatchedStopOfTheTitle() {
    var q = SyncQueue()
    q.enqueue(.scrobbleStop(id: "\(show.id):1:2", progress: 0.95, at: t0), services: ["trakt"], now: t0)
    q.enqueue(.scrobbleStop(id: film.id, progress: 0.95, at: t0), services: ["trakt"], now: t0)
    q.record(.markUnwatched, item: show, imdb: show.id, series: true, services: ["trakt"], now: t0.addingTimeInterval(60))
    #expect(q.actions.count == 1)
    if case .scrobbleStop(let id, _, _)? = q.actions.first?.action { #expect(id == film.id) }
}

@Test func recordNextKeepsTheSeriesInContinueWatching() {
    var b = book(ep(1, 2, finished: true, at: 0), ep(1, 3, finished: true, at: -10))
    let r = b.recordNext(after: b.entries["\(show.id):1:2"]!, episodes: list)
    let row = b.continueWatching()
    #expect(r && row.map(\.id) == ["\(show.id):1:4"] && row.first?.updated == t0)   // the watched third one is skipped
}

@Test func recordNextAtTheEndMarksTheLastEpisode() {
    var b = book(ep(1, 4, finished: true, at: 0)), unknown = b
    b.recordNext(after: b.entries["\(show.id):1:4"]!, episodes: list)
    unknown.recordNext(after: unknown.entries["\(show.id):1:4"]!, episodes: [])   // list not loaded: says nothing
    #expect(b.entries["\(show.id):1:4"]?.lastEpisode == true && unknown.entries["\(show.id):1:4"]?.lastEpisode == nil)
}
