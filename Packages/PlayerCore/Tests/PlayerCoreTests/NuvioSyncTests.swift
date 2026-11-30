import Foundation
import Testing
@testable import PlayerCore

// Nuvio account sync, T7: one pass against a scripted fake of the account. Invented values only.

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)
private let clock = t0.addingTimeInterval(10 * 86400)
private let user = "00000000-0000-4000-8000-000000000001"
private let session = NuvioSession(accessToken: "AT1", refreshToken: "RT1", expiresAt: clock.addingTimeInterval(3600),
                                   userID: user)
private let profile2 = NuvioProfile(id: "00000000-0000-4000-8000-000000000102", userID: user, profileIndex: 2,
                                    name: "Zwei")

private func ms(_ seconds: Double) -> Int { Int(((t0.timeIntervalSince1970 + seconds) * 1000).rounded()) }

private func film(_ cid: String = "tt0137523", position: Int = 600_000, duration: Int = 6_000_000,
                  at: Double = 100) -> NuvioProgressRow {
    NuvioProgressRow(contentID: cid, contentType: "movie", videoID: cid, position: position, duration: duration,
                     lastWatched: ms(at))
}

private func episode(_ cid: String = "tt0903747", season: Int = 1, episode: Int, position: Int = 600_000,
                     at: Double = 100) -> NuvioProgressRow {
    NuvioProgressRow(contentID: cid, contentType: "series", videoID: "\(cid):\(season):\(episode)", season: season,
                     episode: episode, position: position, duration: 3_000_000, lastWatched: ms(at))
}

private func seen(_ cid: String, title: String? = "Titel", season: Int? = nil, episode: Int? = nil,
                  at: Double = 100) -> NuvioWatchedItem {
    NuvioWatchedItem(contentID: cid, contentType: season == nil ? "movie" : "series", title: title, season: season,
                     episode: episode, watchedAt: ms(at))
}

private func upsert(_ id: Int, _ row: NuvioProgressRow) -> NuvioProgressEvent {
    NuvioProgressEvent(eventID: id, operation: .upsert, progressKey: row.progressKey, row: row)
}

private func delete(_ id: Int, _ key: String) -> NuvioProgressEvent {
    NuvioProgressEvent(eventID: id, operation: .delete, progressKey: key, row: nil)
}

private func chosen(bootstrapped: Bool = true, cursor: Int = 0) -> NuvioState {
    var s = NuvioState()
    s.userID = user
    s.choose(profile2)
    if bootstrapped {
        s.bootstrapDone = true
        s.progressCursor = cursor
        s.watchedCursor = cursor
        s.lastPullAt = t0.addingTimeInterval(86400)
    }
    return s
}

private func named(_ id: String, type: String = "movie") -> MetaPreview { MetaPreview(id: id, type: type, name: "Lokal") }

private func push(_ cid: String = "tt0111161", at: Double = 200) -> NuvioProgressPush {
    NuvioProgressPush(contentID: cid, contentType: "movie", videoID: cid, position: 1000, duration: 2000,
                      lastWatched: ms(at))
}

/// A scripted account: snapshot, history, event logs; records every call; can fail chosen calls.
private final class FakeNuvio: NuvioSyncAPI, @unchecked Sendable {
    enum Call: Equatable {
        case profiles, progress, progressCursor, watchedCursor, push(Int)
        case progressDelta(Int), watched(Int), watchedDelta(Int)
    }

    private let lock = NSLock()
    var profileList: [NuvioProfile] = [profile2]
    var snapshot: [NuvioProgressRow] = []
    /// Unreadable rows the snapshot and the delta pages report besides their rows.
    var snapshotUnreadable = 0
    var deltaUnreadable = 0
    var history: [NuvioWatchedItem] = []
    var progressEvents: [NuvioProgressEvent] = []
    var watchedEvents: [NuvioWatchedEvent] = []
    /// Cursor values; nil = highest event id.
    var progressCursorValue: Int?
    var watchedCursorValue: Int?
    /// Delta pages in reverse order (the client must sort).
    var reversed = false
    var fail: @Sendable (Call) -> NuvioError? = { _ in nil }
    /// Pushes holding one of these content ids are refused with a 400 (review 2, finding 11).
    var refuse: Set<String> = []
    /// Pushes holding one of these progress keys are refused with a 400.
    var refuseKeys: Set<String> = []
    /// Runs after the profile call (a token refresh in the app stores a renewed session there).
    var afterProfiles: (@Sendable () -> Void)?
    private(set) var calls: [Call] = []
    private(set) var pushed: [[NuvioProgressPush]] = []
    private(set) var tokens: [String] = []

    private func log(_ c: Call, _ s: NuvioSession) throws {
        lock.withLock { calls.append(c); tokens.append(s.accessToken) }
        if let e = fail(c) { throw e }
    }

    func clearCalls() { lock.withLock { calls = [] } }

