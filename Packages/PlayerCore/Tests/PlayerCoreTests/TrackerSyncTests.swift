import Foundation
import Testing
@testable import PlayerCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
private let show = MetaPreview(id: "tt14452776", type: "series", name: "The Bear")

private func episode(_ s: Int, _ e: Int, position: Double, finished: Bool, at offset: TimeInterval) -> WatchProgress {
    WatchProgress(id: "\(show.id):\(s):\(e)", item: show, season: s, episode: e, position: position, duration: 1800,
                  updated: t0.addingTimeInterval(offset), finished: finished)
}
private func book(_ list: WatchProgress...) -> ProgressBook {
    var b = ProgressBook()
    for e in list { b.entries[e.id] = e }
    return b
}

// MARK: Continue Watching

@Test func continueWatchingHidesEpisodeAbandonedBeforeTheSeriesWasFinished() {
    var b = book(episode(1, 3, position: 600, finished: false, at: 0), episode(1, 8, position: 1800, finished: true, at: 5000))
    b.markLastEpisode(id: "\(show.id):1:8")
    #expect(b.continueWatching().isEmpty)
    #expect(b.entries.count == 2)   // hidden, not deleted
}

@Test func continueWatchingKeepsEpisodeReopenedAfterLaterOnes() {
    var b = book(episode(1, 3, position: 600, finished: false, at: 9000), episode(1, 8, position: 1800, finished: true, at: 5000))
    b.markLastEpisode(id: "\(show.id):1:8")
    #expect(b.continueWatching().map(\.id) == ["\(show.id):1:3"])
}

@Test func continueWatchingKeepsOpenEpisodeAfterFinishedEarlierOnes() {
    let b = book(episode(1, 9, position: 600, finished: false, at: 0), episode(1, 8, position: 1800, finished: true, at: 5000))
    #expect(b.continueWatching().map(\.id) == ["\(show.id):1:9"])
}

@Test func continueWatchingKeepsOpenSpecialAfterFinishedRegularEpisode() {
    var b = book(episode(0, 1, position: 600, finished: false, at: 0), episode(1, 8, position: 1800, finished: true, at: 5000))
    b.markLastEpisode(id: "\(show.id):1:8")
    #expect(b.continueWatching().map(\.id) == ["\(show.id):0:1"])
}

/// Finished on another device: no next episode is known here, so the open one is the only way back to the series.
@Test func continueWatchingKeepsTheSeriesWhenALaterEpisodeWasNotItsLast() {
    let b = book(episode(1, 3, position: 600, finished: false, at: 0), episode(1, 4, position: 1800, finished: true, at: 5000))
    #expect(b.continueWatching().map(\.id) == ["\(show.id):1:3"])
}

@Test func lastEpisodeMarkNeedsAFinishedEpisodeAndSurvivesSaving() throws {
    var b = book(episode(1, 7, position: 600, finished: false, at: 0), episode(1, 8, position: 1800, finished: true, at: 5000))
    b.markLastEpisode(id: "\(show.id):1:7")
    b.markLastEpisode(id: "\(show.id):1:8")
    let again = try JSONDecoder().decode(ProgressBook.self, from: JSONEncoder().encode(b))
    #expect(again.entries["\(show.id):1:7"]?.lastEpisode == nil && again.entries["\(show.id):1:8"]?.lastEpisode == true)
}

@Test func continueWatchingTiePicksTheLaterEpisode() {
    for _ in 0..<20 {   // a new dictionary each time: its order must not decide
        var b = ProgressBook()
        for n in (1...9).shuffled() { let e = episode(1, n, position: 600, finished: false, at: 0); b.entries[e.id] = e }
        #expect(b.continueWatching().map(\.id) == ["\(show.id):1:9"])
    }
}

// MARK: Lost book

@Test func lostBookRestartsNuvioPullOnceAndKeepsProfileAndOutbox() {
    var s = NuvioState()
    s.userID = "u"; s.profileIndex = 2; s.bootstrapDone = true; s.progressCursor = 7; s.watchedCursor = 9
    let outbox = s.outbox, generation = s.generation
    let first = s.restartAfterBookLoss()
    #expect(first && !s.bootstrapDone && s.progressCursor == nil && s.watchedCursor == nil)
    #expect(s.profileIndex == 2 && s.outbox == outbox && s.generation == generation + 1)
    let second = s.restartAfterBookLoss()
    #expect(!second && s.generation == generation + 1)   // already starting over
}

