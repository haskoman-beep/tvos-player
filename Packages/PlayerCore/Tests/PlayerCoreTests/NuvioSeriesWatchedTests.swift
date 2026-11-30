import Foundation
import Testing
@testable import PlayerCore

// Owner decision 30 Nov 2026 ("Ja, alle Folgen senden"): a whole series marked watched from its tile goes to the
// account as one `.watched` entry per aired episode (runtime from the series' metadata), in bounded batches, and an
// un-mark before they are sent drops them again. Invented values only.

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)
private let past = "2008-01-20T12:00:00.000Z"
private let future = "2099-01-01T00:00:00.000Z"
private let user = "00000000-0000-4000-8000-000000000001"
private let profile2 = NuvioProfile(id: "00000000-0000-4000-8000-000000000102", userID: user, profileIndex: 2,
                                    name: "Zwei")
private let session = NuvioSession(accessToken: "AT1", refreshToken: "RT1", expiresAt: t0.addingTimeInterval(3600),
                                   userID: user)

private func chosen() -> NuvioState {
    var s = NuvioState()
    s.userID = user
    s.choose(profile2)
    return s
}

private func marker(_ item: String = "tt0903747", type: String = "series", at: Date = t0) -> WatchProgress {
    WatchProgress(id: item, item: MetaPreview(id: item, type: type, name: "Serie"), position: 0, duration: 0,
                  updated: at, finished: true)
}