    func profiles(_ s: NuvioSession) async throws -> [NuvioProfile] { try log(.profiles, s); afterProfiles?(); return profileList }
    func progress(profile: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioProgressRow> {
        try log(.progress, s)
        let rows = Array(snapshot.prefix(200))
        return NuvioPage(rows: rows, received: rows.count + snapshotUnreadable)
    }
    func progressCursor(profile: Int, _ s: NuvioSession) async throws -> Int {
        try log(.progressCursor, s); return progressCursorValue ?? progressEvents.map(\.eventID).max() ?? 0
    }
    func watchedCursor(profile: Int, _ s: NuvioSession) async throws -> Int {
        try log(.watchedCursor, s); return watchedCursorValue ?? watchedEvents.map(\.eventID).max() ?? 0
    }
    func push(profile: Int, _ entries: [NuvioProgressPush], _ s: NuvioSession) async throws {
        try log(.push(entries.count), s)
        if entries.contains(where: { refuse.contains($0.contentID) || refuseKeys.contains(NuvioOutbox.key($0)) }) {
            throw NuvioError.status(400, code: "22P02")
        }
        lock.withLock { pushed.append(entries) }
    }
    func watched(profile: Int, page: Int, pageSize: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioWatchedItem> {
        try log(.watched(page), s)
        let from = (page - 1) * pageSize
        guard from < history.count else { return NuvioPage(rows: []) }
        return NuvioPage(rows: Array(history[from..<min(history.count, from + pageSize)]))
    }
    func progressDelta(profile: Int, since: Int, limit: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioProgressEvent> {
        try log(.progressDelta(since), s)
        return page(progressEvents.filter { $0.eventID > since }.sorted { $0.eventID < $1.eventID }, limit, \.eventID)
    }
    func watchedDelta(profile: Int, since: Int, limit: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioWatchedEvent> {
        try log(.watchedDelta(since), s)
        return page(watchedEvents.filter { $0.eventID > since }.sorted { $0.eventID < $1.eventID }, limit, \.eventID)
    }
    private func page<R>(_ all: [R], _ limit: Int, _ id: KeyPath<R, Int>) -> NuvioPage<R> {
        var rows = Array(all.prefix(limit))
        let last = rows.map { $0[keyPath: id] }.max()
        if reversed { rows.reverse() }
        return NuvioPage(rows: rows, received: rows.count + (rows.isEmpty ? 0 : deltaUnreadable), lastEventID: last)
    }
}

/// Counts lookups and the most that ran at once.
private actor Lookups {
    var calls: [String] = []
    var running = 0
    var peak = 0
    func begin(_ id: String) { calls.append(id); running += 1; peak = max(peak, running) }
    func end() { running -= 1 }
}

private func deps(_ api: FakeNuvio, lookups: Lookups? = nil, imdb: [String: String] = [:],
                  titles: Bool = true, idLookup: (@Sendable (MetaPreview) async -> NuvioIDLookup)? = nil,
                  currentSession: (@Sendable () async -> NuvioSession?)? = nil, at: Date = clock) -> NuvioSyncDependencies {
    NuvioSyncDependencies(
        api: api,
        imdbID: idLookup ?? { m in imdb[m.id].map { .found($0) } ?? NuvioIDLookup.notFound },
        meta: { m in
            await lookups?.begin(m.id)
            await Task.yield()
            await lookups?.end()
            return titles ? MetaPreview(id: m.id, type: m.type, name: "Name \(m.id)", poster: "https://example.org/x.jpg") : nil
        },
        now: { at }, currentSession: currentSession)
}

private func run(_ api: FakeNuvio, book: ProgressBook = ProgressBook(), state: NuvioState,
                 mode: NuvioSyncMode = .full, cooldownUntil: Date? = nil, lookups: Lookups? = nil,
                 imdb: [String: String] = [:], titles: Bool = true,
                 idLookup: (@Sendable (MetaPreview) async -> NuvioIDLookup)? = nil,
                 currentSession: (@Sendable () async -> NuvioSession?)? = nil, at: Date = clock) async -> NuvioSyncResult {
    await NuvioSync.run(mode, session: session, book: book, state: state, cooldownUntil: cooldownUntil,
                        using: deps(api, lookups: lookups, imdb: imdb, titles: titles, idLookup: idLookup,
                                    currentSession: currentSession, at: at))
}

// MARK: Bootstrap

@Test func nuvioSyncBootstrapOrderCursorsSnapshotHistoryDeltaThenPush() async {
    let api = FakeNuvio()
    api.snapshot = [film()]
    api.history = [seen("tt0068646")]
    api.progressCursorValue = 40
    api.watchedCursorValue = 7
    var s = chosen(bootstrapped: false)
    s.outbox.note(push(), now: t0)
    let r = await run(api, state: s)
    #expect(api.calls == [.profiles, .progressCursor, .watchedCursor, .progress, .watched(1),
                          .progressDelta(40), .watchedDelta(7), .push(1)])
    #expect(r.outcome == .ok && r.summary.bootstrapped && r.summary.pushed == 1)
    #expect(r.state.bootstrapDone && r.state.progressCursor == 40 && r.state.watchedCursor == 7)
    #expect(r.state.outbox.isEmpty && r.state.lastPullAt == clock)
    #expect(r.book.entries["tt0137523"]?.item.name == "Name tt0137523")
    #expect(r.book.entries["tt0068646"]?.finished == true)
    #expect(r.profile == profile2)
}

@Test func nuvioSyncHistoryPagingStopsAtShortPageAndGoesOnAfterPageTwenty() async {
    let api = FakeNuvio()
    api.history = (0..<1000).map { seen("tt\(1_000_000 + $0)", at: Double($0)) }
    _ = await run(api, state: chosen(bootstrapped: false))
    #expect(api.calls.filter { if case .watched = $0 { true } else { false } } == [.watched(1), .watched(2), .watched(3)])

    let big = FakeNuvio()
    big.history = (0..<(20 * 500 + 5)).map { seen("tt\(2_000_000 + $0)", at: Double($0)) }
    big.watchedCursorValue = 9
    let r = await run(big, state: chosen(bootstrapped: false))
    #expect(big.calls.filter { if case .watched = $0 { true } else { false } } == (1...20).map { .watched($0) })
    // Review 2, finding 6: not finished yet and said so; no delta before the bootstrap is complete.
    #expect(!r.state.bootstrapDone && r.book.entries.count == 10_000 && r.outcome == .partial && r.summary.moreToPull)
    #expect(r.state.bootstrapResume == NuvioBootstrapResume(progressCursor: 0, watchedCursor: 9, nextWatchedPage: 20))
    #expect(!big.calls.contains { if case .watchedDelta = $0 { true } else { false } })
    big.clearCalls()
    let rest = await run(big, book: r.book, state: r.state)
    #expect(big.calls == [.profiles, .watched(20), .watched(21), .progressDelta(0), .watchedDelta(9)])
    #expect(rest.state.bootstrapDone && rest.state.bootstrapResume == nil && rest.book.entries.count == 10_005)
    #expect(rest.outcome == .ok && rest.summary.bootstrapped && rest.state.watchedCursor == 9)
}

@Test func nuvioSyncBootstrapDoneMakesNoSnapshotCall() async {
    let api = FakeNuvio()
    api.snapshot = [film()]
    _ = await run(api, state: chosen())
    #expect(api.calls == [.profiles, .progressDelta(0), .watchedDelta(0)])
}

@Test func nuvioSyncInterruptedBootstrapCommitsNothingAndResumes() async {
    let api = FakeNuvio()
    api.snapshot = [film()]
    api.history = (0..<600).map { seen("tt\(3_000_000 + $0)") }
    api.progressEvents = [upsert(5, film("tt0068646"))]
    api.progressCursorValue = 4
    api.fail = { $0 == .watched(2) ? .offline : nil }
    let first = await run(api, state: chosen(bootstrapped: false))
    #expect(first.outcome == .offline)
    #expect(first.book == ProgressBook() && !first.state.bootstrapDone)
    #expect(first.state.progressCursor == nil && first.state.watchedCursor == nil && first.state.lastPullAt == nil)

    api.fail = { _ in nil }
    let second = await run(api, book: first.book, state: first.state)
    #expect(second.outcome == .ok && second.state.bootstrapDone && second.state.progressCursor == 5)
    #expect(second.book.entries.count == 602)
}

@Test func nuvioSyncFirstConnectUploadsNoLocalProgress() async {
    var book = ProgressBook()
    book.record(id: "tt0111161", item: named("tt0111161"), position: 900, duration: 6000, now: t0)
    let api = FakeNuvio()
    api.snapshot = [film()]
    let r = await run(api, book: book, state: chosen(bootstrapped: false))
    #expect(!api.calls.contains { if case .push = $0 { true } else { false } })
    #expect(api.pushed.isEmpty && r.state.outbox.isEmpty && r.book.entries["tt0111161"] == book.entries["tt0111161"])
}

// MARK: Profile check

@Test func nuvioSyncEachProfileCheckStopsBeforeAnyOtherCall() async {
    var outboxState = chosen()
    outboxState.outbox.note(push(), now: t0)
    var book = ProgressBook()
    book.record(id: "tt0111161", item: named("tt0111161"), position: 900, duration: 6000, now: t0)

    var none = outboxState
    none.clearProfile()
    let api0 = FakeNuvio()
    let r0 = await run(api0, book: book, state: none)
    #expect(r0.outcome == .notChosen && api0.calls.isEmpty)

    let cases: [([NuvioProfile], NuvioSyncOutcome)] = [
        ([NuvioProfile(id: "x1", profileIndex: 1, name: "Eins")], .profileMissing),
        ([NuvioProfile(id: "00000000-0000-4000-8000-0000000009FF", profileIndex: 2, name: "Neu")], .profileReplaced),
        ([NuvioProfile(id: profile2.id, profileIndex: 2, name: "Zwei", pinEnabled: true)], .pinProtected),
    ]
    for (list, expected) in cases {
        let api = FakeNuvio()
        api.profileList = list
        let r = await run(api, book: book, state: outboxState)
        #expect(r.outcome == expected)
        #expect(api.calls == [.profiles])
        #expect(r.state == outboxState && r.book == book && r.changes.isEmpty && r.profile == nil)
    }
}

@Test func nuvioSyncAnotherAccountResetsStateAndStops() async {
    var s = chosen()
    s.userID = "00000000-0000-4000-8000-0000000000BB"
    s.outbox.note(push(), now: t0)
    let api = FakeNuvio()
    let r = await run(api, state: s)
    #expect(r.outcome == .notChosen && api.calls.isEmpty)
    #expect(r.state.userID == user && r.state.outbox.isEmpty && r.state.profileIndex == nil)
}

@Test func nuvioSyncSignedOutAtProfiles() async {
    let api = FakeNuvio()
    api.fail = { $0 == .profiles ? .signedOut : nil }
    let r = await run(api, state: chosen())
    #expect(r.outcome == .signedOut && api.calls == [.profiles])
}

// MARK: Push

@Test func nuvioSyncPushFailureKeepsOutbox() async {
    var s = chosen()
    s.outbox.note(push(), now: t0)
    let api = FakeNuvio()
    api.fail = { if case .push = $0 { .offline } else { nil } }
    let r = await run(api, state: s)
    #expect(r.outcome == .offline && api.calls == [.profiles, .progressDelta(0), .watchedDelta(0), .push(1)])
    #expect(r.state.outbox.entries == s.outbox.entries && r.state.outbox.lastAttemptAt == clock)

    let refused = FakeNuvio()
    refused.fail = { if case .push = $0 { .status(500, code: nil) } else { nil } }
    let r2 = await run(refused, state: s)
    #expect(r2.outcome == .partial && r2.summary.pushError == .status(500, code: nil))
    #expect(r2.state.outbox.entries == s.outbox.entries)
    #expect(refused.calls == [.profiles, .progressDelta(0), .watchedDelta(0), .push(1)])
}

@Test func nuvioSyncPushOnlyHonoursThrottleAndPullsNothing() async {
    var s = chosen()
    s.outbox.note(push(), now: t0)
    s.outbox.failed(now: clock.addingTimeInterval(-30))
    let api = FakeNuvio()
    let waiting = await run(api, state: s, mode: .pushOnly(force: false))
    #expect(waiting.outcome == .ok && api.calls.isEmpty && waiting.state == s)
    let forced = await run(api, state: s, mode: .pushOnly(force: true))
    #expect(forced.outcome == .ok && api.calls == [.profiles, .push(1)] && forced.state.outbox.isEmpty)
}

@Test func nuvioSyncPulledRowsAreNeverQueued() async {
    let api = FakeNuvio()
    api.snapshot = [film(), episode(episode: 1)]
    api.progressEvents = [upsert(3, film("tt0068646"))]
    var book = ProgressBook()
    book.record(id: "tt0903747:1:1", item: named("tt0903747", type: "series"), season: 1, episode: 1, position: 100,
                duration: 3000, now: t0)
    let r = await run(api, book: book, state: chosen(bootstrapped: false))
    #expect(r.state.outbox.isEmpty && r.summary.merged >= 2)
    api.clearCalls()
    _ = await run(api, book: r.book, state: r.state)
    #expect(!api.calls.contains { if case .push = $0 { true } else { false } })
}

// MARK: Delta

@Test func nuvioSyncDeltaFullPageAsksForNextAndStoresHighestEvent() async {
    let api = FakeNuvio()
    api.progressEvents = (1...1003).map { upsert($0, film("tt\(4_000_000 + $0)", at: Double($0))) }
    var book = ProgressBook()
    for i in 1...1003 { book.record(id: "tt\(4_000_000 + i)", item: named("tt\(4_000_000 + i)"), position: 1, duration: 6000, now: t0) }
    let r = await run(api, book: book, state: chosen())
    #expect(api.calls.filter { if case .progressDelta = $0 { true } else { false } } == [.progressDelta(0), .progressDelta(1000)])
    #expect(r.state.progressCursor == 1003 && r.outcome == .ok && r.summary.merged == 1003)
}

@Test func nuvioSyncDeltaOutOfOrderIsAppliedAscending() async {
    let api = FakeNuvio()
    api.reversed = true
    api.progressEvents = [upsert(11, film(position: 100_000, at: 500)), delete(12, "tt0137523"),
                          delete(13, "tt0111161"), upsert(14, film("tt0111161", position: 900_000, at: 500)),
                          upsert(15, film("tt0068646", position: 100_000, at: 500)),
                          upsert(16, film("tt0068646", position: 200_000, at: 600))]
    var book = ProgressBook()
    for id in ["tt0137523", "tt0111161", "tt0068646"] {
        book.record(id: id, item: named(id), position: 1, duration: 6000, now: t0)
    }
    let r = await run(api, book: book, state: chosen(cursor: 10))
    #expect(r.book.entries["tt0137523"] == nil)
    #expect(r.book.entries["tt0111161"]?.position == 900)
    #expect(r.book.entries["tt0068646"]?.position == 200)
    #expect(r.state.progressCursor == 16)
}

@Test func nuvioSyncUpsertThenDeleteEndsDeletedAndReverseEndsUpserted() async {
    var book = ProgressBook()
    book.record(id: "tt0137523", item: named("tt0137523"), position: 600, duration: 6000, now: t0)
    let s = chosen()

    let a = FakeNuvio()
    a.progressEvents = [upsert(1, film(position: 900_000, at: 500)), delete(2, "tt0137523")]
    let r1 = await run(a, book: book, state: s)
    #expect(r1.book.entries["tt0137523"] == nil && r1.summary.deleted == 1)

    let b = FakeNuvio()
    b.progressEvents = [delete(1, "tt0137523"), upsert(2, film(position: 900_000, at: 500))]
    let r2 = await run(b, book: book, state: s)
    #expect(r2.book.entries["tt0137523"]?.position == 900 && r2.summary.deleted == 0)
}

@Test func nuvioSyncDeleteKeepsProtectedAndNewerLocalEntries() async {
    var book = ProgressBook()
    book.record(id: "tt0137523", item: named("tt0137523"), position: 600, duration: 6000, now: t0)
    book.record(id: "tt0111161", item: named("tt0111161"), position: 600, duration: 6000, now: t0)
    book.record(id: "tt0068646", item: named("tt0068646"), position: 600, duration: 6000, now: t0.addingTimeInterval(2 * 86400))
    var s = chosen()
    s.outbox.note(push("tt0111161"), now: t0)
    let api = FakeNuvio()
    api.progressEvents = [delete(1, "tt0137523"), delete(2, "tt0111161"), delete(3, "tt0068646")]
    api.fail = { if case .push = $0 { .status(500, code: nil) } else { nil } }
    let r = await run(api, book: book, state: s)
    #expect(r.book.entries["tt0137523"] == nil)
    #expect(r.book.entries["tt0111161"] != nil && r.book.entries["tt0068646"] != nil)
}

@Test func nuvioSyncErrorInSecondPageKeepsCursorAtMergedData() async {
    let api = FakeNuvio()
    api.progressEvents = (1...1500).map { upsert($0, film("tt\(5_000_000 + $0)", at: Double($0))) }
    api.fail = { $0 == .progressDelta(1000) ? .offline : nil }
    var book = ProgressBook()
    for i in 1...1500 { book.record(id: "tt\(5_000_000 + i)", item: named("tt\(5_000_000 + i)"), position: 1, duration: 6000, now: t0) }
    let s = chosen()
    let r = await run(api, book: book, state: s)
    #expect(r.outcome == .offline)
    #expect(r.state.progressCursor == 1000 && r.state.watchedCursor == 0 && r.state.lastPullAt == s.lastPullAt)
    #expect(r.book.entries["tt\(5_000_000 + 1000)"]?.position == 600)
    #expect(r.book.entries["tt\(5_000_000 + 1001)"]?.position == 1)
    #expect(!api.calls.contains { if case .watchedDelta = $0 { true } else { false } })

    api.fail = { _ in nil }
    let again = await run(api, book: r.book, state: r.state)
    #expect(again.outcome == .ok && again.state.progressCursor == 1500)
    #expect(again.book.entries["tt\(5_000_000 + 1500)"]?.position == 600)
}

@Test func nuvioSyncDeltaPageCapLeavesRestForNextPass() async {
    let api = FakeNuvio()
    api.progressEvents = (1...10_500).map { delete($0, "tt\(6_000_000 + $0)") }
    let r = await run(api, state: chosen())
    #expect(api.calls.filter { if case .progressDelta = $0 { true } else { false } }.count == 10)
    #expect(r.outcome == .partial && r.summary.moreToPull && r.state.progressCursor == 10_000)
    api.clearCalls()
    let next = await run(api, book: r.book, state: r.state)
    #expect(api.calls.filter { if case .progressDelta = $0 { true } else { false } } == [.progressDelta(10_000)])
    #expect(next.outcome == .ok && next.state.progressCursor == 10_500)
}

@Test func nuvioSyncUnreadableRowsMoveCursorAndCount() async {
    let api = FakeNuvio()
    api.progressEvents = [upsert(4, film("kitsu:12")), upsert(5, film(at: 300))]
    let r = await run(api, state: chosen())
    #expect(r.summary.skipped == 1 && r.state.skipped == 1 && r.state.progressCursor == 5)
    #expect(r.book.entries.count == 1)
}

// MARK: 429

@Test func nuvioSyncRateLimitStartsCooldownAndCooldownBlocksCalls() async {
    let api = FakeNuvio()
    api.fail = { if case .watchedDelta = $0 { .rateLimited } else { nil } }
    api.progressEvents = [upsert(1, film(at: 300))]
    let r = await run(api, state: chosen())
    let until = clock.addingTimeInterval(NuvioSync.cooldown)
    #expect(r.outcome == .rateLimited(until: until) && r.cooldownUntil == until)
    #expect(r.state.progressCursor == 1 && r.state.watchedCursor == 0 && r.state.staged.count == 1)

    api.clearCalls()
    api.fail = { _ in nil }
    let blocked = await run(api, book: r.book, state: r.state, cooldownUntil: until)
    #expect(blocked.outcome == .rateLimited(until: until) && api.calls.isEmpty && blocked.state == r.state)
    let after = await run(api, book: r.book, state: r.state, cooldownUntil: clock)
    #expect(after.outcome == .ok && !api.calls.isEmpty)
}

// MARK: Ids, titles, tombstones

@Test func nuvioSyncTMDBRowsUseIMDbIdAndRoundTripForDeletes() async {
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, film("tmdb:550", at: 300)), upsert(2, film("tmdb:551", at: 300))]
    let r = await run(api, state: chosen(), imdb: ["tmdb:550": "tt0137523"])
    #expect(r.book.entries["tt0137523"] != nil && r.book.entries["tmdb:551"] != nil)
    #expect(r.state.remoteIDs == [NuvioIDLink(local: "tt0137523", remote: "tmdb:550", series: false)])
    // tmdb:551 has no IMDb id (yet): it keeps its provisional id, one attempt counted.
    #expect(r.state.pendingIDs == [NuvioPendingID(number: 551, series: false, lastWatched: ms(300), attempts: 1)])

