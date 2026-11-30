import Foundation
import Testing
@testable import PlayerCore

// Addendum A8 gap: a title marked watched without a known length gets its runtime from the title's metadata before
// it goes to the account (position = duration). Invented values only.

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

private func chosen() -> NuvioState {
    var s = NuvioState()
    s.userID = "u1"
    s.profileIndex = 1
    return s
}

private func markedFilm(_ id: String = "tt0137523", duration: Double = 0) -> WatchProgress {
    WatchProgress(id: id, item: MetaPreview(id: id, type: "movie", name: "Film"), position: 0, duration: duration,
                  updated: t0, finished: true)
}

private func markedEpisode(_ item: String = "tt0903747", season: Int = 1, number: Int = 2,
                           duration: Double = 0) -> WatchProgress {
    WatchProgress(id: "\(item):\(season):\(number)", item: MetaPreview(id: item, type: "series", name: "Serie"),
                  season: season, episode: number, position: 0, duration: duration, updated: t0, finished: true)
}

private func seriesMarker(_ item: String = "tt0903747") -> WatchProgress {
    WatchProgress(id: item, item: MetaPreview(id: item, type: "series", name: "Serie"), position: 0, duration: 0,
                  updated: t0, finished: true)
}

/// A meta as an addon sends it (lenient decoding, so `runtime` may be a number too).
private func meta(_ json: String) -> MetaDetail? {
    try? JSONDecoder().decode(MetaDetail.self, from: Data(json.utf8))
}

// MARK: Runtime text

@Test func nuvioRuntimeTextForms() {
    #expect(NuvioWatchedLength.minutes("112 min") == 112)
    #expect(NuvioWatchedLength.minutes("1h 52m") == 112)
    #expect(NuvioWatchedLength.minutes("1 h 52 min") == 112)
    #expect(NuvioWatchedLength.minutes("1h52m") == 112)
    #expect(NuvioWatchedLength.minutes("1 hr 52 mins") == 112)
    #expect(NuvioWatchedLength.minutes("1 hour 52 minutes") == 112)
    #expect(NuvioWatchedLength.minutes("1 Std. 52 Min.") == 112)
    #expect(NuvioWatchedLength.minutes("1 h 05 min") == 65)
    #expect(NuvioWatchedLength.minutes("1h 52") == 112)
    #expect(NuvioWatchedLength.minutes("45m") == 45)
    #expect(NuvioWatchedLength.minutes("  95 MIN  ") == 95)
    #expect(NuvioWatchedLength.minutes("112") == 112)
    #expect(NuvioWatchedLength.minutes("2h") == 120)
    #expect(NuvioWatchedLength.minutes("2 h") == 120)
}

@Test func nuvioRuntimeTextGarbageIsNil() {
    for s in [nil, "", "   ", "N/A", "abc", "min", "h", "1h 2h", "52m 1h", "10m 5m", "112 min 3", "1.5 h", "1,5 h",
              "1:52", "-5 min", "Episode 3", "3 episodes", "112 min?", "1 day", "99999999999999999999 min"] as [String?] {
        #expect(NuvioWatchedLength.minutes(s) == nil, "\(s ?? "nil")")
    }
}

@Test func nuvioRuntimePlausibilityBounds() {
    #expect(NuvioWatchedLength.minutes("0 min") == nil)
    #expect(NuvioWatchedLength.minutes("1 min") == nil)                // below the floor (server needs ≥ 60 s)
    #expect(NuvioWatchedLength.minutes("2 min") == 2)
    #expect(NuvioWatchedLength.minutes("600 min") == 600)
    #expect(NuvioWatchedLength.minutes("10 h") == 600)
    #expect(NuvioWatchedLength.minutes("601 min") == nil)
    #expect(NuvioWatchedLength.minutes("2019") == nil)                 // a year in the wrong field
    #expect(NuvioWatchedLength.minutes("0h 45m") == 45)
}

// MARK: When a lookup is needed

@Test func nuvioWatchedLookupOnlyForMarkedTitlesWithoutLength() {
    #expect(NuvioWatchedLength.needsLookup(markedFilm()))
    #expect(NuvioWatchedLength.needsLookup(markedFilm(duration: .infinity)))
    #expect(NuvioWatchedLength.needsLookup(markedFilm(duration: .nan)))
    #expect(NuvioWatchedLength.needsLookup(markedEpisode()))
    #expect(!NuvioWatchedLength.needsLookup(markedFilm(duration: 6000)))   // known length: sent as today
    #expect(!NuvioWatchedLength.needsLookup(seriesMarker()))                // whole series: not sent
    var unfinished = markedFilm(); unfinished.finished = false
    #expect(!NuvioWatchedLength.needsLookup(unfinished))
    // An anime entry without an episode is a whole-series marker too.
    let anime = WatchProgress(id: "tt1", item: MetaPreview(id: "tt1", type: "anime", name: "A"), position: 0,
                              duration: 0, updated: t0, finished: true)
    #expect(!NuvioWatchedLength.needsLookup(anime))
}