private func video(_ s: Int?, _ e: Int?, released: String? = past, runtime: String? = nil) -> String {
    var parts = [#""id":"x:\#(s.map(String.init) ?? "-"):\#(e.map(String.init) ?? "-")""#]
    if let s { parts.append(#""season":\#(s)"#) }
    if let e { parts.append(#""episode":\#(e)"#) }
    if let released { parts.append(#""released":"\#(released)""#) }
    if let runtime { parts.append(#""runtime":"\#(runtime)""#) }
    return "{" + parts.joined(separator: ",") + "}"
}

private func meta(runtime: String? = "45 min", _ videos: [String]) -> MetaDetail? {
    let r = runtime.map { #","runtime":"\#($0)""# } ?? ""
    let json = #"{"id":"tt0903747","type":"series","name":"S"\#(r),"videos":[\#(videos.joined(separator: ","))]}"#
    return try? JSONDecoder().decode(MetaDetail.self, from: Data(json.utf8))
}

/// A series with `n` aired episodes in seasons of 10.
private func longMeta(_ n: Int) -> MetaDetail? {
    meta((0..<n).map { video($0 / 10 + 1, $0 % 10 + 1) })
}

private func playback(_ cid: String, last: Int) -> NuvioProgressPush {
    NuvioProgressPush(contentID: cid, contentType: "movie", videoID: cid, position: 1000, duration: 120_000,
                      lastWatched: last)
}

private func pairs(_ eps: [NuvioSeriesWatched.Episode]) -> [[Int]] { eps.map { [$0.season, $0.episode] } }

// MARK: Which episodes

@Test func nuvioSeriesEpisodesAiredWithoutSpecials() {
    let m = meta([
        video(0, 1),                              // special: never
        video(1, 1), video(1, 2),
        video(1, 2),                              // duplicate: once
        video(1, 0),                              // episode 0: not addressable as an episode here
        video(nil, 3),                            // no season
        video(2, 1),
        video(2, 2, released: future),            // not aired yet
    ])
    #expect(pairs(NuvioSeriesWatched.episodes(meta: m, now: t0)) == [[1, 1], [1, 2], [2, 1]])
}

@Test func nuvioSeriesEpisodesUndatedOnlyBeforeAnAiredOne() {
    // Rule: an episode without a (readable) date counts only when a dated, aired episode comes after it in
    // (season, episode) order; so a gap in the dates is filled, an undated tail (announced, not aired) is not.
    let m = meta([
        video(1, 1), video(1, 2, released: nil), video(1, 3, released: "TBA"), video(1, 4),
        video(2, 1, released: nil), video(2, 2),
        video(2, 3, released: nil),               // after the last aired one
        video(2, 4, released: future), video(3, 1, released: nil),
    ])
    #expect(pairs(NuvioSeriesWatched.episodes(meta: m, now: t0)) == [[1, 1], [1, 2], [1, 3], [1, 4], [2, 1], [2, 2]])
    // No dated episode at all: nothing (the list cannot tell what has aired).
    #expect(NuvioSeriesWatched.episodes(meta: meta([video(1, 1, released: nil), video(1, 2, released: nil)]), now: t0).isEmpty)
    // A plain date counts (midnight UTC); one in the future does not.
    let days = meta([video(1, 1, released: "2008-01-20"), video(1, 2, released: "2099-02-01")])
    #expect(pairs(NuvioSeriesWatched.episodes(meta: days, now: t0)) == [[1, 1]])
    #expect(NuvioSeriesWatched.episodes(meta: nil, now: t0).isEmpty)
    #expect(NuvioSeriesWatched.episodes(meta: meta([]), now: t0).isEmpty)
}

@Test func nuvioSeriesEpisodesAreSortedAndAiredAtNow() {
    let m = meta([video(2, 1, released: "2025-06-15T00:00:00Z"), video(1, 2), video(1, 1)])
    #expect(pairs(NuvioSeriesWatched.episodes(meta: m, now: t0)) == [[1, 1], [1, 2], [2, 1]])
    // `now` is the boundary: aired at or before it.
    let at = ISODate.parse("2025-06-15T00:00:00Z")!
    #expect(pairs(NuvioSeriesWatched.episodes(meta: m, now: at)).count == 3)
    #expect(pairs(NuvioSeriesWatched.episodes(meta: m, now: at.addingTimeInterval(-1))) == [[1, 1], [1, 2]])
}

// MARK: Runtime per episode

@Test func nuvioSeriesEpisodeRuntimeOwnElseSeries() {
    let m = meta(runtime: "45 min", [video(1, 1, runtime: "58 min"), video(1, 2), video(1, 3, runtime: "?")])
    let eps = NuvioSeriesWatched.episodes(meta: m, now: t0)
    #expect(eps.map(\.minutes) == [58, 45, 45])
    let noSeries = meta(runtime: nil, [video(1, 1, runtime: "22 min"), video(1, 2)])
    #expect(NuvioSeriesWatched.episodes(meta: noSeries, now: t0).map(\.minutes) == [22, nil])
    let implausible = meta(runtime: "2019", [video(1, 1)])
    #expect(NuvioSeriesWatched.episodes(meta: implausible, now: t0).map(\.minutes) == [nil])
}

@Test func nuvioSeriesFastDatesReadAsTheFormattersDo() {
    // Review of A8, item 5: the usual forms by hand, the same instant as ISO8601DateFormatter gives.
    let fractional = ISO8601DateFormatter(), internet = ISO8601DateFormatter(), day = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    internet.formatOptions = [.withInternetDateTime]
    day.formatOptions = [.withFullDate]
    for s in ["2008-01-20T12:00:00.000Z", "1999-12-31T23:59:59.5Z", "2024-02-29T00:00:00.123456Z",
              "2000-03-01T08:15:00.9Z", "1970-01-01T00:00:00.000Z", "2099-01-01T00:00:00.000Z"] {
        let want = fractional.date(from: s)
        let got = NuvioSeriesWatched.fastDate(s)
        #expect(want != nil && got != nil && abs(got!.timeIntervalSince(want!)) < 0.001, "\(s)")
    }
    for s in ["2008-01-20T12:00:00Z", "1900-02-28T01:02:03Z", "2400-02-29T10:00:00Z"] {
        #expect(NuvioSeriesWatched.fastDate(s) == internet.date(from: s), "\(s)")
    }
    for s in ["2008-01-20", "2024-02-29", "1990-07-04"] {
        #expect(NuvioSeriesWatched.fastDate(s) == day.date(from: s), "\(s)")
    }
    // Other forms are left to the formatters.
    for s in ["2008-01-20T12:00:00+02:00", "2023-02-29", "2008-13-01", "2008-01-20T24:00:00Z", "TBA", "",
              "2008-01-20T12:00Z", "2008-01-20T12:00:00.Z", "2008-01-20T12:00:00.000", "2008-01-20 12:00:00Z"] {
        #expect(NuvioSeriesWatched.fastDate(s) == nil, "\(s)")
    }
    // An offset still reads through the formatters: aired at that instant.
    let m = meta([video(1, 1, released: "2008-01-20T12:00:00+02:00"), video(1, 2, released: "2008-01-27")])
    #expect(pairs(NuvioSeriesWatched.episodes(meta: m, now: t0)) == [[1, 1], [1, 2]])
}

@Test func nuvioNoteLocalChangeSaysWhenAKeyIsNew() {
    var s = chosen()
    let film = WatchProgress(id: "tt0137523", item: MetaPreview(id: "tt0137523", type: "movie", name: "F"),
                             position: 600, duration: 6000, updated: t0, finished: false)
    #expect(s.noteLocalChange(film, now: t0) == .added)
    var later = film; later.position = 700; later.updated = t0.addingTimeInterval(5)
    #expect(s.noteLocalChange(later, now: t0) == .updated)
    #expect(s.noteLocalChange(film, now: t0) == .updated)                   // older: ignored, keys the same
    #expect(s.noteLocalChange(marker(), kind: .watched, now: t0) == .refused)
    #expect(s.outbox.count == 1)
}

// MARK: Start

@Test func nuvioSeriesStartDecision() {
    let s = chosen()
    #expect(NuvioSeriesWatched.start(marker(), wholeSeries: true, state: s) == .lookup)
    #expect(NuvioSeriesWatched.start(marker("tmdb:1396"), wholeSeries: true, state: s) == .lookup)   // by the lookup
    #expect(NuvioSeriesWatched.start(marker("kitsu:1", type: "anime"), wholeSeries: true, state: s) == .notAddressable)
    #expect(NuvioSeriesWatched.start(marker(), wholeSeries: true, state: NuvioState()) == .notChosen)   // no lookup
    // Not a whole-series marker: the existing paths decide.
    let film = WatchProgress(id: "tt1", item: MetaPreview(id: "tt1", type: "movie", name: "F"), position: 0,
                             duration: 0, updated: t0, finished: true)
    #expect(NuvioSeriesWatched.start(film, wholeSeries: true, state: s) == nil)
    let ep = WatchProgress(id: "tt0903747:1:1", item: MetaPreview(id: "tt0903747", type: "series", name: "S"),
                           season: 1, episode: 1, position: 0, duration: 0, updated: t0, finished: true)
    #expect(NuvioSeriesWatched.start(ep, wholeSeries: true, state: s) == nil)
    var unfinished = marker(); unfinished.finished = false
    #expect(NuvioSeriesWatched.start(unfinished, wholeSeries: true, state: s) == nil)
    // Without the tile's explicit intent a marker-shaped entry never starts a series lookup.
    #expect(NuvioSeriesWatched.start(marker(), wholeSeries: false, state: s) == nil)
    // The series lookup asks for the series meta.
    #expect(NuvioWatchedLength.metaType(marker()) == "series")
    #expect(NuvioWatchedLength.metaType(marker("tt1", type: "anime")) == "series")
}

@Test func nuvioSeriesStopFrom80PercentNeverQueuesASeries() {
    // Review of A8, item 1: a Hero quick play of an "anime" tile with an IMDb id runs as a film request; the stop
    // from 80 % leaves a finished, seasonless entry of an episodic type, shaped like a whole-series marker. That path
    // passes no intent: no series lookup, and the old path skips it (counted as "ganze Serie · 1 übersprungen").
    var s = chosen()
    for type in ["anime", "series", "tv.series"] {
        let stopped = marker("tt0388629", type: type)
        #expect(NuvioSeriesWatched.start(stopped, wholeSeries: false, state: s) == nil)
        #expect(!NuvioWatchedLength.needsLookup(stopped))                     // no film runtime lookup either
        #expect(s.noteLocalAllowed(stopped) && !s.noteLocal(stopped, kind: .watched, now: t0))
    }
    #expect(s.outbox.isEmpty)
}

// MARK: Queue after the lookup

@Test func nuvioSeriesQueuesEveryAiredEpisodeAtItsLength() {
    var s = chosen()
    let m = meta(runtime: "45 min", [video(0, 1), video(1, 1, runtime: "58 min"), video(1, 2), video(2, 1),
                                     video(2, 2, released: future)])
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: m, generation: s.generation, now: t0)
    #expect(r == NuvioSeriesWatchedResult(outcome: .queued, queued: 3))
    #expect(s.outbox.keys == ["tt0903747_s1e1", "tt0903747_s1e2", "tt0903747_s2e1"])
    let e = s.outbox.entries["tt0903747_s1e1"]
    #expect(e?.kind == .watched && e?.bulk == true)
    #expect(e?.push.duration == 58 * 60_000 && e?.push.position == 58 * 60_000)
    #expect(e?.push.contentType == "series" && e?.push.videoID == "tt0903747:1:1")
    // "Ausstrahlungsdatum": sent with the air instant; the mark decides locally.
    #expect(e?.push.lastWatched == NuvioMapping.epochMS(pastDate))
    #expect(e?.markedMS == NuvioMapping.epochMS(t0) && e?.decidingMS == NuvioMapping.epochMS(t0))
    #expect(s.outbox.entries["tt0903747_s1e2"]?.push.duration == 45 * 60_000)
}

// MARK: Air date as last_watched (owner decision 30 Nov 2026, "Ausstrahlungsdatum")

private let pastDate = ISODate.parse(past)!

private func ms(_ s: String) -> Int { NuvioMapping.epochMS(ISODate.parse(s)!) }

@Test func nuvioSeriesEpisodesCarryTheirAirInstant() {
    let m = meta([
        video(1, 1, released: "2010-03-01"),                       // date only: midnight UTC
        video(1, 2, released: nil),                                // gap: the nearest earlier dated one
        video(1, 3, released: "TBA"),
        video(1, 4, released: "2010-03-22T20:00:00.000Z"),
        video(2, 1, released: "1901-01-01"),                       // implausible: a neighbour's (earlier first)
        video(2, 2, released: "2011-05-01T21:00:00+02:00"),        // formatter form
    ])
    let eps = NuvioSeriesWatched.episodes(meta: m, now: t0)
    #expect(pairs(eps) == [[1, 1], [1, 2], [1, 3], [1, 4], [2, 1], [2, 2]])
    #expect(eps.map { $0.aired.map(NuvioMapping.epochMS) } == [
        ms("2010-03-01T00:00:00Z"), ms("2010-03-01T00:00:00Z"), ms("2010-03-01T00:00:00Z"),
        ms("2010-03-22T20:00:00Z"), ms("2010-03-22T20:00:00Z"), ms("2011-05-01T19:00:00Z"),
    ])
    // A head without a plausible date of its own takes the nearest later one; none at all: nil.
    let head = meta([video(1, 1, released: nil), video(1, 2, released: "0000-01-01"), video(1, 3, released: "2012-01-01")])
    #expect(NuvioSeriesWatched.episodes(meta: head, now: t0).map { $0.aired.map(NuvioMapping.epochMS) }
            == Array(repeating: ms("2012-01-01T00:00:00Z"), count: 3))
    // Only implausible dates: none of them counts as aired (review of A8, round 6, item 2).
    let none = meta([video(1, 1, released: "1940-01-01"), video(1, 2, released: nil), video(1, 3, released: "1949-12-31")])
    #expect(NuvioSeriesWatched.episodes(meta: none, now: t0).isEmpty)
    #expect(NuvioSeriesWatched.earliestAired == Date(timeIntervalSince1970: 86_400))
}

@Test func nuvioSeriesSendsTheAirInstantNeverAfterTheMark() {
    var s = chosen()
    let m = meta([video(1, 1, released: "2010-03-01"), video(1, 2, released: nil), video(1, 3, released: "2010-03-15"),
                  video(1, 4, released: nil),
                  video(1, 5, released: "2025-06-20T00:00:00Z")])     // after the mark (t0 = 2025-06-15)
    // A lookup retried 10 days after the mark (review of A8, round 6, item 3): the episode that aired in between is
    // not sent (the user marked what had aired then), nor the undated one before it.
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: m, generation: s.generation,
                                 now: t0.addingTimeInterval(10 * 86400))
    #expect(r == NuvioSeriesWatchedResult(outcome: .queued, queued: 3))
    #expect(s.outbox.keys == ["tt0903747_s1e1", "tt0903747_s1e2", "tt0903747_s1e3"])
    let last = { (k: String) in s.outbox.entries[k]?.push.lastWatched }
    #expect(last("tt0903747_s1e1") == ms("2010-03-01T00:00:00Z"))
    #expect(last("tt0903747_s1e2") == ms("2010-03-01T00:00:00Z"))
    #expect(last("tt0903747_s1e3") == ms("2010-03-15T00:00:00Z"))
    // Aired exactly at the mark: still sent, at the mark.
    var at = chosen()
    let edge = meta([video(1, 1, released: "2010-03-01"), video(1, 2, released: "2025-06-15T15:06:40.000Z")])
    _ = at.noteLookedUpSeries(marker(), current: marker(), meta: edge, generation: at.generation,
                              now: t0.addingTimeInterval(10 * 86400))
    #expect(at.outbox.entry("tt0903747_s1e2")?.push.lastWatched == NuvioMapping.epochMS(t0))
    #expect(s.outbox.bulkEntries.values.allSatisfy { $0.push.lastWatched > 0 && $0.markedMS == NuvioMapping.epochMS(t0) })
    #expect(s.outbox.bulkEntries.values.allSatisfy { $0.notedAt == t0.addingTimeInterval(10 * 86400) })
}

@Test func nuvioSeriesWithoutAPlausibleAirDateIsCounted() {
    var s = chosen()
    let none = meta([video(1, 1, released: nil), video(1, 2, released: "1940-01-01")])
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: none, generation: s.generation, now: t0)
    #expect(r == NuvioSeriesWatchedResult(outcome: .noDate, noDate: 1))   // the dated one; the undated one is no tail
    #expect(s.outbox.isEmpty)
    // Missing runtimes do not matter when nothing counts as aired: every implausibly dated episode is counted.
    let mixed = meta(runtime: nil, [video(1, 1, released: "1940-01-01", runtime: "30 min"), video(1, 2, released: "1941-01-01")])
    #expect(s.noteLookedUpSeries(marker(), current: marker(), meta: mixed, generation: s.generation, now: t0)
            == NuvioSeriesWatchedResult(outcome: .noDate, noDate: 2))
    // A mark that itself is implausibly old: nothing had aired by then, nothing is sent.
    let ancient = marker(at: Date(timeIntervalSince1970: -700_000_000))
    let r2 = s.noteLookedUpSeries(ancient, current: ancient, meta: meta([video(1, 1)]), generation: s.generation, now: t0)
    #expect(r2 == NuvioSeriesWatchedResult(outcome: .noEpisodes) && s.outbox.isEmpty)
}

@Test func nuvioOutboxSeriesEpisodeDecidesWithTheMark() {
    let mark = NuvioMapping.epochMS(t0)
    func ep(_ e: Int, last: Int, position: Int = 1000) -> NuvioProgressPush {
        NuvioProgressPush(contentID: "tt0903747", contentType: "series", videoID: "tt0903747:1:\(e)", season: 1,
                          episode: e, position: position, duration: 2_700_000, lastWatched: last)
    }
    var o = NuvioOutbox()
    // Queued playback between the air date and the mark: the mark is newer, the episode replaces it.
    o.note(ep(1, last: mark - 60_000), now: t0)
    // Queued playback after the mark: it stays.
    o.note(ep(2, last: mark + 60_000), now: t0)
    let r = o.noteBulk([ep(1, last: 1_000), ep(2, last: 1_000), ep(3, last: 1_000)], markedAt: t0, now: t0)
    #expect(r.queued == 2)
    #expect(o.entry("tt0903747_s1e1")?.bulk == true && o.entry("tt0903747_s1e1")?.push.lastWatched == 1_000)
    #expect(o.entry("tt0903747_s1e2")?.bulk == false && o.entry("tt0903747_s1e2")?.push.lastWatched == mark + 60_000)
    // A later play note replaces the episode; one older than the mark (but newer than the air date) does not.
    o.note(ep(3, last: mark - 1), now: t0)
    #expect(o.entry("tt0903747_s1e3")?.bulk == true)
    o.note(ep(3, last: mark), now: t0)                                     // equal: replaces, as before
    #expect(o.entry("tt0903747_s1e3")?.bulk == false)
    // Marked again later: replaces the earlier mark's entry (same air date, newer mark).
    o.noteBulk([ep(1, last: 1_000)], markedAt: t0.addingTimeInterval(60), now: t0.addingTimeInterval(60))
    #expect(o.entry("tt0903747_s1e1")?.markedMS == mark + 60_000)
    // An entry of an older mark does not replace it.
    o.noteBulk([ep(1, last: 2_000)], markedAt: t0, now: t0.addingTimeInterval(70))
    #expect(o.entry("tt0903747_s1e1")?.push.lastWatched == 1_000)
    // Without a mark (older callers): `lastWatched` decides, as before.
    var plain = NuvioOutbox()
    plain.noteBulk([ep(1, last: 5)], now: t0)
    #expect(plain.entry("tt0903747_s1e1")?.decidingMS == 5 && plain.entry("tt0903747_s1e1")?.markedMS == nil)
}

@Test func nuvioOutboxRekeyCollisionDecidesWithTheMark() {
    let mark = NuvioMapping.epochMS(t0)
    var o = NuvioOutbox()
    // Played under the account's id before the mark, the series then queued under the IMDb id.
    o.note(NuvioProgressPush(contentID: "tmdb:1396", contentType: "series", videoID: "tmdb:1396:1:1", season: 1,
                             episode: 1, position: 1000, duration: 2_700_000, lastWatched: mark - 60_000), now: t0)
    o.noteBulk([NuvioProgressPush(contentID: "tt0903747", contentType: "series", videoID: "tt0903747:1:1", season: 1,
                                  episode: 1, position: 0, duration: 2_700_000, lastWatched: 1_000)],
               markedAt: t0, now: t0)
    o.rewrite(contentID: "tt0903747", to: "tmdb:1396", series: true)
    #expect(o.count == 1)
    let e = o.entry("tmdb:1396_s1e1")
    #expect(e?.bulk == true && e?.push.lastWatched == 1_000 && e?.markedMS == mark && e?.push.videoID == "tmdb:1396:1:1")
}

@Test func nuvioOutboxSeriesEpisodesAgeAndEvictByQueueTime() {
    let old = ms("2008-01-20T00:00:00Z")
    func eps(_ cid: String, _ n: Int, last: Int) -> [NuvioProgressPush] {
        (1...n).map { e in
            NuvioProgressPush(contentID: cid, contentType: "series", videoID: "\(cid):1:\(e)", season: 1, episode: e,
                              position: 0, duration: 2_700_000, lastWatched: last)
        }
    }
    // Aired 17 years ago, queued now: kept for `maxAge` from the queue time.
    var o = NuvioOutbox()
    o.noteBulk(eps("tt1", 3, last: old), markedAt: t0, now: t0)
    o.prune(now: t0.addingTimeInterval(86400))
    #expect(o.count == 3)
    o.prune(now: t0.addingTimeInterval(NuvioOutbox.maxAge - 1))
    #expect(o.count == 3)
    o.prune(now: t0.addingTimeInterval(NuvioOutbox.maxAge + 1))
    #expect(o.isEmpty)
    // The cap evicts the series queued longest ago, not the one with the oldest air dates.
    var c = NuvioOutbox()
    c.noteBulk(eps("tt100", NuvioOutbox.maxBulk - 10, last: ms("2024-01-01T00:00:00Z")), markedAt: t0, now: t0)
    let r = c.noteBulk(eps("tt200", 30, last: old), markedAt: t0.addingTimeInterval(1), now: t0.addingTimeInterval(1))
    #expect(r == NuvioOutbox.BulkResult(queued: 30, evicted: 20))
    #expect(c.bulkEntries.values.filter { $0.push.contentID == "tt200" }.count == 30)
    // And through the state's prune (tombstones and outbox together).
    var s = chosen()
    _ = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(5), generation: s.generation, now: t0)
    s.prune(now: t0.addingTimeInterval(3600))
    #expect(s.outbox.count == 5)
}

@Test func nuvioOutboxBatchOrderWithAirDatesIsTotalAndPlaybackFirst() {
    var o = NuvioOutbox()
    func eps(_ cid: String, _ dates: [Int]) -> [NuvioProgressPush] {
        dates.enumerated().map { i, d in
            NuvioProgressPush(contentID: cid, contentType: "series", videoID: "\(cid):1:\(i + 1)", season: 1,
                              episode: i + 1, position: 0, duration: 2_700_000, lastWatched: d)
        }
    }
    // Series A queued first with newer air dates, B later with older ones; equal air dates inside B.
    o.noteBulk(eps("ttA", [3_000, 1_000_000, 2_000]), markedAt: t0, now: t0)
    o.noteBulk(eps("ttB", [500, 500, 10]), markedAt: t0.addingTimeInterval(5), now: t0.addingTimeInterval(5))
    o.note(playback("tt5", last: NuvioMapping.epochMS(t0) + 9), now: t0.addingTimeInterval(6))
    let b = o.batch()
    #expect(b.map(\.key) == ["tt5", "ttA_s1e3", "ttA_s1e1", "ttA_s1e2", "ttB_s1e3", "ttB_s1e1", "ttB_s1e2"])
    // Same outbox, same request, whatever the dictionary order (a decoded copy).
    let copy = try? JSONDecoder().decode(NuvioOutbox.self, from: JSONEncoder().encode(o))
    #expect(copy?.batch().map(\.key) == b.map(\.key))
    // After the push the account's 204 confirms exactly what was sent.
    o.confirm(b, now: t0)
    #expect(o.isEmpty)
}

@Test func nuvioOutboxConfirmOfASeriesEpisodeReplacedInFlight() {
    var o = NuvioOutbox()
    let air = NuvioProgressPush(contentID: "tt1", contentType: "series", videoID: "tt1:1:1", season: 1, episode: 1,
                                position: 0, duration: 2_700_000, lastWatched: 1_000)
    o.noteBulk([air], markedAt: t0, now: t0)
    let sent = o.batch()
    // Played meanwhile (newer than the mark): the 204 for the episode does not drop the play.
    var play = air; play.position = 600_000; play.lastWatched = NuvioMapping.epochMS(t0) + 1
    o.note(play, now: t0)
    o.confirm(sent, now: t0)
    #expect(o.entry("tt1_s1e1")?.push == play)
    // Marked again meanwhile: the same row goes out (same air date), so the 204 settles it.
    var p = NuvioOutbox()
    p.noteBulk([air], markedAt: t0, now: t0)
    let first = p.batch()
    p.noteBulk([air], markedAt: t0.addingTimeInterval(9), now: t0.addingTimeInterval(9))
    p.confirm(first, now: t0)
    #expect(p.isEmpty)
}

@Test func nuvioOutboxMarkRoundTripsAndOldFilesLoad() throws {
    var o = NuvioOutbox()
    o.noteBulk([NuvioProgressPush(contentID: "tt1", contentType: "series", videoID: "tt1:1:1", season: 1, episode: 1,
                                  position: 0, duration: 2_700_000, lastWatched: 1_000)], markedAt: t0, now: t0)
    let back = try JSONDecoder().decode(NuvioOutbox.self, from: JSONEncoder().encode(o))
    #expect(back == o && back.entry("tt1_s1e1")?.markedMS == NuvioMapping.epochMS(t0))
    // An episode stored before the mark was kept decides with its `lastWatched`.
    let json = """
    {"entries":{},"bulkEntries":{"tt1_s1e1":{"push":{"content_id":"tt1","content_type":"series","video_id":"tt1:1:1",
    "season":1,"episode":1,"position":2,"duration":2,"last_watched":3},"kind":"watched","notedAt":0}}}
    """
    let old = try JSONDecoder().decode(NuvioOutbox.self, from: Data(json.utf8))
    #expect(old.entry("tt1_s1e1")?.markedMS == nil && old.entry("tt1_s1e1")?.decidingMS == 3)
    // Playback entries never carry the field.
    var plain = NuvioOutbox()
    plain.note(playback("tt2", last: 1), now: t0)
    #expect(!String(decoding: try JSONEncoder().encode(plain), as: UTF8.self).contains("markedMS"))
}

@Test func nuvioSeriesTombstonesDecideWithTheMark() {
    // An undo after the mark drops every queued episode, however old its air date, and a lookup still running.
    var s = chosen()
    _ = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(20), generation: s.generation, now: t0)
    #expect(s.outbox.count == 20 && s.outbox.bulkEntries.values.allSatisfy { $0.push.lastWatched < NuvioMapping.epochMS(t0) })
    s.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: t0.addingTimeInterval(1))
    #expect(s.outbox.isEmpty)
    #expect(s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(20), generation: s.generation,
                                 now: t0.addingTimeInterval(2)).outcome == .dropped)
    // A tombstone from before the mark (un-marked last year, marked again now) blocks nothing, although every air
    // date is older than it.
    var t = chosen()
    t.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: t0.addingTimeInterval(-86400))
    let r = t.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(20), generation: t.generation, now: t0)
    #expect(r.outcome == .queued && r.queued == 20 && t.outbox.count == 20)
    // The pending retry follows the mark too.
    var p = chosen()
    p.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: t0.addingTimeInterval(-86400))
    p.notePendingSeries(marker(), now: t0)
    #expect(p.seriesRetries(now: t0.addingTimeInterval(NuvioSeriesWatched.retryGap), entry: book([marker()])) == [marker()])
}