    api.progressEvents.append(delete(3, "tmdb:550"))
    var s = r.state
    s.lastPullAt = clock.addingTimeInterval(1)
    let r2 = await run(api, book: r.book, state: s)
    #expect(r2.book.entries["tt0137523"] == nil && r2.summary.deleted == 1)
}

@Test func nuvioSyncNamelessRowsWaitAndLookupsAreBounded() async {
    let api = FakeNuvio()
    api.progressEvents = (1...50).map { upsert($0, film("tt\(7_000_000 + $0)", at: Double($0))) }
    let none = await run(api, state: chosen(), titles: false)
    #expect(none.book.entries.isEmpty && none.state.staged.count == 50 && none.summary.staged == 50)

    let lookups = Lookups()
    let r = await run(api, book: none.book, state: none.state, lookups: lookups)
    let asked = await lookups.calls.count, peak = await lookups.peak
    #expect(asked == 40 && peak <= NuvioSync.lookupWidth)
    #expect(r.book.entries.count == 40 && r.state.staged.count == 10)
    #expect(r.book.entries["tt\(7_000_000 + 50)"]?.item.name == "Name tt7000050")   // newest first
    let rest = await run(api, book: r.book, state: r.state)
    #expect(rest.book.entries.count == 50 && rest.state.staged.isEmpty)
}

@Test func nuvioSyncKnownLocalTitleMergesWithoutLookup() async {
    var book = ProgressBook()
    book.record(id: "tt0903747:1:1", item: MetaPreview(id: "tt0903747", type: "series", name: "Serie"), season: 1,
                episode: 1, position: 100, duration: 3000, now: t0)
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, episode(episode: 2, at: 300))]
    let lookups = Lookups()
    let r = await run(api, book: book, state: chosen(), lookups: lookups)
    let asked = await lookups.calls
    #expect(asked.isEmpty)
    #expect(r.book.entries["tt0903747:1:2"]?.item.name == "Serie")
}

@Test func nuvioSyncTombstonedTitlesStayOut() async {
    var s = chosen(bootstrapped: false)
    s.tombstone(itemID: "tt0137523", kind: .markedUnwatched, at: t0.addingTimeInterval(1000))
    s.tombstone(itemID: "tt0903747", kind: .removedFromContinue, at: t0.addingTimeInterval(1000))
    let api = FakeNuvio()
    api.snapshot = [film(at: 500), episode(episode: 3, at: 500)]
    api.history = [seen("tt0137523", at: 400), seen("tt0903747", season: 1, episode: 1, at: 400)]
    let lookups = Lookups()
    let r = await run(api, state: s, lookups: lookups)
    #expect(r.book.entries["tt0137523"] == nil && r.book.entries["tt0903747:1:3"] == nil)
    #expect(r.book.entries["tt0903747:1:1"]?.finished == true)   // watched history passes a continue-removal
    // The episode's series title comes from the lookup (review 2, finding 5), never from the item's `title`.
    let asked = await lookups.calls
    #expect(r.state.staged.isEmpty && asked == ["tt0903747"])
    #expect(r.book.entries["tt0903747:1:1"]?.item.name == "Name tt0903747")
    #expect(r.state.tombstones.count == 2)
}

// MARK: Convergence

@Test func nuvioSyncSecondPassChangesNothing() async {
    let api = FakeNuvio()
    api.snapshot = [film(at: 50), film("tmdb:550", at: 60), episode(episode: 1, at: 70), film("kitsu:9", at: 80)]
    api.history = [seen("tt0068646", at: 40), seen("tmdb:1396", title: nil, season: 1, episode: 1, at: 30)]
    api.progressEvents = [upsert(3, film("tt0111161", at: 90)), delete(4, "tt0137523")]
    api.watchedEvents = [NuvioWatchedEvent(eventID: 2, operation: .upsert, item: seen("tt0110912", at: 95))]
    api.progressCursorValue = 2
    api.watchedCursorValue = 1
    var s = chosen(bootstrapped: false)
    s.outbox.note(push("tt0109830"), now: t0)
    let imdb = ["tmdb:550": "tt0120737", "tmdb:1396": "tt0903747"]
    let first = await run(api, state: s, imdb: imdb)
    #expect(first.outcome == .ok && first.summary.merged > 0 && first.summary.skipped == 1)
    let second = await run(api, book: first.book, state: first.state, imdb: imdb)
    #expect(second.outcome == .ok)
    #expect(second.book == first.book && second.state == first.state)
    #expect(second.summary.merged == 0 && second.summary.deleted == 0 && second.summary.pushed == 0)
}

