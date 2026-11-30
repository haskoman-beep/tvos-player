import Foundation
import Testing
@testable import PlayerCore

// Review of A8, item 5: what a full outbox (3000 series episodes beside 200 playback entries) costs on the main
// actor. Runs only with NUVIO_BENCH set (prints numbers, asserts no timing). Invented values only.

private let t0 = Date(timeIntervalSince1970: 1_750_000_000)
private let user = "00000000-0000-4000-8000-000000000001"
private let profile2 = NuvioProfile(id: "00000000-0000-4000-8000-000000000102", userID: user, profileIndex: 2,
                                    name: "Zwei")

private func full() -> NuvioState {
    var s = NuvioState()
    s.userID = user
    s.choose(profile2)
    for i in 0..<NuvioOutbox.maxEntries {
        s.outbox.note(NuvioProgressPush(contentID: "tt\(1_000_000 + i)", contentType: "movie",
                                        videoID: "tt\(1_000_000 + i)", position: 1000, duration: 6_000_000,
                                        lastWatched: 1000 + i), now: t0)
    }
    s.outbox.noteBulk((0..<NuvioOutbox.maxBulk).map { i in
        NuvioProgressPush(contentID: "tt0903747", contentType: "series", videoID: "tt0903747:\(i / 100 + 1):\(i % 100 + 1)",
                          season: i / 100 + 1, episode: i % 100 + 1, position: 0, duration: 2_700_000, lastWatched: 5000)
    }, now: t0)
    return s
}

private func seriesMeta(_ n: Int) -> MetaDetail? {
    let videos = (0..<n).map { i in
        #"{"id":"x:\#(i)","season":\#(i / 100 + 1),"episode":\#(i % 100 + 1),"released":"2008-01-20T12:00:00.000Z"}"#
    }
    let json = #"{"id":"tt0903747","type":"series","name":"S","runtime":"45 min","videos":[\#(videos.joined(separator: ","))]}"#
    return try? JSONDecoder().decode(MetaDetail.self, from: Data(json.utf8))
}

/// Median of `runs` timings of `body`, in milliseconds.
private func measure(_ runs: Int, _ body: () -> Void) -> Double {
    let clock = ContinuousClock()
    var ms: [Double] = []
    for _ in 0..<runs {
        let d = clock.measure(body)
        ms.append(Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15)
    }
    return ms.sorted()[ms.count / 2]
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["NUVIO_BENCH"] != nil))
func nuvioOutboxBenchFullOutbox() throws {
    let s = full()
    #expect(s.outbox.entries.count == NuvioOutbox.maxEntries + NuvioOutbox.maxBulk)
    var lines: [String] = []
    func line(_ name: String, _ ms: Double) { lines.append(name + ": " + String(format: "%.3f ms", ms)) }

    // saveNuvioState: the JSON encoding of the whole state (the file write itself not included).
    line("encode state", measure(9) { _ = try? JSONEncoder().encode(s) })
    let data = try JSONEncoder().encode(s)
    lines.append("state bytes: \(data.count)")
    line("decode state", measure(9) { _ = try? JSONDecoder().decode(NuvioState.self, from: data) })

    // nuvioNote's per-report work while playing: a newer position of a queued film (keys before/after, noteLocal,
    // whose outbox.note trims).
    let film = WatchProgress(id: "tt1000005", item: MetaPreview(id: "tt1000005", type: "movie", name: "F"),
                             position: 600, duration: 6000, updated: t0, finished: false)
    var st = s
    var n = 0
    line("nuvioNote per report, key sets (c390308)", measure(51) {
        n += 1
        var e = film
        e.position = Double(600 + n)
        e.updated = t0.addingTimeInterval(Double(n))
        let before = st.outbox.keys
        _ = st.noteLocal(e, kind: .progress, now: t0)
        _ = st.outbox.keys != before
    })
    line("nuvioNote per report, noteLocalChange", measure(51) {
        n += 1
        var e = film
        e.position = Double(600 + n)
        e.updated = t0.addingTimeInterval(Double(n))
        _ = st.noteLocalChange(e, kind: .progress, now: t0) == .added
    })
    var o = s.outbox
    var m = 0
    line("outbox.note (trim) per report", measure(51) {
        m += 1
        o.note(NuvioProgressPush(contentID: "tt1000005", contentType: "movie", videoID: "tt1000005", position: 1000,
                                 duration: 6_000_000, lastWatched: 10_000 + m), now: t0)
    })

    // A series of 3000 episodes looked up into an empty outbox, and the episode rule alone.
    let meta = seriesMeta(NuvioOutbox.maxBulk)
    let marker = WatchProgress(id: "tt0903747", item: MetaPreview(id: "tt0903747", type: "series", name: "S"),
                               position: 0, duration: 0, updated: t0, finished: true)
    var base = NuvioState()
    base.userID = user
    base.choose(profile2)
    line("noteLookedUpSeries 3000", measure(5) {
        var x = base
        _ = x.noteLookedUpSeries(marker, current: marker, meta: meta, generation: x.generation, now: t0)
    })
    line("episodes(meta:) 3000", measure(5) { _ = NuvioSeriesWatched.episodes(meta: meta, now: t0) })
    print("NUVIO-BENCH\n" + lines.joined(separator: "\n"))
}