@Test func nuvioSeriesUsesTheAccountsContentID() {
    var s = chosen()
    s.link(NuvioIDLink(local: "tt0903747", remote: "tmdb:1396", series: true))
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: meta([video(1, 1)]), generation: s.generation, now: t0)
    #expect(r.outcome == .queued)
    #expect(s.outbox.keys == ["tmdb:1396_s1e1"])
}

@Test func nuvioSeriesWithoutRuntimeQueuesNothingOrCountsTheGaps() {
    var s = chosen()
    let none = meta(runtime: nil, [video(1, 1), video(1, 2)])
    let r1 = s.noteLookedUpSeries(marker(), current: marker(), meta: none, generation: s.generation, now: t0)
    #expect(r1 == NuvioSeriesWatchedResult(outcome: .noLength, noLength: 2))
    #expect(s.outbox.isEmpty)
    let some = meta(runtime: nil, [video(1, 1, runtime: "30 min"), video(1, 2), video(1, 3)])
    let r2 = s.noteLookedUpSeries(marker(), current: marker(), meta: some, generation: s.generation, now: t0)
    #expect(r2 == NuvioSeriesWatchedResult(outcome: .queued, queued: 1, noLength: 2))
    #expect(s.outbox.keys == ["tt0903747_s1e1"])
    // No aired episode: nothing. Lookup failed: nothing now, retried later (review of A8, item 4).
    let r3 = s.noteLookedUpSeries(marker(), current: marker(), meta: meta([video(1, 1, released: future)]),
                                  generation: s.generation, now: t0)
    #expect(r3 == NuvioSeriesWatchedResult(outcome: .noEpisodes))
    let r4 = s.noteLookedUpSeries(marker(), current: marker(), meta: nil, generation: s.generation, now: t0)
    #expect(r4 == NuvioSeriesWatchedResult(outcome: .unreachable))
    #expect(s.pendingSeries.map(\.itemID) == ["tt0903747"])
}