@Test func nuvioSyncChangesReplayOntoLiveValuesKeepWhatChangedMeanwhile() async {
    var s = chosen()
    s.outbox.note(push("tt0109830", at: 200), now: t0)
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, film(at: 300))]
    let r = await run(api, state: s)

    var replayBook = ProgressBook()
    var replayState = s
    r.changes.apply(to: &replayBook, state: &replayState)
    #expect(replayBook == r.book && replayState == r.state)

    // Meanwhile the app recorded a play and noted a newer push for the same key.
    var liveBook = ProgressBook()
    liveBook.record(id: "tt0068646", item: named("tt0068646"), position: 900, duration: 6000, now: clock)
    var liveState = s
    liveState.outbox.note(push("tt0109830", at: 250), now: clock)
    r.changes.apply(to: &liveBook, state: &liveState)
    #expect(liveBook.entries["tt0068646"] != nil && liveBook.entries["tt0137523"] != nil)
    #expect(liveState.outbox.entries.count == 1 && liveState.progressCursor == 1)
}

// MARK: Review 2: ids (findings 1, 2, 3, 5)

private final class Box<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ v: T) { stored = v }
    var value: T {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

private actor Counter {
    var n = 0
    func bump() { n += 1 }
}

@Test func nuvioSyncFilmAndSeriesSharingATMDBNumberStayApart() async {
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, film("tmdb:550", at: 300)), upsert(2, episode("tmdb:550", episode: 1, at: 310))]
    let byKind: @Sendable (MetaPreview) async -> NuvioIDLookup = { m in .found(m.type == "movie" ? "tt0137523" : "tt0903747") }
    let r = await run(api, state: chosen(), idLookup: byKind)
    #expect(r.book.entries["tt0137523"]?.item.name == "Name tt0137523" && r.book.entries["tt0137523"]?.item.type == "movie")
    #expect(r.book.entries["tt0903747:1:1"]?.item.name == "Name tt0903747")
    #expect(r.book.entries["tt0137523:1:1"] == nil && r.book.entries.count == 2)
    #expect(Set(r.state.remoteIDs) == [NuvioIDLink(local: "tt0137523", remote: "tmdb:550", series: false),
                                       NuvioIDLink(local: "tt0903747", remote: "tmdb:550", series: true)])
    // Deletes of both keys reach their own title.
    api.progressEvents += [delete(3, "tmdb:550_s1e1")]
    var s = r.state
    s.lastPullAt = clock.addingTimeInterval(1)
    let r2 = await run(api, book: r.book, state: s, idLookup: byKind)
    #expect(r2.book.entries["tt0903747:1:1"] == nil && r2.book.entries["tt0137523"] != nil && r2.summary.deleted == 1)
}

@Test func nuvioSyncLookupFailingThenSucceedingEndsWithOneTitle() async {
    var book = ProgressBook()
    book.record(id: "tt0137523", item: named("tt0137523"), position: 60, duration: 6000, now: t0)
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, film("tmdb:550", at: 300))]
    let first = await run(api, book: book, state: chosen(), idLookup: { _ in .unavailable })
    #expect(first.book.entries["tmdb:550"]?.position == 600 && first.state.pendingIDs.count == 1)
    #expect(first.state.pendingIDs.first?.attempts == 0 && first.summary.pendingIDs == 1)
    let second = await run(api, book: first.book, state: first.state, imdb: ["tmdb:550": "tt0137523"])
    #expect(second.book.entries["tmdb:550"] == nil && second.book.entries.count == 1)
    let e = second.book.entries["tt0137523"]
    #expect(e?.position == 600 && e?.item.name == "Lokal" && e?.item.id == "tt0137523")
    #expect(second.state.pendingIDs.isEmpty && second.summary.pendingIDs == 0)
    // Again: nothing changes (the step is idempotent, the link is used directly).
    let third = await run(api, book: second.book, state: second.state, imdb: ["tmdb:550": "tt0137523"])
    #expect(third.book == second.book && third.state == second.state)
}

@Test func nuvioSyncNoIMDbIdStopsAskingAfterTheAttemptLimit() async {
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, film("tmdb:551", at: 300))]
    let asked = Counter()
    let none: @Sendable (MetaPreview) async -> NuvioIDLookup = { _ in await asked.bump(); return .notFound }
    var r = await run(api, state: chosen(), idLookup: none)
    for _ in 1..<NuvioState.maxIDAttempts { r = await run(api, book: r.book, state: r.state, idLookup: none) }
    #expect(await asked.n == NuvioState.maxIDAttempts && r.state.pendingIDs.isEmpty)
    #expect(r.book.entries["tmdb:551"] != nil)
    // A new row of the title is not looked up again.
    api.progressEvents.append(upsert(2, film("tmdb:551", position: 900_000, at: 400)))
    let later = await run(api, book: r.book, state: r.state, idLookup: none)
    #expect(await asked.n == NuvioState.maxIDAttempts && later.book.entries["tmdb:551"]?.position == 900)
}

@Test func nuvioSyncTombstoneUnderIMDbIdBlocksARowArrivingAsTMDB() async {
    var s = chosen()
    s.tombstone(itemID: "tt0137523", kind: .markedUnwatched, at: t0.addingTimeInterval(1000))
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, film("tmdb:550", at: 500))]
    // Link not known yet: the provisional entry is dropped when the title moves to its IMDb id.
    let r = await run(api, state: s, imdb: ["tmdb:550": "tt0137523"])
    #expect(r.book.entries.isEmpty && r.state.tombstones.map(\.itemID) == ["tt0137523"])
    // Link known: the row is filtered at once.
    let again = FakeNuvio()
    again.progressEvents = [upsert(1, film("tmdb:550", position: 700_000, at: 600))]
    let r2 = await run(again, state: r.state, imdb: ["tmdb:550": "tt0137523"])
    #expect(r2.book.entries.isEmpty && r2.state.staged.isEmpty)
    // A tombstone under the provisional id moves with the title.
    var t = chosen()
    t.tombstone(itemID: "tmdb:550", kind: .removedFromContinue, at: t0.addingTimeInterval(1000))
    var book = ProgressBook()
    book.record(id: "tmdb:550", item: named("tmdb:550"), position: 5900, duration: 6000, now: t0)
    _ = NuvioSync.apply(.rekey(from: "tmdb:550", to: "tt0137523", series: false), book: &book, state: &t)
    #expect(t.tombstones.map(\.itemID) == ["tt0137523"] && book.entries["tt0137523"]?.finished == true)
    // A book entry under the provisional id that a tombstone of the IMDb id blocks is dropped on the move.
    var u = chosen()
    u.tombstone(itemID: "tt0137523", kind: .removedFromContinue, at: t0.addingTimeInterval(1000))
    var b2 = ProgressBook()
    b2.record(id: "tmdb:550", item: named("tmdb:550"), position: 600, duration: 6000, now: t0)
    _ = NuvioSync.apply(.rekey(from: "tmdb:550", to: "tt0137523", series: false), book: &b2, state: &u)
    #expect(b2.entries.isEmpty)
}

@Test func nuvioSyncCancelledDuringIDLookupsCommitsTheBootstrapButNoRekey() async {
    let api = FakeNuvio()
    api.snapshot = [film("tmdb:550", at: 300)]
    let handle = Box<Task<NuvioSyncResult, Never>?>(nil)
    let task = Task {
        await run(api, state: chosen(bootstrapped: false), idLookup: { _ in
            while handle.value == nil { await Task.yield() }
            handle.value?.cancel()
            return .found("tt0137523")
        })
    }
    handle.value = task
    let r = await task.value
    #expect(r.outcome == .cancelled && r.state.bootstrapDone)
    #expect(r.state.pendingIDs.count == 1 && r.state.remoteIDs.isEmpty && r.state.staged.map(\.itemID) == ["tmdb:550"])
    #expect(!r.changes.steps.contains { if case .rekey = $0 { true } else { false } })
    #expect(!api.calls.contains { if case .push = $0 { true } else { false } })
    let next = await run(api, book: r.book, state: r.state, imdb: ["tmdb:550": "tt0137523"])
    #expect(next.book.entries["tt0137523"]?.item.name == "Name tt0137523" && next.book.entries.count == 1)
}

@Test func nuvioSyncRekeyMergesByTheNormalRuleAndMovesEverything() {
    var book = ProgressBook()
    book.record(id: "tt0137523", item: named("tt0137523"), position: 5900, duration: 6000, now: t0)      // finished
    book.record(id: "tmdb:550", item: MetaPreview(id: "tmdb:550", type: "movie", name: "Provisorisch"), position: 90,
                duration: 6000, now: t0.addingTimeInterval(10))                                          // newer, short
    var s = chosen()
    s.notePending(NuvioPendingID(number: 550, series: false, lastWatched: 1))
    s.stage(NuvioStaged(itemID: "tmdb:550", row: film("tmdb:550", at: 400), stagedAt: clock))
    s.outbox.note(push("tt0137523", at: 300), now: t0)
    s.outbox.note(push("tmdb:550", at: 250), now: t0)
    let step = NuvioSyncChange.rekey(from: "tmdb:550", to: "tt0137523", series: false)
    _ = NuvioSync.apply(step, book: &book, state: &s)
    // The short newer session does not reopen the finished title; the local title stays.
    #expect(book.entries.count == 1 && book.entries["tt0137523"]?.finished == true)
    #expect(book.entries["tt0137523"]?.item.name == "Lokal")
    #expect(s.staged.map(\.itemID) == ["tt0137523"] && s.pendingIDs.isEmpty)
    // The outbox entry queued under the IMDb id goes out under the account's id; the newer one wins.
    #expect(s.outbox.keys == ["tmdb:550"] && s.outbox.entries["tmdb:550"]?.push.lastWatched == ms(300))
    #expect(s.outbox.entries["tmdb:550"]?.push.videoID == "tmdb:550")
    let once = (book, s)
    _ = NuvioSync.apply(step, book: &book, state: &s)
    #expect(book == once.0 && s == once.1)
    // A newer unfinished entry past the reopen limits wins; a tie keeps the target.
    var b2 = ProgressBook()
    b2.record(id: "tt0137523", item: named("tt0137523"), position: 600, duration: 6000, now: t0)
    b2.record(id: "tmdb:550", item: MetaPreview(id: "tmdb:550", type: "movie", name: "P"), position: 1200, duration: 6000, now: t0)
    b2.rekeyNuvio(from: "tmdb:550", to: "tt0137523", series: false)
    #expect(b2.entries["tt0137523"]?.position == 600)
    b2.record(id: "tmdb:550", item: MetaPreview(id: "tmdb:550", type: "movie", name: "P"), position: 1200, duration: 6000,
              now: t0.addingTimeInterval(5))
    b2.rekeyNuvio(from: "tmdb:550", to: "tt0137523", series: false)
    #expect(b2.entries["tt0137523"]?.position == 1200 && b2.entries.count == 1)
}