@Test func lostBookRestartsAnUnfinishedFirstPull() {
    var s = NuvioState()
    s.userID = "u"; s.profileIndex = 2
    s.bootstrapResume = NuvioBootstrapResume(progressCursor: 1, watchedCursor: 1, nextWatchedPage: 4)
    let done = s.restartAfterBookLoss()
    #expect(done && s.bootstrapResume == nil)
}

@Test func lostBookWithoutNuvioProfileChangesNothing() {
    var s = NuvioState()
    let done = s.restartAfterBookLoss()
    #expect(!done && s == NuvioState())
}

@Test func progressStoreTellsMissingFromEmptyBook() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = ProgressStore(directory: dir), id = UUID()
    #expect(store.isMissing(profile: id))
    try store.save(ProgressBook(), profile: id)
    #expect(!store.isMissing(profile: id))
}

@Test func unreadableBookLeavesABackup() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = ProgressStore(directory: dir), id = UUID()
    try store.save(ProgressBook(), profile: id)
    #expect(!store.hasBackup(profile: id))
    try store.storage.write("progress-\(id.uuidString).json", Data("kaputt".utf8))
    #expect(store.load(profile: id) == nil && store.hasBackup(profile: id))
}

/// A `.bak` of an earlier event must not stand for a copy that could not be written now.
@Test func anOlderBackupIsNoCopyOfTheUnreadableBook() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = ProgressStore(directory: dir), id = UUID(), name = "progress-\(id.uuidString).json"
    try store.storage.write(name + ".bak", Data("alt".utf8))
    try store.storage.write(name, Data("kaputt".utf8))
    #expect(!store.hasBackup(profile: id))
}

// MARK: Expired login

@Test func loginNoticesWaitPerProfileAndServiceAndComeOnce() {
    var h = SyncLoginHealth()
    let a = UUID(), b = UUID(), t = SyncToken(accessToken: "a"), s = SyncToken(accessToken: "s")
    h.refused("trakt", profile: a, token: t, now: t0)
    h.refused("simkl", profile: a, token: s, now: t0)
    let other = h.takeNotices(profile: b, tokens: ["trakt": t, "simkl": s])
    let first = h.takeNotices(profile: a, tokens: ["trakt": t, "simkl": s])
    h.refused("trakt", profile: a, token: t, now: t0.addingTimeInterval(5000))
    let second = h.takeNotices(profile: a, tokens: ["trakt": t, "simkl": s])
    #expect(other == [] && first == ["simkl", "trakt"] && second == [])
}

@Test func loginNoticeFallsAwayWithANewLogin() {
    var h = SyncLoginHealth()
    let a = UUID()
    h.refused("trakt", profile: a, token: SyncToken(accessToken: "old"), now: t0)
    let r = h.takeNotices(profile: a, tokens: ["trakt": SyncToken(accessToken: "new")])
    #expect(r == [])
}

@Test func acceptedLoginEndsTheRefusal() {
    var h = SyncLoginHealth()
    let a = UUID(), t = SyncToken(accessToken: "a")
    h.refused("simkl", profile: a, token: t, now: t0)
    h.accepted("simkl", profile: a, token: SyncToken(accessToken: "older"))   // a late answer for another login
    #expect(h.isExpired("simkl", profile: a, token: t))
    h.accepted("simkl", profile: a, token: t)
    #expect(!h.isExpired("simkl", profile: a, token: t))
}