// MARK: Retry of a lookup that did not get through (review of A8, item 4)

private func book(_ entries: [WatchProgress]) -> (String) -> WatchProgress? {
    let byID = Dictionary(uniqueKeysWithValues: entries.map { ($0.id, $0) })
    return { byID[$0] }
}

@Test func nuvioSeriesRetryAfterAFailedLookup() {
    var s = chosen()
    let m = marker()
    s.notePendingSeries(m, now: t0)                                       // at the mark (app killed meanwhile …)
    #expect(s.noteLookedUpSeries(m, current: m, meta: nil, generation: s.generation, now: t0).outcome == .unreachable)
    #expect(s.pendingSeries.count == 1 && s.outbox.isEmpty)
    // A full pass right after the mark waits (the first lookup may still run); later it hands the marker out.
    #expect(s.seriesRetries(now: t0.addingTimeInterval(10), entry: book([m])).isEmpty)
    let later = t0.addingTimeInterval(NuvioSeriesWatched.retryGap)
    #expect(s.seriesRetries(now: later, entry: book([m])) == [m])
    #expect(s.pendingSeries.first?.retries == 1)
    // The lookup gets through: queued, the pending mark settled.
    let r = s.noteLookedUpSeries(m, current: m, meta: longMeta(12), generation: s.generation, now: later)
    #expect(r.outcome == .queued && r.queued == 12 && s.pendingSeries.isEmpty)
}

@Test func nuvioSeriesRetryAtMostTwoPerPassAndBounded() {
    var s = chosen()
    let marks = (1...3).map { marker("tt\(100 + $0)", at: t0) }
    for (i, m) in marks.enumerated() { s.notePendingSeries(m, now: t0.addingTimeInterval(Double(i))) }
    var now = t0.addingTimeInterval(NuvioSeriesWatched.retryGap + 10)
    let first = s.seriesRetries(now: now, entry: book(marks))
    #expect(first.count == NuvioSeriesWatched.retriesPerPass && first.map(\.id) == ["tt101", "tt102"])
    now += NuvioSeriesWatched.retryGap
    #expect(s.seriesRetries(now: now, entry: book(marks)).map(\.id) == ["tt103", "tt101"])   // fewest lookups first
    // Each mark gets `maxRetries` lookups handed out (plus the one at the mark), then stays without more.
    for _ in 0..<20 { now += NuvioSeriesWatched.retryGap; _ = s.seriesRetries(now: now, entry: book(marks)) }
    #expect(s.pendingSeries.count == 3 && s.pendingSeries.allSatisfy { $0.retries == NuvioSeriesWatched.maxRetries })
    #expect(s.seriesRetries(now: now + NuvioSeriesWatched.retryGap, entry: book(marks)).isEmpty)
    // At most `maxPending`, the oldest go; and none after `pendingMaxAge`.
    var c = chosen()
    for i in 0..<(NuvioSeriesWatched.maxPending + 5) {
        c.notePendingSeries(marker("tt\(500 + i)"), now: t0.addingTimeInterval(Double(i)))
    }
    #expect(c.pendingSeries.count == NuvioSeriesWatched.maxPending && c.pendingSeries.first?.itemID == "tt505")
    // A mark without lookups left goes before an older one that still has some.
    var e = chosen()
    e.pendingSeries = (0..<NuvioSeriesWatched.maxPending).map {
        NuvioPendingSeries(itemID: "tt\(700 + $0)", notedAt: t0.addingTimeInterval(Double($0)), triedAt: t0,
                           retries: $0 == 5 ? NuvioSeriesWatched.maxRetries : 0)
    }
    e.notePendingSeries(marker("tt799"), now: t0.addingTimeInterval(100))
    #expect(e.pendingSeries.count == NuvioSeriesWatched.maxPending)
    #expect(!e.pendingSeries.contains { $0.itemID == "tt705" } && e.pendingSeries.contains { $0.itemID == "tt700" })
    let all = (0..<(NuvioSeriesWatched.maxPending + 5)).map { marker("tt\(500 + $0)") }
    #expect(c.seriesRetries(now: t0.addingTimeInterval(NuvioSeriesWatched.pendingMaxAge + 30), entry: book(all)).isEmpty)
    #expect(c.pendingSeries.isEmpty)
}