@Test func nuvioSyncFutureDatedStagedRowDoesNotBeatALaterLocalPlay() async {
    let api = FakeNuvio()
    // The account row claims a time a day after the pass.
    api.progressEvents = [upsert(1, NuvioProgressRow(contentID: "tt0137523", contentType: "movie", videoID: "tt0137523",
                                                     position: 4_000_000, duration: 6_000_000,
                                                     lastWatched: Int((clock.timeIntervalSince1970 + 86400) * 1000)))]
    let staged = await run(api, state: chosen(), titles: false)
    #expect(staged.state.staged.count == 1)
    var book = staged.book
    book.record(id: "tt0137523", item: MetaPreview(id: "tt0137523", type: "movie", name: ""), position: 900,
                duration: 6000, now: clock.addingTimeInterval(3600))
    let later = await run(api, book: book, state: staged.state, at: clock.addingTimeInterval(7200))
    #expect(later.book.entries["tt0137523"]?.position == 900 && later.state.staged.isEmpty)
}

@Test func nuvioSyncEpisodeWatchedItemTitleIsNotTheSeriesName() async {
    var book = ProgressBook()
    book.record(id: "tt0903747:1:1", item: MetaPreview(id: "tt0903747", type: "series", name: "Alt"), season: 1,
                episode: 1, position: 100, duration: 3000, now: t0)
    book.record(id: "tt0903747:1:2", item: MetaPreview(id: "tt0903747", type: "series", name: "Neu"), season: 1,
                episode: 2, position: 100, duration: 3000, now: t0.addingTimeInterval(60))
    let api = FakeNuvio()
    api.watchedEvents = [NuvioWatchedEvent(eventID: 1, operation: .upsert,
                                           item: seen("tt0903747", title: "Breaking Bad S01E05", season: 1, episode: 5)),
                         NuvioWatchedEvent(eventID: 2, operation: .upsert,
                                           item: seen("tt0959621", title: "Andere S02E01", season: 2, episode: 1))]
    let lookups = Lookups()
    let r = await run(api, book: book, state: chosen(), lookups: lookups)
    // Known series: the newest local name; unknown series: the looked-up title, never the item's `title`.
    #expect(r.book.entries["tt0903747:1:5"]?.item.name == "Neu")
    #expect(r.book.entries["tt0959621:2:1"]?.item.name == "Name tt0959621")
    #expect(await lookups.calls == ["tt0959621"])
}

// MARK: Review 2: pass order, outbox, drops (findings 4, 6, 11)

@Test func nuvioSyncStaleOutboxEntryIsDroppedByANewerAccountRow() async {
    var book = ProgressBook()
    book.record(id: "tt0137523", item: named("tt0137523"), position: 200, duration: 6000, now: t0)
    book.record(id: "tt0111161", item: named("tt0111161"), position: 200, duration: 6000, now: t0)
    var s = chosen()
    s.outbox.note(push("tt0137523", at: 200), now: t0)
    s.outbox.note(push("tt0111161", at: 400), now: t0)
    let api = FakeNuvio()
    api.progressEvents = [upsert(1, film(position: 3_000_000, at: 300)), upsert(2, film("tt0111161", at: 300))]
    let r = await run(api, book: book, state: s)
    #expect(api.pushed.map { $0.map(\.contentID) } == [["tt0111161"]])
    #expect(r.state.outbox.isEmpty && r.book.entries["tt0137523"]?.position == 3000)
    #expect(api.calls == [.profiles, .progressDelta(0), .watchedDelta(0), .push(1)])
}

@Test func nuvioSyncPullErrorEndsThePassBeforeThePush() async {
    var s = chosen()
    s.outbox.note(push(), now: t0)
    let api = FakeNuvio()
    api.fail = { if case .watchedDelta = $0 { .status(500, code: nil) } else { nil } }
    let r = await run(api, state: s)
    #expect(r.outcome == .failed(.status(500, code: nil)) && api.pushed.isEmpty && r.state.outbox.keys == s.outbox.keys)
}

@Test func nuvioSyncStagedOverflowIsCountedAndReported() async {
    let api = FakeNuvio()
    let n = NuvioState.maxStaged + 5
    api.progressEvents = (1...n).map { upsert($0, film("tt\(8_000_000 + $0)", at: Double($0))) }
    let r = await run(api, state: chosen(), titles: false)
    #expect(r.state.staged.count == NuvioState.maxStaged && r.summary.staged == NuvioState.maxStaged)
    #expect(r.summary.skipped == 5 && r.state.skipped == 5 && r.summary.moreToPull && r.outcome == .partial)

    // In a bootstrap the overflow keeps it from finishing (it starts over later).
    let boot = FakeNuvio()
    boot.history = (1...n).map { seen("tt\(9_000_000 + $0)", title: "x", season: 1, episode: 1, at: Double($0)) }
    let b = await run(boot, state: chosen(bootstrapped: false), titles: false)
    #expect(!b.state.bootstrapDone && b.state.bootstrapResume == nil && b.summary.skipped == 5 && b.summary.moreToPull)
    #expect(b.outcome == .partial && !boot.calls.contains { if case .watchedDelta = $0 { true } else { false } })
}

@Test func nuvioSyncFullSnapshotIsReported() async {
    let api = FakeNuvio()
    api.snapshot = (1...250).map { film("tt\(1_100_000 + $0)", at: Double($0)) }
    let r = await run(api, state: chosen(bootstrapped: false))
    #expect(r.summary.snapshotCapped && r.state.bootstrapDone)
    let small = FakeNuvio()
    small.snapshot = [film()]
    #expect(await run(small, state: chosen(bootstrapped: false)).summary.snapshotCapped == false)
}

@Test func nuvioSyncOneRefusedEntryDoesNotBlockTheOthers() async {
    var s = chosen()
    for (cid, at) in [("tt0000001", 200.0), ("tt0000002", 210), ("tt0000003", 220)] { s.outbox.note(push(cid, at: at), now: t0) }
    let api = FakeNuvio()
    api.refuse = ["tt0000002"]
    var r = await run(api, state: s)
    #expect(api.calls.filter { if case .push = $0 { true } else { false } } == [.push(3), .push(1), .push(1), .push(1)])
    #expect(api.pushed.map { $0.map(\.contentID) } == [["tt0000001"], ["tt0000003"]])
    #expect(r.outcome == .partial && r.summary.pushed == 2 && r.summary.pushError == .status(400, code: "22P02"))
    #expect(r.state.outbox.keys == ["tt0000002"] && r.state.outbox.entries["tt0000002"]?.attempts == 1)
    for _ in 1..<NuvioOutbox.maxAttempts { r = await run(api, book: r.book, state: r.state) }
    #expect(r.state.outbox.isEmpty && r.summary.pushDropped == 1)
    // A 5xx sent alone counts no attempt.
    var t = chosen()
    t.outbox.note(push("tt0000004"), now: t0)
    let down = FakeNuvio()
    down.fail = { if case .push = $0 { .status(503, code: nil) } else { nil } }
    let d = await run(down, state: t)
    #expect(d.state.outbox.entries["tt0000004"]?.attempts == 0 && d.outcome == .partial)
}

// MARK: Review of A8, item 2: a refused full batch is halved, within a bound

/// A full batch of `NuvioOutbox.maxEntries` films, in batch order `bx0` … `bx199`.
private func fullOutbox() -> (state: NuvioState, ids: [String]) {
    var s = chosen()
    let ids = (0..<NuvioOutbox.maxEntries).map { "bx\($0)" }
    for (i, cid) in ids.enumerated() { s.outbox.note(push(cid, at: 200 + Double(i)), now: t0) }
    return (s, ids)
}

private func pushRequests(_ api: FakeNuvio) -> Int { api.calls.filter { if case .push = $0 { true } else { false } }.count }

@Test func nuvioSyncBisectIsolatesOneRefusedEntryInAFullBatch() async {
    let (s, ids) = fullOutbox()
    let api = FakeNuvio()
    api.refuse = [ids[137]]
    var r = await run(api, state: s, mode: .pushOnly(force: true))
    // The full batch, then at most 2 requests per halving level (8 levels for 200), instead of 200 one by one.
    #expect(pushRequests(api) == 1 + 11)
    #expect(r.summary.pushed == NuvioOutbox.maxEntries - 1 && r.state.outbox.keys == [ids[137]])
    #expect(r.state.outbox.entries[ids[137]]?.attempts == 1)
    #expect(Set(api.pushed.flatMap { $0 }.map(\.contentID)).count == NuvioOutbox.maxEntries - 1)
    // Alone in the outbox it is refused alone: dropped at the third attempt, as before.
    for _ in 1..<NuvioOutbox.maxAttempts { r = await run(api, book: r.book, state: r.state, mode: .pushOnly(force: true)) }
    #expect(r.state.outbox.isEmpty && r.summary.pushDropped == 1)
}

@Test func nuvioSyncBisectWhenEveryEntryIsRefused() async {
    let (s, ids) = fullOutbox()
    let api = FakeNuvio()
    api.refuse = Set(ids)
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    #expect(pushRequests(api) == 1 + NuvioSync.bisectRequests)
    #expect(r.summary.pushed == 0 && r.state.outbox.entries.count == NuvioOutbox.maxEntries)
    // Only entries sent alone count an attempt; the rest waits for the next pass without one.
    let singles = api.calls.filter { $0 == .push(1) }.count
    let tried = r.state.outbox.entries.values.filter { $0.attempts > 0 }
    #expect(singles == 10 && tried.count == singles && tried.allSatisfy { $0.attempts == 1 })
    #expect(r.outcome == .failed(.status(400, code: "22P02")))
}