@Test func unauthorizedNeverUsesUpAttempts() {
    #expect(SyncWriteResult.classify(status: 401) == .unauthorized)
    #expect(SyncWriteResult.failure(APIError.status(401)) == .unauthorized)
    var q = SyncQueue()
    let c = q.record(.markWatched, item: show, imdb: show.id, series: true, services: ["trakt"], now: t0)
    let e = q.enqueue(.scrobbleStop(id: "\(show.id):1:1", progress: 0.9, at: t0), services: ["trakt"], now: t0)!
    for _ in 0..<(SyncQueue.maxAttempts * 2) {
        do { let r = q.failChange(c.id, service: "trakt", createdAt: c.createdAt, result: .unauthorized); #expect(!r) }
        do { let r = q.fail(e.id, service: "trakt", result: .unauthorized); #expect(!r) }
    }
    #expect(q.due(for: "trakt").count == 1 && q.dueActions(for: "trakt").first?.attempts == 0 && q.deadLetters.isEmpty)
}

@Test func onlyAnAnswerThatRefusesTheLoginCountsAsRefusal() {
    for s in [400, 401, 403] { #expect(SyncLoginHealth.isRefusal(APIError.status(s))) }
    #expect(SyncLoginHealth.isRefusal(APIError.notConnected))   // no refresh token at all
    for s in [408, 429, 500, 503] { #expect(!SyncLoginHealth.isRefusal(APIError.status(s))) }
    #expect(!SyncLoginHealth.isRefusal(URLError(.notConnectedToInternet)))
}

@Test func refusedLoginIsReportedOnceAndEndsWithANewLogin() {
    var h = SyncLoginHealth()
    let p = UUID(), old = SyncToken(accessToken: "a", refreshToken: "r"), new = SyncToken(accessToken: "b", refreshToken: "s")
    #expect(!h.isExpired("trakt", profile: p, token: old) && h.mayRenew("trakt", profile: p, token: old, now: t0))
    do { let r = h.refused("trakt", profile: p, token: old, now: t0); #expect(r) }
    do { let r = h.refused("trakt", profile: p, token: old, now: t0.addingTimeInterval(1000)); #expect(!r) }   // told already
    #expect(h.isExpired("trakt", profile: p, token: old))
    #expect(!h.isExpired("trakt", profile: p, token: new) && !h.isExpired("trakt", profile: p, token: nil))
    #expect(!h.isExpired("simkl", profile: p, token: old) && !h.isExpired("trakt", profile: UUID(), token: old))
}

@Test func refusedLoginIsTriedAgainOnlyAfterAPause() {
    var h = SyncLoginHealth()
    let p = UUID(), old = SyncToken(accessToken: "a", refreshToken: "r"), new = SyncToken(accessToken: "b", refreshToken: "s")
    _ = h.refused("trakt", profile: p, token: old, now: t0)
    #expect(!h.mayRenew("trakt", profile: p, token: old, now: t0.addingTimeInterval(SyncLoginHealth.renewPause - 1)))
    #expect(h.mayRenew("trakt", profile: p, token: old, now: t0.addingTimeInterval(SyncLoginHealth.renewPause)))
    #expect(h.mayRenew("trakt", profile: p, token: new, now: t0))
}

// MARK: Pull when the app comes back

@Test func trackerPullOnReturnKeepsItsDistancePerProfile() {
    var g = TrackerPullGate()
    let a = UUID(), b = UUID()
    do { let r = g.admit(profile: a, now: t0, playing: false); #expect(r) }
    do { let r = g.admit(profile: a, now: t0.addingTimeInterval(TrackerPullGate.interval - 1), playing: false); #expect(!r) }
    do { let r = g.admit(profile: b, now: t0, playing: false); #expect(r) }
    do { let r = g.admit(profile: a, now: t0.addingTimeInterval(TrackerPullGate.interval), playing: false); #expect(r) }
    do { let r = g.admit(profile: a, now: t0.addingTimeInterval(-9000), playing: false); #expect(r) }   // clock set back
}

@Test func trackerPullWaitsDuringPlaybackAndRetriesAfterFailure() {
    var g = TrackerPullGate()
    let a = UUID()
    do { let r = g.admit(profile: a, now: t0, playing: true); #expect(!r) }
    do { let r = g.admit(profile: a, now: t0, playing: false); #expect(r) }   // playback did not use up the turn
    g.failed(profile: a)
    do { let r = g.admit(profile: a, now: t0.addingTimeInterval(1), playing: false); #expect(r) }
    g.note(profile: a, now: t0.addingTimeInterval(1000))   // a pull for another reason (login, profile switch)
    do { let r = g.admit(profile: a, now: t0.addingTimeInterval(1001), playing: false); #expect(!r) }
}

@Test func failedSendsCountAtMostOncePerHour() {
    var p = SyncAttemptPacer()
    let hour = SyncAttemptPacer.interval
    let r = [p.counts("a", now: t0), p.counts("a", now: t0.addingTimeInterval(hour - 1)), p.counts("b", now: t0.addingTimeInterval(1)),
             p.counts("a", now: t0.addingTimeInterval(hour)), p.counts("a", now: t0.addingTimeInterval(hour + 60)),
             p.counts("a", now: t0.addingTimeInterval(-9000))]   // clock set back: counts again
    #expect(r == [true, false, true, true, false, true])
}