@Test func nuvioSeriesRetryEndsWithTheMarker() {
    var s = chosen()
    s.notePendingSeries(marker(), now: t0)
    s.notePendingSeries(marker("tt0141842"), now: t0)
    let later = t0.addingTimeInterval(NuvioSeriesWatched.retryGap)
    // Un-marked without a tombstone reaching the state (other id), or the entry is now episode progress: gone.
    var unfinished = marker("tt0141842"); unfinished.finished = false
    #expect(s.seriesRetries(now: later, entry: book([unfinished])).isEmpty && s.pendingSeries.isEmpty)
    // "Als ungesehen": the tombstone drops it at once.
    s.notePendingSeries(marker(), now: t0)
    s.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: t0.addingTimeInterval(1))
    #expect(s.pendingSeries.isEmpty)
    // Another account or another profile: gone with the rest of the state.
    s.notePendingSeries(marker(), now: t0)
    var other = s
    other.resetForAccount("00000000-0000-4000-8000-0000000000AA")
    #expect(other.pendingSeries.isEmpty)
    s.choose(NuvioProfile(id: "00000000-0000-4000-8000-000000000103", profileIndex: 3, name: "Drei"))
    #expect(s.pendingSeries.isEmpty)
}

@Test func nuvioSeriesRetryFollowsAReKey() {
    // Marked as `tmdb:1396` (no IMDb id while offline); a pass moved the marker to `tt0903747` meanwhile.
    var s = chosen()
    let provisional = marker("tmdb:1396")
    s.notePendingSeries(provisional, now: t0)
    // The lookup that ran across the re-key finds no marker at the old id: kept for the retry.
    #expect(s.noteLookedUpSeries(provisional, current: nil, meta: longMeta(3), generation: s.generation,
                                 now: t0).outcome == .dropped)
    #expect(s.pendingSeries.count == 1)
    s.link(NuvioIDLink(local: "tt0903747", remote: "tmdb:1396", series: true))
    let moved = marker()
    let due = s.seriesRetries(now: t0.addingTimeInterval(NuvioSeriesWatched.retryGap), entry: book([moved]))
    #expect(due == [moved] && s.pendingSeries.map(\.itemID) == ["tt0903747"])
    let r = s.noteLookedUpSeries(moved, current: moved, meta: longMeta(3), generation: s.generation, now: t0)
    #expect(r.outcome == .queued && s.pendingSeries.isEmpty)
    #expect(s.outbox.keys == ["tmdb:1396_s1e1", "tmdb:1396_s1e2", "tmdb:1396_s1e3"])
}

@Test func nuvioSeriesPendingRoundTripsAndOldFilesLoad() throws {
    var s = chosen()
    s.notePendingSeries(marker(), now: t0)
    let back = try JSONDecoder().decode(NuvioState.self, from: JSONEncoder().encode(s))
    #expect(back == s && back.pendingSeries.count == 1)
    let old = try JSONDecoder().decode(NuvioState.self, from: Data(#"{"profileIndex":2,"generation":3}"#.utf8))
    #expect(old.pendingSeries.isEmpty && old.profileIndex == 2)
    // Counts only in what the state prints.
    #expect(!s.description.contains("tt0903747") && !String(reflecting: s).contains("tt0903747"))
}

@Test func nuvioSeriesDroppedWhenTheMarkOrTheChoiceChanged() {
    let m = meta([video(1, 1)])
    // Un-marked (the book entry is gone), replaced by episode progress, or marked again later.
    var s = chosen()
    #expect(s.noteLookedUpSeries(marker(), current: nil, meta: m, generation: s.generation, now: t0).outcome == .dropped)
    var unfinished = marker(); unfinished.finished = false
    #expect(s.noteLookedUpSeries(marker(), current: unfinished, meta: m, generation: s.generation, now: t0).outcome == .dropped)
    #expect(s.noteLookedUpSeries(marker(), current: marker(at: t0.addingTimeInterval(5)), meta: m,
                                 generation: s.generation, now: t0).outcome == .dropped)
    // A tombstone made after the mark ("als ungesehen" in the same moment).
    s.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: t0.addingTimeInterval(1))
    #expect(s.noteLookedUpSeries(marker(), current: marker(), meta: m, generation: s.generation, now: t0).outcome == .dropped)
    #expect(s.outbox.isEmpty)
    // Another account profile chosen meanwhile (or another account).
    var c = chosen()
    let before = c.generation
    c.choose(NuvioProfile(id: "00000000-0000-4000-8000-000000000103", profileIndex: 3, name: "Drei"))
    #expect(c.noteLookedUpSeries(marker(), current: marker(), meta: m, generation: before, now: t0).outcome == .dropped)
    #expect(c.outbox.isEmpty)
    // No profile, an id the account cannot address, or not a whole-series marker.
    var none = NuvioState()
    #expect(none.noteLookedUpSeries(marker(), current: marker(), meta: m, generation: none.generation, now: t0).outcome == .dropped)
    var k = chosen()
    let kitsu = marker("kitsu:1", type: "anime")
    #expect(k.noteLookedUpSeries(kitsu, current: kitsu, meta: m, generation: k.generation, now: t0).outcome == .dropped)
    #expect(k.outbox.isEmpty)
}

@Test func nuvioSeriesOverTheCapIsSkippedWhole() {
    var s = chosen()
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(NuvioOutbox.maxBulk + 1),
                                 generation: s.generation, now: t0)
    #expect(r == NuvioSeriesWatchedResult(outcome: .tooMany, episodes: NuvioOutbox.maxBulk + 1))
    #expect(s.outbox.isEmpty)
    let fits = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(NuvioOutbox.maxBulk),
                                    generation: s.generation, now: t0)
    #expect(fits.outcome == .queued && fits.queued == NuvioOutbox.maxBulk)
}

@Test func nuvioSeriesKeepsANewerQueuedEpisode() {
    // A newer local play of one episode stays (latest wins); the others are queued.
    var s = chosen()
    let later = NuvioProgressPush(contentID: "tt0903747", contentType: "series", videoID: "tt0903747:1:1", season: 1,
                                  episode: 1, position: 1000, duration: 2_700_000,
                                  lastWatched: NuvioMapping.epochMS(t0) + 5000)
    s.outbox.note(later, now: t0)
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: meta([video(1, 1), video(1, 2)]),
                                 generation: s.generation, now: t0)
    #expect(r.outcome == .queued && r.queued == 1)
    #expect(s.outbox.entries["tt0903747_s1e1"]?.push == later)
    #expect(s.outbox.entries["tt0903747_s1e1"]?.bulk == false)
}

// MARK: Outbox bounds

@Test func nuvioOutboxBulkNeverEvictsPlayback() {
    var o = NuvioOutbox()
    for i in 0..<NuvioOutbox.maxEntries { o.note(playback("tt\(1000 + i)", last: 1000 + i), now: t0) }
    let eps = (1...650).map { (e: Int) -> NuvioProgressPush in
        NuvioProgressPush(contentID: "tt0903747", contentType: "series", videoID: "tt0903747:1:\(e)", season: 1,
                          episode: e, position: 0, duration: 2_700_000, lastWatched: 5000)
    }
    let r = o.noteBulk(eps, now: t0.addingTimeInterval(10))
    #expect(r == NuvioOutbox.BulkResult(queued: 650, evicted: 0))
    #expect(o.entries.count == NuvioOutbox.maxEntries + 650)
    #expect(o.entries.values.filter { !$0.bulk }.count == NuvioOutbox.maxEntries)
    // Bulk entries go out as watched: position = duration.
    #expect(o.entries["tt0903747_s1e7"]?.push.position == 2_700_000)
    // More playback beyond its own cap evicts the oldest playback, never an episode of the series.
    o.note(playback("tt9999", last: 9999), now: t0.addingTimeInterval(20))
    #expect(o.entries.values.filter { !$0.bulk }.count == NuvioOutbox.maxEntries)
    #expect(o.entries["tt1000"] == nil && o.entries["tt9999"] != nil)
    #expect(o.entries.values.filter(\.bulk).count == 650)
}