@Test func nuvioSyncBisectIsolatesTwoRefusedEntries() async {
    let (s, ids) = fullOutbox()
    let api = FakeNuvio()
    api.refuse = [ids[10], ids[150]]
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    // One in each half: both halves are sent, then each is halved on its own; this pair just fits the bound.
    #expect(pushRequests(api) == 1 + 24)
    #expect(r.summary.pushed == NuvioOutbox.maxEntries - 2 && r.state.outbox.keys == [ids[10], ids[150]])
    #expect(r.state.outbox.entries.values.allSatisfy { $0.attempts == 1 })
}

@Test func nuvioSyncBisectBoundLeavesTheRestForTheNextPass() async {
    let (s, ids) = fullOutbox()
    let api = FakeNuvio()
    let poison = [3, 40, 77, 120, 160, 199].map { ids[$0] }
    api.refuse = Set(poison)
    var r = await run(api, state: s, mode: .pushOnly(force: true))
    #expect(pushRequests(api) == 1 + NuvioSync.bisectRequests)
    // Not everything settled: good entries still wait, with no attempt counted against them.
    let waiting = r.state.outbox.entries.filter { !poison.contains($0.key) }
    #expect(!waiting.isEmpty && waiting.values.allSatisfy { $0.attempts == 0 })
    #expect(r.state.outbox.entries.values.allSatisfy { $0.attempts <= 1 })
    // Later passes go on; every accepted entry goes out, every refused one is dropped after its attempts.
    var passes = 1
    while !r.state.outbox.isEmpty && passes < 20 {
        r = await run(api, book: r.book, state: r.state, mode: .pushOnly(force: true))
        passes += 1
    }
    #expect(r.state.outbox.isEmpty)
    #expect(Set(api.pushed.flatMap { $0 }.map(\.contentID)) == Set(ids).subtracting(poison))
}

@Test func nuvioSyncBisectStopsAtAServerFailure() async {
    let (s, ids) = fullOutbox()
    let api = FakeNuvio()
    api.refuse = [ids[150]]
    api.fail = { if case .push(100) = $0 { .status(503, code: nil) } else { nil } }
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    // The full batch is refused, its first half meets a 5xx: no further request, no attempt, all stays.
    #expect(pushRequests(api) == 2)
    #expect(r.state.outbox.entries.count == NuvioOutbox.maxEntries)
    #expect(r.state.outbox.entries.values.allSatisfy { $0.attempts == 0 })
}

// MARK: Review of A8, round 7, item 1: series refusals need spread evidence and two strikes

/// `n` episodes of one series as a whole-series mark queues them (bulk), in batch order e1 … en.
private func seriesState(_ n: Int, cid: String = "tt0903747", playback: [(String, Double)] = []) -> NuvioState {
    var s = chosen()
    for (f, at) in playback { s.outbox.note(push(f, at: at), now: t0) }
    s.outbox.noteBulk((1...n).map { e in seriesPush(e, cid: cid) }, markedAt: t0, now: t0)
    return s
}

private func seriesPush(_ e: Int, cid: String = "tt0903747") -> NuvioProgressPush {
    NuvioProgressPush(contentID: cid, contentType: "series", videoID: "\(cid):1:\(e)", season: 1, episode: e,
                      position: 0, duration: 2_700_000, lastWatched: ms(Double(e)))
}

/// Inside and after the hold of a strike set at `clock`.
private let withinHold = clock.addingTimeInterval(3600)
private let afterHold = clock.addingTimeInterval(NuvioOutbox.hold + 60)

@Test func nuvioSyncBlanketRefusalHoldsTheSeriesAndDropsNothing() async {
    let s = seriesState(650, playback: [("tt0000001", 200)])
    let api = FakeNuvio()
    api.refuse = ["tt0903747", "tt0000001"]
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    // The full batch, halvings down to the film alone, e1 and e2 together, e1 alone, then the middle and last
    // episode alone: all refused.
    #expect(pushRequests(api) == 1 + 11)
    #expect(r.summary.pushDropped == 0 && r.summary.pushed == 0 && r.summary.seriesHeld == 1)
    #expect(r.summary.pushHeld == 650 && r.state.outbox.count == 651)
    #expect(r.state.outbox.seriesStrikes == ["tt0903747": clock])
    #expect(r.state.outbox.entry("tt0000001")?.attempts == 1)
    // The probed episodes carry no strike of their own: the series strike holds them.
    #expect(r.state.outbox.bulkEntries.values.allSatisfy { $0.struckAt == nil && $0.attempts == 0 })
    #expect(r.outcome == .failed(.status(400, code: "22P02")))
    // The replay onto the live state holds the series as well.
    var book = ProgressBook()
    var live = s
    #expect(r.changes.apply(to: &book, state: &live).applied && live == r.state)

    // The account takes writes again: the film goes out, the held series waits without a request or an error,
    // and the pass asks for no chained pass.
    api.refuse = []
    api.clearCalls()
    let held = await run(api, book: r.book, state: r.state, mode: .pushOnly(force: true), at: withinHold)
    #expect(pushRequests(api) == 1 && api.pushed.last?.map(\.contentID) == ["tt0000001"])
    #expect(held.outcome == .ok && held.summary.pushHeld == 650 && held.state.outbox.count == 650)
    #expect(!held.state.outbox.isDue(now: withinHold, force: true))
    #expect(!NuvioPushChain.another(outcome: held.outcome, summary: held.summary, waitingBefore: 651, waitingAfter: 650))
    // Nothing left but held episodes: no call at all, not even the profile check.
    api.clearCalls()
    let idle = await run(api, book: held.book, state: held.state, mode: .pushOnly(force: true), at: withinHold)
    #expect(api.calls.isEmpty && idle.outcome == .ok)
    // After the hold the series goes out as before.
    api.clearCalls()
    let after = await run(api, book: held.book, state: held.state, mode: .pushOnly(force: true), at: afterHold)
    #expect(pushRequests(api) == 1 && after.summary.pushed == 200 && after.state.outbox.count == 450)
    #expect(after.state.outbox.seriesStrikes.isEmpty)
    #expect(NuvioPushChain.another(outcome: after.outcome, summary: after.summary, waitingBefore: 650,
                                   waitingAfter: 450))
}

@Test func nuvioSyncSeriesRefusedAgainAfterTheHoldIsDropped() async {
    let s = seriesState(650, playback: [("tt0000001", 200)])
    let api = FakeNuvio()
    api.refuse = ["tt0903747", "tt0000001"]
    let first = await run(api, state: s, mode: .pushOnly(force: true))
    #expect(first.summary.pushDropped == 0 && first.summary.seriesHeld == 1)
    // A second refusal inside the hold cannot happen: nothing of the series is sent.
    api.clearCalls()
    let inside = await run(api, book: first.book, state: first.state, mode: .pushOnly(force: true), at: withinHold)
    #expect(api.pushed.flatMap { $0 }.allSatisfy { $0.contentID != "tt0903747" } && inside.summary.pushDropped == 0)
    #expect(inside.state.outbox.bulkEntries.count == 650)
    // After the hold the account refuses the series as a whole again: every queued episode goes, counted (with
    // the film at its third attempt).
    api.clearCalls()
    let r = await run(api, book: inside.book, state: inside.state, mode: .pushOnly(force: true), at: afterHold)
    #expect(pushRequests(api) == 1 + 11)
    #expect(r.summary.pushDropped == 651 && r.summary.seriesHeld == 0 && r.state.outbox.isEmpty)
    #expect(r.state.outbox.seriesStrikes.isEmpty && r.summary.pushHeld == 0)
    #expect(NuvioLog.passLine(reason: "x", mode: .pushOnly(force: true), outcome: r.outcome, summary: r.summary, ms: 1)
        .contains("651 verworfen"))
    // The replay onto the live state drops the series as well.
    var book = ProgressBook()
    var plain = inside.state
    _ = r.changes.apply(to: &book, state: &plain)
    #expect(plain == r.state)
    // A live state where the series was marked again meanwhile starts clean: the replayed refusal is a first strike
    // again, nothing is dropped.
    var live = inside.state
    live.outbox.noteBulk((10...12).map { seriesPush($0) }, markedAt: afterHold, now: afterHold.addingTimeInterval(1))
    #expect(live.outbox.seriesStrikes.isEmpty)
    _ = r.changes.apply(to: &book, state: &live)
    #expect(live.outbox.bulkEntries.count == 650 && live.outbox.seriesStrikes.count == 1)
}

@Test func nuvioSyncOnlyTheOldestEpisodesRefusedGoAfterTwoStrikes() async {
    let s = seriesState(200)
    let api = FakeNuvio()
    api.refuseKeys = Set((1...5).map { "tt0903747_s1e\($0)" })
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    // The middle episode of the series is accepted: no series strike; the five refused ones get a strike each.
    // 7 halvings to e1, the middle episode (accepted: no series strike), then the rest of the halving.
    #expect(pushRequests(api) == 1 + 21)
    #expect(r.summary.pushed == 195 && r.summary.pushDropped == 0 && r.summary.seriesHeld == 0)
    #expect(r.state.outbox.seriesStrikes.isEmpty && r.state.outbox.count == 5 && r.summary.pushHeld == 5)
    #expect(r.state.outbox.bulkEntries.values.allSatisfy { $0.struckAt == clock && $0.attempts == 1 })
    // Inside the hold: nothing due.
    #expect(!r.state.outbox.isDue(now: withinHold, force: true))
    // After it, refused alone again: second strike, they go (all five carry a strike: no series probe).
    api.clearCalls()
    let again = await run(api, book: r.book, state: r.state, mode: .pushOnly(force: true), at: afterHold)
    #expect(pushRequests(api) == 1 + 8)
    #expect(again.state.outbox.isEmpty && again.summary.pushDropped == 5 && again.summary.seriesHeld == 0)
}