@Test func nuvioWatchedLookupMetaType() {
    #expect(NuvioWatchedLength.metaType(markedFilm()) == "movie")
    #expect(NuvioWatchedLength.metaType(markedEpisode()) == "series")
    let anime = WatchProgress(id: "tt1:1:1", item: MetaPreview(id: "tt1", type: "anime", name: "A"), season: 1,
                              episode: 1, position: 0, duration: 0, updated: t0, finished: true)
    #expect(NuvioWatchedLength.metaType(anime) == "series")
}

// MARK: Length from the metadata

@Test func nuvioWatchedLengthOfAFilm() {
    let m = meta(#"{"id":"tt0137523","type":"movie","name":"Film","runtime":"139 min"}"#)
    #expect(NuvioWatchedLength.seconds(for: markedFilm(), meta: m) == Double(139 * 60))
    #expect(NuvioWatchedLength.seconds(for: markedFilm(), meta: meta(#"{"id":"tt1","name":"F","runtime":139}"#)) == Double(139 * 60))
    #expect(NuvioWatchedLength.seconds(for: markedFilm(), meta: meta(#"{"id":"tt1","name":"F"}"#)) == nil)
    #expect(NuvioWatchedLength.seconds(for: markedFilm(), meta: meta(#"{"id":"tt1","name":"F","runtime":"TBA"}"#)) == nil)
    #expect(NuvioWatchedLength.seconds(for: markedFilm(), meta: nil) == nil)
}

@Test func nuvioWatchedLengthOfAnEpisodePrefersItsOwnRuntime() {
    let both = meta(#"""
    {"id":"tt0903747","type":"series","name":"S","runtime":"45 min",
     "videos":[{"id":"tt0903747:1:1","season":1,"episode":1,"runtime":"58 min"},
               {"id":"tt0903747:1:2","season":1,"episode":2,"runtime":"47m"},
               {"id":"tt0903747:1:3","season":1,"episode":3}]}
    """#)
    #expect(NuvioWatchedLength.seconds(for: markedEpisode(number: 2), meta: both) == Double(47 * 60))
    // No runtime of its own (or an unreadable one): the series' typical runtime.
    #expect(NuvioWatchedLength.seconds(for: markedEpisode(number: 3), meta: both) == Double(45 * 60))
    #expect(NuvioWatchedLength.seconds(for: markedEpisode(number: 9), meta: both) == Double(45 * 60))
    let garbage = meta(#"{"id":"tt1","name":"S","runtime":"45 min","videos":[{"id":"x","season":1,"episode":2,"runtime":"?"}]}"#)
    #expect(NuvioWatchedLength.seconds(for: markedEpisode(number: 2), meta: garbage) == Double(45 * 60))
    // Episode runtime without a series runtime.
    let onlyEpisode = meta(#"{"id":"tt1","name":"S","videos":[{"id":"x","season":1,"episode":2,"runtime":"22 min"}]}"#)
    #expect(NuvioWatchedLength.seconds(for: markedEpisode(number: 2), meta: onlyEpisode) == Double(22 * 60))
    // Nothing known: never an invented length.
    let none = meta(#"{"id":"tt1","name":"S","videos":[{"id":"x","season":1,"episode":2}]}"#)
    #expect(NuvioWatchedLength.seconds(for: markedEpisode(number: 2), meta: none) == nil)
    // A whole-series marker gets no length (it cannot go out).
    #expect(NuvioWatchedLength.seconds(for: seriesMarker(), meta: both) == nil)
}

@Test func nuvioWatchedFilledEntryEndsAtTheLength() {
    let m = meta(#"{"id":"tt0137523","name":"F","runtime":"2h 19min"}"#)
    let f = NuvioWatchedLength.filled(markedFilm(), meta: m)
    #expect(f?.duration == Double(139 * 60))
    #expect(f?.position == Double(139 * 60))
    #expect(f?.finished == true)
    #expect(f?.updated == t0)
    #expect(f?.id == "tt0137523")
    #expect(NuvioWatchedLength.filled(markedFilm(), meta: nil) == nil)
}

// MARK: Still the same mark

@Test func nuvioWatchedStillMarked() {
    let marked = markedFilm()
    #expect(NuvioWatchedLength.stillMarked(marked, current: marked))
    #expect(!NuvioWatchedLength.stillMarked(marked, current: nil))            // un-marked or removed
    var unfinished = marked; unfinished.finished = false
    #expect(!NuvioWatchedLength.stillMarked(marked, current: unfinished))
    var later = marked; later.updated = t0.addingTimeInterval(5)
    #expect(!NuvioWatchedLength.stillMarked(marked, current: later))          // marked again: that lookup decides
    var other = marked; other.item.id = "tt9"
    #expect(!NuvioWatchedLength.stillMarked(marked, current: other))
}

// MARK: Queue after the lookup

private let filmMeta = #"{"id":"tt0137523","name":"F","runtime":"139 min"}"#

@Test func nuvioLookedUpWatchedIsQueuedAtTheEnd() {
    var s = chosen()
    let marked = markedFilm()
    let r = s.noteLookedUpWatched(marked, current: marked, meta: meta(filmMeta), generation: s.generation, now: t0)
    #expect(r == .queued)
    #expect(s.outbox.entries["tt0137523"]?.kind == .watched)
    #expect(s.outbox.entries["tt0137523"]?.push.duration == 139 * 60_000)
    #expect(s.outbox.entries["tt0137523"]?.push.position == 139 * 60_000)
}

@Test func nuvioLookedUpWatchedEpisodeIsQueued() {
    var s = chosen()
    let marked = markedEpisode()
    let m = meta(#"{"id":"tt0903747","name":"S","runtime":"45 min"}"#)
    let r = s.noteLookedUpWatched(marked, current: marked, meta: m, generation: s.generation, now: t0)
    #expect(r == .queued)
    #expect(s.outbox.entries["tt0903747_s1e2"]?.push.duration == 45 * 60_000)
    #expect(s.outbox.entries["tt0903747_s1e2"]?.push.position == 45 * 60_000)
    #expect(s.outbox.entries["tt0903747_s1e2"]?.push.contentType == "series")
}

@Test func nuvioLookedUpWatchedWithoutLengthQueuesNothing() {
    var s = chosen()
    let marked = markedFilm()
    let r1 = s.noteLookedUpWatched(marked, current: marked, meta: nil, generation: s.generation, now: t0)
    #expect(r1 == .noLength)                                                  // failed lookup
    let r2 = s.noteLookedUpWatched(marked, current: marked, meta: meta(#"{"id":"tt1","name":"F"}"#),
                                   generation: s.generation, now: t0)
    #expect(r2 == .noLength)                                                  // meta without runtime
    #expect(s.outbox.isEmpty)
}

@Test func nuvioLookedUpWatchedDroppedWhenTheMarkIsGone() {
    var s = chosen()
    let marked = markedFilm()
    let m = meta(filmMeta)
    let r1 = s.noteLookedUpWatched(marked, current: nil, meta: m, generation: s.generation, now: t0)
    #expect(r1 == .dropped)                                                   // un-marked / removed meanwhile
    var unfinished = marked; unfinished.finished = false
    let r2 = s.noteLookedUpWatched(marked, current: unfinished, meta: m, generation: s.generation, now: t0)
    #expect(r2 == .dropped)
    // A tombstone made after the mark ("als ungesehen" in the same moment) wins too.
    var t = chosen()
    t.tombstone(itemID: "tt0137523", kind: .markedUnwatched, at: t0.addingTimeInterval(1))
    let r3 = t.noteLookedUpWatched(marked, current: marked, meta: m, generation: t.generation, now: t0)
    #expect(r3 == .dropped)
    #expect(s.outbox.isEmpty)
    #expect(t.outbox.isEmpty)
}

@Test func nuvioLookedUpWatchedDroppedForAnotherProfileChoiceOrNone() {
    let marked = markedFilm()
    let m = meta(filmMeta)
    // Profile chosen again (or another account) while the lookup ran: the generation moved on.
    var s = chosen()
    let before = s.generation
    s.choose(NuvioProfile(id: "00000000-0000-4000-8000-000000000102", profileIndex: 2, name: "B"))
    let r1 = s.noteLookedUpWatched(marked, current: marked, meta: m, generation: before, now: t0)
    #expect(r1 == .dropped)
    #expect(s.outbox.isEmpty)
    // No chosen profile at all.
    var none = NuvioState()
    let r2 = none.noteLookedUpWatched(marked, current: marked, meta: m, generation: none.generation, now: t0)
    #expect(r2 == .dropped)
    #expect(none.outbox.isEmpty)
    // An id the account cannot address.
    var k = chosen()
    let kitsu = markedFilm("kitsu:1")
    let r3 = k.noteLookedUpWatched(kitsu, current: kitsu, meta: m, generation: k.generation, now: t0)
    #expect(r3 == .dropped)
}

// MARK: Lenient episode runtime

@Test func metaVideoReadsAnOptionalRuntime() {
    let m = meta(#"{"id":"tt1","name":"S","videos":[{"id":"a","season":1,"episode":1,"runtime":24},{"id":"b","runtime":{"x":1}}]}"#)
    #expect(m?.videos?.count == 2)
    #expect(m?.videos?.first?.runtime == "24")
    #expect(m?.videos?.last?.runtime == nil)
}