@Test func nuvioOutboxBulkCapEvictsTheOldestSeriesEpisodes() {
    var o = NuvioOutbox()
    func eps(_ cid: String, _ n: Int) -> [NuvioProgressPush] {
        (1...n).map { e in
            NuvioProgressPush(contentID: cid, contentType: "series", videoID: "\(cid):1:\(e)", season: 1, episode: e,
                              position: 0, duration: 2_700_000, lastWatched: 5000)
        }
    }
    o.note(playback("tt1", last: 1), now: t0)
    #expect(o.noteBulk(eps("tt100", NuvioOutbox.maxBulk - 10), now: t0).evicted == 0)
    let r = o.noteBulk(eps("tt200", 30), now: t0.addingTimeInterval(1))
    #expect(r == NuvioOutbox.BulkResult(queued: 30, evicted: 20))
    #expect(o.entries.values.filter(\.bulk).count == NuvioOutbox.maxBulk)
    #expect(o.entries.values.filter { $0.bulk && $0.push.contentID == "tt200" }.count == 30)   // the newer series whole
    #expect(o.entries["tt1"] != nil)
}

@Test func nuvioOutboxBatchesPlaybackFirstAndBounded() {
    var o = NuvioOutbox()
    let eps = (1...650).map { e in
        NuvioProgressPush(contentID: "tt0903747", contentType: "series", videoID: "tt0903747:\(e / 100 + 1):\(e)",
                          season: e / 100 + 1, episode: e, position: 0, duration: 2_700_000, lastWatched: 1)
    }
    o.noteBulk(eps, now: t0)
    o.note(playback("tt5", last: 9000), now: t0)
    o.note(playback("tt6", last: 8000), now: t0)
    // The documented server batch is at most 500 items; one request carries at most `maxEntries`.
    #expect(NuvioOutbox.maxEntries <= 500)
    var sent = Set<String>(), requests = 0
    while !o.isEmpty {
        let b = o.batch()
        #expect(b.count <= NuvioOutbox.maxEntries)
        if requests == 0 { #expect(b.prefix(2).map(\.key) == ["tt6", "tt5"]) }   // playback before the backlog
        for x in b { #expect(sent.insert(x.key).inserted) }
        o.confirm(b, now: t0)
        requests += 1
        if requests > 10 { break }
    }
    #expect(requests == 4)
    #expect(sent.count == 652)                                             // nothing dropped
}

@Test func nuvioOutboxBulkAgesLikeEveryEntry() {
    var o = NuvioOutbox()
    o.noteBulk([NuvioProgressPush(contentID: "tt1", contentType: "series", videoID: "tt1:1:1", season: 1, episode: 1,
                                  position: 0, duration: 2_700_000, lastWatched: 1)], now: t0)
    o.prune(now: t0.addingTimeInterval(NuvioOutbox.maxAge - 1))
    #expect(o.entries.count == 1)
    o.prune(now: t0.addingTimeInterval(NuvioOutbox.maxAge + 1))
    #expect(o.isEmpty)
}

@Test func nuvioOutboxBulkFlagRoundTrips() throws {
    var o = NuvioOutbox()
    o.noteBulk([NuvioProgressPush(contentID: "tt1", contentType: "series", videoID: "tt1:1:1", season: 1, episode: 1,
                                  position: 0, duration: 2_700_000, lastWatched: 1)], now: t0)
    let back = try JSONDecoder().decode(NuvioOutbox.self, from: JSONEncoder().encode(o))
    #expect(back == o && back.entries["tt1_s1e1"]?.bulk == true)
    // A file written before series episodes existed reads as playback.
    let json = """
    {"entries":{"tt1":{"push":{"content_id":"tt1","content_type":"movie","video_id":"tt1","position":1,"duration":2,
    "last_watched":3},"kind":"watched","notedAt":0}}}
    """
    let old = try JSONDecoder().decode(NuvioOutbox.self, from: Data(json.utf8))
    #expect(old.entries["tt1"]?.bulk == false && old.count == 1 && old.bulkEntries.isEmpty)
    // Without series episodes the file has no key of them (as before).
    var plain = NuvioOutbox()
    plain.note(playback("tt2", last: 1), now: t0)
    let text = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
    #expect(!text.contains("bulk"))
}

/// The outbox as builds before A8 decoded it (copied shape: `entries` only, the entry's four fields, lossy entries)
/// and its `trim`: at most 200 entries, the oldest `notedAt` go.
private struct PreA8Outbox: Decodable {
    struct Entry: Decodable {
        var push: NuvioProgressPush
        var kind: NuvioOutbox.Kind
        var notedAt: Date
        var attempts: Int
        enum CodingKeys: String, CodingKey { case push, kind, notedAt, attempts }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            push = try c.decode(NuvioProgressPush.self, forKey: .push)
            kind = (try? c.decodeIfPresent(NuvioOutbox.Kind.self, forKey: .kind)) ?? .progress
            notedAt = (try? c.decodeIfPresent(Date.self, forKey: .notedAt)) ?? Date(timeIntervalSinceReferenceDate: 0)
            attempts = ((try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? nil) ?? 0
        }
    }
    var entries: [String: Entry]
    var lastAttemptAt: Date?
    enum CodingKeys: String, CodingKey { case entries, lastAttemptAt }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = ((try? c.decodeIfPresent([String: Lossy<Entry>].self, forKey: .entries)) ?? [:]).compactMapValues(\.value)
        lastAttemptAt = (try? c.decodeIfPresent(Date.self, forKey: .lastAttemptAt)) ?? nil
    }
    mutating func trim() {
        guard entries.count > 200 else { return }
        let gone = entries.sorted { a, b in
            a.value.notedAt != b.value.notedAt ? a.value.notedAt < b.value.notedAt : a.key < b.key
        }.prefix(entries.count - 200).map(\.key)
        for k in gone { entries[k] = nil }
    }
}

@Test func nuvioOutboxOlderBuildKeepsEveryPlaybackEntry() throws {
    // Review of A8, item 3: back on an older build, the series episodes are invisible to it; its trim evicts none of
    // the playback entries for them.
    var s = chosen()
    for i in 0..<150 { s.outbox.note(playback("tt\(2000 + i)", last: 2000 + i), now: t0.addingTimeInterval(Double(i))) }
    _ = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(450), generation: s.generation,
                             now: t0.addingTimeInterval(-86400))                  // older notes than every playback one
    #expect(s.outbox.count == 600 && s.outbox.bulkEntries.count == 450)
    let data = try JSONEncoder().encode(s)
    struct OldState: Decodable { var outbox: PreA8Outbox }
    var old = try JSONDecoder().decode(OldState.self, from: data).outbox
    old.trim()
    #expect(old.entries.count == 150)
    #expect(Set(old.entries.keys) == Set(s.outbox.playbackEntries.keys))
    #expect(old.entries.values.allSatisfy { $0.push.contentID != "tt0903747" })
    // And this build reads both parts back.
    let back = try JSONDecoder().decode(NuvioState.self, from: data)
    #expect(back.outbox == s.outbox && back.outbox.entries.values.filter(\.bulk).count == 450)
}

// MARK: Un-mark

@Test func nuvioSeriesUnmarkDropsTheUnsentEpisodes() {
    var s = chosen()
    s.link(NuvioIDLink(local: "tt0903747", remote: "tmdb:1396", series: true))
    s.outbox.note(playback("tt0137523", last: 1), now: t0)
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(450), generation: s.generation, now: t0)
    #expect(r.queued == 450)
    // One batch went out before the un-mark.
    s.outbox.confirm(s.outbox.batch(), now: t0)
    #expect(s.outbox.entries.count == 251)
    // "Als ungesehen" on the tile: the book loses the marker, the tombstone drops what is still queued; nothing is
    // deleted on the account (owner decision "Nein, nur lokal").
    var book = ProgressBook()
    book.markWatched(item: MetaPreview(id: "tt0903747", type: "series", name: "S"), series: true, now: t0)
    book.markUnwatched(itemID: "tt0903747")
    #expect(book.entries["tt0903747"] == nil)
    let recorded = s.noteRemoval(["tt0903747"], kind: .markedUnwatched, now: t0.addingTimeInterval(2))
    #expect(recorded)
    #expect(s.outbox.entries.values.allSatisfy { $0.push.contentID != "tmdb:1396" })
    #expect(s.outbox.isEmpty)                                              // the playback entry went in the first batch
    // A lookup still running for that mark queues nothing afterwards.
    let late = s.noteLookedUpSeries(marker(), current: book.entries["tt0903747"], meta: longMeta(10),
                                    generation: s.generation, now: t0)
    #expect(late.outcome == .dropped && s.outbox.isEmpty)
}

@Test func nuvioSeriesUnmarkKeepsOtherTitles() {
    var s = chosen()
    _ = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(30), generation: s.generation, now: t0)
    s.outbox.note(playback("tt0137523", last: 1), now: t0)
    s.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: t0.addingTimeInterval(2))
    #expect(s.outbox.keys == ["tt0137523"])
}

// MARK: Passes