@Test func nuvioSyncOnePoisonEpisodeGoesAtItsSecondStrike() async {
    let s = seriesState(200)
    let api = FakeNuvio()
    api.refuseKeys = ["tt0903747_s1e138"]
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    #expect(pushRequests(api) == 1 + 12)
    #expect(r.summary.pushed == 199 && r.summary.pushDropped == 0 && r.state.outbox.keys == ["tt0903747_s1e138"])
    #expect(!api.pushed.flatMap { $0 }.contains { $0.episode == 138 })
    api.clearCalls()
    let again = await run(api, book: r.book, state: r.state, mode: .pushOnly(force: true), at: afterHold)
    #expect(pushRequests(api) == 1)
    #expect(again.state.outbox.isEmpty && again.summary.pushDropped == 1)
}

@Test func nuvioSyncPlaybackEntriesKeepTheirAttemptsBesideAHeldSeries() async {
    let s = seriesState(650, playback: [("tt0000001", 200), ("tt0000002", 210)])
    let api = FakeNuvio()
    api.refuse = ["tt0903747", "tt0000002"]
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    #expect(pushRequests(api) == 1 + 11)
    #expect(api.calls.contains(.push(200)) && api.pushed.map { $0.map(\.contentID) } == [["tt0000001"]])
    // The refused film counts one attempt of `maxAttempts` and waits; the series is held, nothing dropped.
    #expect(r.state.outbox.playbackEntries.keys.sorted() == ["tt0000002"])
    #expect(r.state.outbox.entry("tt0000002")?.attempts == 1)
    #expect(r.summary.pushDropped == 0 && r.summary.seriesHeld == 1 && r.state.outbox.bulkEntries.count == 650)
    // A second series is not held with it and still goes out.
    var two = r.state
    two.outbox.noteBulk((1...3).map { seriesPush($0, cid: "tt0000003") }, markedAt: t0, now: t0)
    api.clearCalls()
    let next = await run(api, book: r.book, state: two, mode: .pushOnly(force: true), at: withinHold)
    let other: [NuvioProgressPush] = api.pushed.flatMap { $0 }.filter { $0.contentID == "tt0000003" }
    #expect(other.count == 3)
    #expect(next.state.outbox.bulkEntries.count == 650 && next.state.outbox.entry("tt0000002")?.attempts == 2)
}

@Test func nuvioSyncFailuresMidBisectDropNoEpisode() async {
    for e: NuvioError in [.signedOut, .rateLimited, .status(503, code: nil), .offline] {
        let s = seriesState(650)
        let api = FakeNuvio()
        api.refuse = ["tt0903747"]
        api.fail = { if case .push(100) = $0 { e } else { nil } }
        let r = await run(api, state: s, mode: .pushOnly(force: true))
        #expect(pushRequests(api) == 2, "\(e)")
        #expect(r.state.outbox.count == 650 && r.summary.pushDropped == 0, "\(e)")
        #expect(r.state.outbox.bulkEntries.values.allSatisfy { $0.attempts == 0 && $0.struckAt == nil }, "\(e)")
        #expect(r.state.outbox.seriesStrikes.isEmpty, "\(e)")
    }
    // A failure while the series is probed: the refused episode has its strike, no series strike, nothing dropped.
    let s = seriesState(650)
    let api = FakeNuvio()
    api.refuse = ["tt0903747"]
    api.fail = { $0 == .push(1) && api.calls.filter { $0 == .push(1) }.count == 2 ? .status(503, code: nil) : nil }
    let r = await run(api, state: s, mode: .pushOnly(force: true))
    #expect(r.state.outbox.count == 650 && r.summary.pushDropped == 0 && r.state.outbox.seriesStrikes.isEmpty)
    #expect(r.state.outbox.bulkEntries.values.filter { $0.struckAt != nil }.count == 1)
}

@Test func nuvioOutboxStrikesFollowTheStateLifecycle() throws {
    var s = seriesState(4)
    s.outbox.noteBulk((1...2).map { seriesPush($0, cid: "tt0000003") }, markedAt: t0, now: t0)
    let e1 = s.outbox.batch().first { $0.entry.contentID == "tt0000003" }!
    s.outbox.refused(e1, now: clock)
    #expect(s.outbox.refusedSeries("tt0903747", now: clock) == .held)
    #expect(s.outbox.refusedSeries("tt0903747", now: withinHold) == .unchanged)
    #expect(s.outbox.heldCount(now: withinHold) == 5 && s.outbox.heldCount(now: afterHold) == 0)
    // Round trip keeps both kinds of strike; a file without them (older build) reads with none; a broken one too.
    let data = try JSONEncoder().encode(s.outbox)
    let back = try JSONDecoder().decode(NuvioOutbox.self, from: data)
    #expect(back == s.outbox)
    var plain = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    #expect(plain["seriesStrikes"] != nil)
    plain["seriesStrikes"] = ["tt0903747": "kaputt"]
    let broken = try JSONDecoder().decode(NuvioOutbox.self, from: JSONSerialization.data(withJSONObject: plain))
    #expect(broken.seriesStrikes.isEmpty && broken.bulkEntries.count == 6)
    plain["seriesStrikes"] = nil
    let old = try JSONDecoder().decode(NuvioOutbox.self, from: JSONSerialization.data(withJSONObject: plain))
    #expect(old.seriesStrikes.isEmpty)
    // Re-key: the series strike moves with its episodes.
    var rekeyed = s
    rekeyed.outbox.rewrite(contentID: "tt0903747", to: "tmdb:1396", series: true)
    #expect(rekeyed.outbox.seriesStrikes["tmdb:1396"] == clock && rekeyed.outbox.seriesStrikes["tt0903747"] == nil)
    // A removal of the title (tombstone) takes the strike along; so do sign-out, another account, the 30-day rule.
    var removed = s
    removed.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: clock)
    #expect(removed.outbox.seriesStrikes.isEmpty && removed.outbox.count == 2)
    var out = s
    #expect(out.clearForSignOut() && out.outbox.seriesStrikes.isEmpty && out.outbox.isEmpty)
    var other = s
    other.resetForAccount("00000000-0000-4000-8000-000000000009")
    #expect(other.outbox.seriesStrikes.isEmpty && other.outbox.isEmpty)
    var aged = s
    aged.prune(now: t0.addingTimeInterval(NuvioOutbox.maxAge + 1))
    #expect(aged.outbox.isEmpty && aged.outbox.seriesStrikes.isEmpty)
    // Marked again while held: the new episodes start clean (no series strike, no episode strike).
    var again = s
    again.outbox.noteBulk((1...4).map { seriesPush($0) }, markedAt: clock, now: clock)
    again.outbox.noteBulk((1...2).map { seriesPush($0, cid: "tt0000003") }, markedAt: clock, now: clock)
    #expect(again.outbox.seriesStrikes.isEmpty && again.outbox.bulkEntries.values.allSatisfy { $0.struckAt == nil })
    #expect(again.outbox.heldCount(now: withinHold) == 0)
    // Dropped after its second strike, then marked again: clean as well.
    var dropped = s
    #expect(dropped.outbox.refusedSeries("tt0903747", now: afterHold) == .dropped(4))
    #expect(dropped.outbox.seriesStrikes.isEmpty)
}

@Test func nuvioOutboxStrikeFromTheFutureRestartsTheHold() {
    // The clock was set back after a strike: a second refusal must not count as "after the hold".
    var s = seriesState(4)
    let e1 = s.outbox.batch().first!
    #expect(s.outbox.refused(e1, now: clock) == false)
    #expect(s.outbox.refusedSeries("tt0903747", now: clock) == .held)
    let earlier = clock.addingTimeInterval(-3600)
    #expect(s.outbox.refused(e1, now: earlier) == false)
    #expect(s.outbox.refusedSeries("tt0903747", now: earlier) == .held)
    #expect(s.outbox.count == 4 && s.outbox.heldCount(now: earlier) == 4)
    #expect(s.outbox.bulkEntries[e1.key]?.struckAt == earlier && s.outbox.seriesStrikes["tt0903747"] == earlier)
    // The hold then runs from the corrected time and ends as usual.
    let later = earlier.addingTimeInterval(NuvioOutbox.hold + 1)
    #expect(s.outbox.heldCount(now: later) == 0)
    #expect(s.outbox.refusedSeries("tt0903747", now: later) == .dropped(4))
}

@Test func nuvioPushChainStopsAtHeldEntries() {
    var full = NuvioSyncSummary()
    full.pushed = NuvioOutbox.maxEntries
    full.pushHeld = 450
    // Only held episodes left: no chained pass; one more sendable entry: chained.
    #expect(!NuvioPushChain.another(outcome: .ok, summary: full, waitingBefore: 650, waitingAfter: 450))
    #expect(NuvioPushChain.another(outcome: .ok, summary: full, waitingBefore: 651, waitingAfter: 451))
    var none = NuvioSyncSummary()
    none.pushHeld = 450
    #expect(!NuvioPushChain.another(outcome: .ok, summary: none, waitingBefore: 450, waitingAfter: 450))
}

// MARK: Review 2: profile, replay, session (findings 8, 10, 18)

@Test func nuvioSyncProfileWithoutIdIsPinnedOnFirstPass() async {
    var s = NuvioState()
    s.userID = user
    s.choose(NuvioProfile(id: "", userID: user, profileIndex: 2, name: "Zwei"))
    s.bootstrapDone = true
    #expect(s.profileID == nil)
    let api = FakeNuvio()
    let r = await run(api, state: s)
    #expect(r.state.profileID == profile2.id && r.outcome == .ok)
    let other = FakeNuvio()
    other.profileList = [NuvioProfile(id: "00000000-0000-4000-8000-0000000009FF", profileIndex: 2, name: "Neu")]
    #expect(await run(other, state: r.state).outcome == .profileReplaced)
}