/// Takes every push; counts the requests.
private final class TakingNuvio: NuvioSyncAPI, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var pushed: [[NuvioProgressPush]] = []
    func profiles(_ s: NuvioSession) async throws -> [NuvioProfile] { [profile2] }
    func progress(profile: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioProgressRow> { NuvioPage(rows: []) }
    func progressCursor(profile: Int, _ s: NuvioSession) async throws -> Int { 0 }
    func progressDelta(profile: Int, since: Int, limit: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioProgressEvent> {
        NuvioPage(rows: [])
    }
    func push(profile: Int, _ entries: [NuvioProgressPush], _ s: NuvioSession) async throws {
        lock.withLock { pushed.append(entries) }
    }
    func watched(profile: Int, page: Int, pageSize: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioWatchedItem> {
        NuvioPage(rows: [])
    }
    func watchedCursor(profile: Int, _ s: NuvioSession) async throws -> Int { 0 }
    func watchedDelta(profile: Int, since: Int, limit: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioWatchedEvent> {
        NuvioPage(rows: [])
    }
}

@Test func nuvioSeriesGoesOutInBoundedPushPasses() async {
    var s = chosen()
    _ = s.noteLookedUpSeries(marker(), current: marker(), meta: longMeta(650), generation: s.generation, now: t0)
    s.outbox.note(playback("tt0137523", last: NuvioMapping.epochMS(t0) + 1), now: t0)
    let api = TakingNuvio()
    let deps = NuvioSyncDependencies(api: api, imdbID: { _ in .notFound }, meta: { _ in nil }, now: { t0 })
    var passes = 0
    while true {
        let before = s.outbox.entries.count
        let r = await NuvioSync.run(.pushOnly(force: true), session: session, book: ProgressBook(), state: s, using: deps)
        s = r.state
        passes += 1
        #expect(r.summary.pushed <= NuvioOutbox.maxEntries)
        guard NuvioPushChain.another(outcome: r.outcome, summary: r.summary, waitingBefore: before,
                                     waitingAfter: s.outbox.entries.count), passes < 20 else { break }
    }
    #expect(passes == 4)
    #expect(s.outbox.isEmpty)
    #expect(api.pushed.map(\.count) == [200, 200, 200, 51])
    #expect(api.pushed[0].first?.contentID == "tt0137523")                 // playback first
    let keys = Set(api.pushed.flatMap { $0 }.map(NuvioOutbox.key))
    #expect(keys.count == 651)
    let episodes = api.pushed.flatMap { $0 }.filter { $0.contentID == "tt0903747" }
    #expect(episodes.count == 650 && episodes.allSatisfy { $0.position == $0.duration })
}

/// Takes every push and hands it back in the progress delta, as the account echoes what it stored.
private final class EchoNuvio: NuvioSyncAPI, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var rows: [NuvioProgressRow] = []
    func profiles(_ s: NuvioSession) async throws -> [NuvioProfile] { [profile2] }
    func progress(profile: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioProgressRow> { NuvioPage(rows: []) }
    func progressCursor(profile: Int, _ s: NuvioSession) async throws -> Int { 0 }
    func progressDelta(profile: Int, since: Int, limit: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioProgressEvent> {
        let all = lock.withLock { rows }
        let events = all.enumerated().map { i, r in
            NuvioProgressEvent(eventID: i + 1, operation: .upsert, progressKey: r.progressKey, row: r)
        }.filter { $0.eventID > since }.prefix(limit)
        return NuvioPage(rows: Array(events), lastEventID: events.last?.eventID)
    }
    func push(profile: Int, _ entries: [NuvioProgressPush], _ s: NuvioSession) async throws {
        lock.withLock {
            rows += entries.map {
                NuvioProgressRow(contentID: $0.contentID, contentType: $0.contentType, videoID: $0.videoID,
                                 season: $0.season, episode: $0.episode, position: $0.position, duration: $0.duration,
                                 lastWatched: $0.lastWatched)
            }
        }
    }
    func watched(profile: Int, page: Int, pageSize: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioWatchedItem> {
        NuvioPage(rows: [])
    }
    func watchedCursor(profile: Int, _ s: NuvioSession) async throws -> Int { 0 }
    func watchedDelta(profile: Int, since: Int, limit: Int, _ s: NuvioSession) async throws -> NuvioPage<NuvioWatchedEvent> {
        NuvioPage(rows: [])
    }
}

@Test func nuvioSeriesEchoOfTheOwnPushLeavesTheMarkerAlone() async {
    // The delta pull after the push returns exactly the pushed rows, `last_watched` = air dates years before the
    // mark. The whole-series marker is newer than each: it stays, no episode entries with old times appear in the
    // book (continue watching, history), the in-progress film keeps its place. Also with a tombstone from before the
    // mark (un-marked once, marked again).
    for oldTombstone in [false, true] {
        var s = chosen()
        s.bootstrapDone = true
        s.progressCursor = 0
        s.watchedCursor = 0
        s.lastPullAt = t0.addingTimeInterval(-3600)
        if oldTombstone { s.tombstone(itemID: "tt0903747", kind: .markedUnwatched, at: t0.addingTimeInterval(-86400)) }
        var b = ProgressBook()
        b.entries["tt0137523"] = WatchProgress(id: "tt0137523", item: MetaPreview(id: "tt0137523", type: "movie", name: "F"),
                                               position: 600, duration: 6000, updated: t0.addingTimeInterval(-600),
                                               finished: false)
        b.markWatched(item: MetaPreview(id: "tt0903747", type: "series", name: "Serie"), series: true, now: t0)
        let marked = b.entries["tt0903747"]!
        #expect(marked.updated == t0)
        let r = s.noteLookedUpSeries(marked, current: marked, meta: longMeta(12), generation: s.generation, now: t0)
        #expect(r.queued == 12)
        let api = EchoNuvio()
        let deps = NuvioSyncDependencies(api: api, imdbID: { _ in .notFound }, meta: { _ in nil },
                                         now: { t0.addingTimeInterval(60) })
        let pushed = await NuvioSync.run(.pushOnly(force: true), session: session, book: b, state: s, using: deps)
        #expect(pushed.state.outbox.isEmpty && api.rows.count == 12)
        #expect(api.rows.allSatisfy { $0.lastWatched == NuvioMapping.epochMS(pastDate) && $0.position == $0.duration })
        let pulled = await NuvioSync.run(.full, session: session, book: pushed.book, state: pushed.state, using: deps)
        #expect(pulled.outcome == .ok, "\(oldTombstone)")
        #expect(pulled.book == b, "\(oldTombstone)")
        #expect(pulled.book.entries["tt0903747"]?.updated == t0 && pulled.book.entries["tt0903747"]?.finished == true)
        #expect(pulled.state.staged.isEmpty && pulled.state.outbox.isEmpty && pulled.state.progressCursor == 12)
    }
}

@Test func nuvioPushChainOnlyAfterAFullBatchThatMadeProgress() {
    var full = NuvioSyncSummary()
    full.pushed = NuvioOutbox.maxEntries
    #expect(NuvioPushChain.another(outcome: .ok, summary: full, waitingBefore: 650, waitingAfter: 450))
    #expect(NuvioPushChain.another(outcome: .partial, summary: full, waitingBefore: 650, waitingAfter: 450))
    #expect(!NuvioPushChain.another(outcome: .ok, summary: full, waitingBefore: 650, waitingAfter: 0))     // done
    #expect(!NuvioPushChain.another(outcome: .ok, summary: full, waitingBefore: 650, waitingAfter: 650))   // not stored
    var small = full; small.pushed = 12
    #expect(!NuvioPushChain.another(outcome: .ok, summary: small, waitingBefore: 650, waitingAfter: 450))
    var refused = full; refused.pushError = .status(400, code: nil)
    #expect(!NuvioPushChain.another(outcome: .partial, summary: refused, waitingBefore: 650, waitingAfter: 450))
    #expect(!NuvioPushChain.another(outcome: .offline, summary: full, waitingBefore: 650, waitingAfter: 450))
    #expect(!NuvioPushChain.another(outcome: .cancelled, summary: full, waitingBefore: 650, waitingAfter: 450))
}

// MARK: Log

@Test func nuvioSeriesLogLinesAreCountsOnly() {
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .queued, queued: 62, noLength: 3))
            == "nuvio: gesehen ganze Serie · 62 Folgen vorgemerkt · 3 ohne Laufzeit")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .queued, queued: 1))
            == "nuvio: gesehen ganze Serie · 1 Folgen vorgemerkt")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .queued, queued: 30, evicted: 20))
            == "nuvio: gesehen ganze Serie · 30 Folgen vorgemerkt · 20 ältere Serienfolgen verdrängt")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .noLength, noLength: 8))
            == "nuvio: gesehen ganze Serie ohne Laufzeit · 8 Folgen · 1 übersprungen")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .queued, queued: 9, noLength: 1, noDate: 2))
            == "nuvio: gesehen ganze Serie · 9 Folgen vorgemerkt · 1 ohne Laufzeit · 2 ohne Ausstrahlungsdatum")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .noLength, noLength: 1, noDate: 4))
            == "nuvio: gesehen ganze Serie ohne Laufzeit · 1 Folgen · 4 ohne Ausstrahlungsdatum · 1 übersprungen")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .noDate, noDate: 3))
            == "nuvio: gesehen ganze Serie ohne Ausstrahlungsdatum · 3 Folgen · 1 übersprungen")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .noEpisodes))
            == "nuvio: gesehen ganze Serie ohne Folgenliste · 1 übersprungen")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .tooMany, episodes: 4000))
            == "nuvio: gesehen ganze Serie · 4000 Folgen, mehr als \(NuvioOutbox.maxBulk) · 1 übersprungen")
    #expect(NuvioSeriesWatched.logLine(NuvioSeriesWatchedResult(outcome: .dropped))
            == "nuvio: gesehen ganze Serie inzwischen geändert · 1 verworfen")
    #expect(NuvioSeriesWatched.notAddressableLine == "nuvio: gesehen ganze Serie ohne Kontokennung · 1 übersprungen")
}

// MARK: Review of A8, round 6

@Test func nuvioSignOutClearsEverythingUnsentIncludingPendingSeries() {
    // Item 1: a series marked while its lookup failed, then "Abmelden", then a sign-in to the same account within
    // `pendingMaxAge`: the retry must not queue the series, as nothing else unsent survives the sign-out.
    var s = chosen()
    s.outbox.note(playback("tt0137523", last: 1), now: t0)
    _ = s.noteLookedUpSeries(marker("tt0141842"), current: marker("tt0141842"), meta: longMeta(5),
                             generation: s.generation, now: t0)
    s.notePendingSeries(marker(), now: t0)
    s.tombstone(itemID: "tt0000099", kind: .removedFromContinue, at: t0)
    s.link(NuvioIDLink(local: "tt0000098", remote: "tmdb:98", series: false))
    s.progressCursor = 7
    #expect(s.outbox.playbackEntries.count == 1 && s.outbox.bulkEntries.count == 5 && s.pendingSeries.count == 1)
    let before = s
    let cleared = s.clearForSignOut()
    #expect(cleared)
    #expect(s.outbox.isEmpty && s.outbox.bulkEntries.isEmpty && s.pendingSeries.isEmpty)
    // Profile choice, cursors, ids, tombstones and the generation stay (a sign-in to the same account goes on).
    var kept = before
    kept.outbox.removeAll()
    kept.pendingSeries = []
    #expect(s == kept)
    let again = s.clearForSignOut()
    #expect(!again)                                                        // nothing left: no write needed
    // Only a pending series: still a change.
    var p = chosen()
    p.notePendingSeries(marker(), now: t0)
    let pendingOnly = p.clearForSignOut()
    #expect(pendingOnly && p.pendingSeries.isEmpty)
    // Signed in again two days later: no retry, nothing queued.
    let later = t0.addingTimeInterval(2 * 86400)
    #expect(p.seriesRetries(now: later, entry: book([marker()])).isEmpty && p.outbox.isEmpty)
    var empty = chosen()
    let nothing = empty.clearForSignOut()
    #expect(!nothing)
}

@Test func nuvioSeriesPlaceholderDatesCountAsUndated() {
    // Item 2: a date before `earliestAired` (1970-01-02T00:00:00Z) is no date at all; the gap rule decides.
    for placeholder in ["0001-01-01", "1900-01-01", "1970-01-01T00:00:00.000Z", "1970-01-01T23:59:59Z"] {
        // In the tail: not aired, and the undated announced episodes before it are not sent either.
        let tail = meta([video(1, 1, released: "2010-03-01"), video(1, 2, released: nil), video(1, 3, released: "TBA"),
                         video(1, 4, released: placeholder)])
        #expect(pairs(NuvioSeriesWatched.episodes(meta: tail, now: t0)) == [[1, 1]], "\(placeholder)")
        var s = chosen()
        let r = s.noteLookedUpSeries(marker(), current: marker(), meta: tail, generation: s.generation, now: t0)
        #expect(r == NuvioSeriesWatchedResult(outcome: .queued, queued: 1), "\(placeholder)")
        #expect(s.outbox.keys == ["tt0903747_s1e1"], "\(placeholder)")
        // Between aired episodes: filled by the gap rule, sent with a neighbour's date.
        let gap = meta([video(1, 1, released: "2010-03-01"), video(1, 2, released: placeholder),
                        video(1, 3, released: "2010-03-15")])
        var g = chosen()
        _ = g.noteLookedUpSeries(marker(), current: marker(), meta: gap, generation: g.generation, now: t0)
        #expect(g.outbox.entry("tt0903747_s1e2")?.push.lastWatched == ms("2010-03-01T00:00:00Z"), "\(placeholder)")
        #expect(g.outbox.count == 3 && g.outbox.bulkEntries.values.allSatisfy { $0.push.lastWatched > 0 })
    }
    // The bound itself is plausible and a positive epoch ms; a second before it is not.
    #expect(NuvioMapping.epochMS(NuvioSeriesWatched.earliestAired) == 86_400_000)
    let edge = meta([video(1, 1, released: "1970-01-02"), video(1, 2, released: "1970-01-01T23:59:59Z")])
    let eps = NuvioSeriesWatched.episodes(meta: edge, now: t0)
    #expect(pairs(eps) == [[1, 1]] && eps.first?.aired.map(NuvioMapping.epochMS) == 86_400_000)
}

@Test func nuvioSeriesFromBefore1970QueuesNothingAndIsCounted() {
    // A real series that aired 1965-1969: every date is before the bound, nothing counts as aired, nothing is
    // queued, and the lookup settles with the existing "ohne Ausstrahlungsdatum" count (dated episodes only).
    var s = chosen()
    s.notePendingSeries(marker(), now: t0)
    let m = meta([video(1, 1, released: "1965-09-17"), video(1, 2, released: "1965-09-24"), video(1, 3, released: nil),
                  video(2, 1, released: "1969-12-31T20:00:00.000Z"), video(0, 1, released: "1965-01-01")])
    #expect(NuvioSeriesWatched.episodes(meta: m, now: t0).isEmpty)
    let r = s.noteLookedUpSeries(marker(), current: marker(), meta: m, generation: s.generation, now: t0)
    #expect(r == NuvioSeriesWatchedResult(outcome: .noDate, noDate: 3))
    #expect(NuvioSeriesWatched.logLine(r) == "nuvio: gesehen ganze Serie ohne Ausstrahlungsdatum · 3 Folgen · 1 übersprungen")
    #expect(s.outbox.isEmpty && s.pendingSeries.isEmpty)
}

@Test func nuvioPushChainPausesBetweenChainedPasses() {
    // Item 5: 3000 episodes are 15 chained push passes; a short pause before each spreads them out. The app sleeps
    // `pause` before a pass requested with `reason`, then checks session and profile as before every pass.
    #expect(NuvioPushChain.pause == .seconds(2))
    #expect(NuvioPushChain.reason == "folgen")
    #expect(NuvioPushChain.pausesBefore(reason: NuvioPushChain.reason))
    #expect(!NuvioPushChain.pausesBefore(reason: "gesehen") && !NuvioPushChain.pausesBefore(reason: "vordergrund"))
}

@Test func nuvioSeriesPendingMarkIsLookedUpAgainExactlyMaxRetriesTimes() {
    // Item 6: the lookup at the mark, then `maxRetries` (6) lookups handed out by full passes: 7 in all.
    #expect(NuvioSeriesWatched.maxRetries == 6)
    var s = chosen()
    s.notePendingSeries(marker(), now: t0)
    var now = t0, handedOut = 0
    for _ in 0..<20 {
        now += NuvioSeriesWatched.retryGap
        handedOut += s.seriesRetries(now: now, entry: book([marker()])).count
    }
    #expect(handedOut == NuvioSeriesWatched.maxRetries && s.pendingSeries.map(\.retries) == [6])
    // Round 7, item 2: the sixth lookup handed out may still run and end unreachable: that cannot note the mark
    // again with a fresh count; the exhausted mark stays, without lookups, until it ages out.
    #expect(s.noteLookedUpSeries(marker(), current: marker(), meta: nil, generation: s.generation, now: now).outcome
        == .unreachable)
    #expect(s.pendingSeries.map(\.retries) == [6] && s.pendingSeries.first?.notedAt == t0)
    now += NuvioSeriesWatched.retryGap
    #expect(s.seriesRetries(now: now, entry: book([marker()])).isEmpty && s.pendingSeries.count == 1)
    // The series marked again after it was noted starts over.
    var again = s
    let remark = marker(at: now)
    again.notePendingSeries(remark, now: now)
    #expect(again.pendingSeries.map(\.retries) == [0] && again.pendingSeries.first?.notedAt == now)
    // Aged out: gone.
    let aged = t0.addingTimeInterval(NuvioSeriesWatched.pendingMaxAge + 1)
    #expect(s.seriesRetries(now: aged, entry: book([marker()])).isEmpty && s.pendingSeries.isEmpty)
}