@Test func nuvioSyncReplayDoesNothingOnAResetOrSwitchedState() async {
    let s = chosen()
    let api = FakeNuvio()
    api.progressEvents = [upsert(7, film(at: 300))]
    let r = await run(api, state: s)
    #expect(r.state.progressCursor == 7)
    var switched = s
    switched.choose(NuvioProfile(id: "00000000-0000-4000-8000-000000000103", userID: user, profileIndex: 3, name: "Drei"))
    var reset = s
    reset.resetCursors()
    var account = s
    account.resetForAccount("00000000-0000-4000-8000-0000000000CC")
    for live in [switched, reset, account] {
        var book = ProgressBook()
        var state = live
        let done = r.changes.apply(to: &book, state: &state)
        #expect(!done.applied && done.merged == 0 && state == live && book == ProgressBook())
    }
    var book = ProgressBook()
    var same = s
    #expect(r.changes.apply(to: &book, state: &same).applied && same.progressCursor == 7)
}

@Test func nuvioSyncUsesTheRenewedSessionForLaterCalls() async {
    let stored = Box(session)
    let api = FakeNuvio()
    api.afterProfiles = {
        stored.value = NuvioSession(accessToken: "AT2", refreshToken: "RT2", expiresAt: nil, userID: user)
    }
    var s = chosen()
    s.outbox.note(push(), now: t0)
    _ = await run(api, state: s, currentSession: { stored.value })
    #expect(api.tokens == ["AT1", "AT2", "AT2", "AT2"])
    // Review 3, finding 3: a stored session of another account (signed in again) stops the pass before any call.
    let foreign = FakeNuvio()
    let other = NuvioSession(accessToken: "AT9", refreshToken: "RT9", expiresAt: nil, userID: "00000000-0000-4000-8000-0000000000DD")
    let r = await run(foreign, state: chosen(), currentSession: { other })
    #expect(r.outcome == .cancelled && foreign.calls.isEmpty)
}

@Test func nuvioSyncStopsWhenTheSessionIsGoneMidPass() async {
    // Review 3, finding 3: "Abmelden" during a pass. The profile check ran with the session; then the app has none:
    // no pull and above all no push with the old session.
    let stored = Box<NuvioSession?>(session)
    let api = FakeNuvio()
    api.afterProfiles = { stored.value = nil }
    var s = chosen()
    s.outbox.note(push(), now: t0)
    let full = await run(api, state: s, currentSession: { stored.value })
    #expect(full.outcome == .cancelled && api.calls == [.profiles] && api.pushed.isEmpty)

    stored.value = session
    let pushOnly = FakeNuvio()
    pushOnly.afterProfiles = { stored.value = nil }
    let r = await run(pushOnly, state: s, mode: .pushOnly(force: true), currentSession: { stored.value })
    #expect(r.outcome == .cancelled && pushOnly.calls == [.profiles] && pushOnly.pushed.isEmpty)
    // Not even counted as sent: the entry waits.
    #expect(r.state.outbox.entries.count == 1 && r.summary.pushed == 0)
}

// MARK: Row counts (review 4, item 1)

/// Every received row lands in exactly one category.
private func expectEveryRowCounted(_ c: NuvioRowCounts) {
    #expect(c.received == c.snapshot + c.history + c.delta)
    #expect(c.received == c.taken + c.unchanged + c.waiting + c.tombstoned + c.unusable + c.deletes + c.superseded)
    #expect(c.received == c.accounted)
}

@Test func nuvioSyncCountsEveryRowOfABootstrapPass() async {
    var book = ProgressBook()
    // Played here after the account's row: merged without a change.
    book.record(id: "tt0111161", item: named("tt0111161"), position: 900, duration: 6000, now: t0.addingTimeInterval(500))
    // Watched here; a newer short session on the account does not reopen it.
    book.merge(nuvio: [NuvioProgressEntry(id: "tt0110912", item: named("tt0110912"), position: 0, duration: 0, updated: t0,
                                          watched: true)])
    var s = chosen(bootstrapped: false)
    s.tombstone(itemID: "tt0137523", kind: .markedUnwatched, at: t0.addingTimeInterval(1000))
    let api = FakeNuvio()
    api.snapshot = [film("tt0111161", at: 100), film("tt0110912", position: 60_000, at: 200), film("tt0137523"),
                    film("tt0068646"), film("x:abc")]
    api.snapshotUnreadable = 1
    api.history = [seen("tt0109830")]
    api.progressCursorValue = 4
    api.watchedCursorValue = 0
    api.progressEvents = [upsert(5, film("tt0120737", at: 140)), upsert(6, film("tt0120737", at: 150)),
                          upsert(7, film("tt0133093")), delete(8, "tt0133093")]
    api.deltaUnreadable = 1
    let r = await run(api, book: book, state: s)
    #expect(r.outcome == .ok && r.summary.bootstrapped)
    let c = r.summary.rows
    #expect(c.bootstrap && c.snapshot == 6 && c.history == 1 && c.delta == 5)
    #expect(c.taken == 1 && c.unchanged == 2 && c.waiting == 3 && c.tombstoned == 1 && c.unusable == 3)
    #expect(c.deletes == 1 && c.superseded == 1)
    expectEveryRowCounted(c)
    let line = NuvioLog.passLine(reason: "start", mode: .full, outcome: r.outcome, summary: r.summary, ms: 40)
    #expect(line.contains(" · empfangen 12 (Stand 6 · Verlauf 1 · Delta 5) · 1 neu · 3 wartend · 3 unbrauchbar · 1 lokal entfernt · 2 unverändert"
                          + " · 1 überholt · 1 Löschereignisse · "))
}

@Test func nuvioSyncCountsEveryRowOfADeltaPass() async {
    var s = chosen()
    s.tombstone(itemID: "tt0137523", kind: .markedUnwatched, at: t0.addingTimeInterval(1000))
    let api = FakeNuvio()
    let wholeSeries = NuvioWatchedItem(contentID: "tt0903747", contentType: "series", title: nil, season: nil, episode: nil,
                                       watchedAt: ms(100))
    api.watchedEvents = [NuvioWatchedEvent(eventID: 1, operation: .upsert, item: seen("tt0109830")),
                         NuvioWatchedEvent(eventID: 2, operation: .upsert, item: seen("tt0137523")),
                         NuvioWatchedEvent(eventID: 3, operation: .upsert, item: wholeSeries),
                         NuvioWatchedEvent(eventID: 4, operation: .delete, item: wholeSeries),
                         NuvioWatchedEvent(eventID: 5, operation: .delete, item: seen("tt0068646")),
                         NuvioWatchedEvent(eventID: 6, operation: .upsert, item: seen("tt0068646", at: 50)),
                         NuvioWatchedEvent(eventID: 7, operation: .delete, item: seen("tt0068646"))]
    api.progressEvents = [upsert(1, film("tt0111161")), upsert(2, film("tt0111161", at: 90))]
    let r = await run(api, state: s)
    let c = r.summary.rows
    #expect(!c.bootstrap && c.snapshot == 0 && c.history == 0 && c.delta == 9)
    // tt0109830 taken; tt0137523 blocked; the whole-series upsert replaced by its delete, which is unusable;
    // tt0068646: two events replaced by its last delete; tt0111161: both upserts wait for a title.
    #expect(c.taken == 1 && c.tombstoned == 1 && c.unusable == 1 && c.superseded == 3 && c.deletes == 1 && c.waiting == 2)
    expectEveryRowCounted(c)
    let line = NuvioLog.passLine(reason: "vordergrund", mode: .full, outcome: r.outcome, summary: r.summary, ms: 9)
    #expect(line.contains(" · empfangen 9 · 1 neu · 2 wartend · 1 unbrauchbar · 1 lokal entfernt · 3 überholt · 1 Löschereignisse · "))
}

@Test func nuvioSyncQuietDeltaPassCountsNothing() async {
    let r = await run(FakeNuvio(), state: chosen())
    #expect(r.summary.rows == NuvioRowCounts())
    let line = NuvioLog.passLine(reason: "vordergrund", mode: .full, outcome: r.outcome, summary: r.summary, ms: 3)
    #expect(line == "nuvio vordergrund (voll): ok · 0 gesendet · 0 übernommen · 0 gelöscht · 0 übersprungen"
            + " · 0 ohne Titel · empfangen 0 · 3 ms")
}

// MARK: Ageing (review 4, item 2)

@Test func nuvioSyncPassStartAgesOutOldTombstonesAndOutboxEntries() async {
    var s = chosen()
    s.tombstone(itemID: "tt0000001", kind: .markedUnwatched, at: clock.addingTimeInterval(-NuvioState.tombstoneMaxAge - 60))
    s.tombstone(itemID: "tt0000002", kind: .removedFromContinue, at: clock.addingTimeInterval(-86400))
    s.outbox.note(push("tt0000003"), now: clock.addingTimeInterval(-NuvioOutbox.maxAge - 60))
    s.outbox.note(push("tt0000004"), now: clock.addingTimeInterval(-60))
    s.outbox.failed(now: clock.addingTimeInterval(-5))
    // A push pass that is not due (tried 5 s ago): no account call, but the ageing still runs and is a replayable step.
    let api = FakeNuvio()
    let r = await run(api, state: s, mode: .pushOnly(force: false))
    #expect(api.calls.isEmpty && r.outcome == .ok)
    #expect(r.state.tombstones.map(\.itemID) == ["tt0000002"])
    #expect(r.state.outbox.entries.count == 1 && r.state.outbox.entries.values.first?.push.contentID == "tt0000004")
    #expect(r.changes.steps == [.pruned(at: clock)])
    var book = ProgressBook(), live = s
    #expect(r.changes.apply(to: &book, state: &live).applied && live == r.state)

    // Nothing old: no step, so a quiet push pass stays without changes.
    let fresh = await run(FakeNuvio(), state: r.state, mode: .pushOnly(force: false))
    #expect(fresh.changes.isEmpty)
}

@Test func nuvioSyncAnotherAccountDropsTheOldAccountsTombstones() async {
    var s = chosen()
    s.userID = "00000000-0000-4000-8000-0000000000EE"
    s.tombstone(itemID: "tt0137523", kind: .markedUnwatched, at: clock)
    let api = FakeNuvio()
    api.snapshot = [film()]
    let r = await run(api, state: s)
    // The reset ends the pass at "no profile chosen"; the removal made under the old account is gone.
    #expect(r.outcome == .notChosen && r.state.userID == user && r.state.tombstones.isEmpty)
}
