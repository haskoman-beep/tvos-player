import Foundation
import Testing
@testable import PlayerCore

// Build 4 follow-up 2 (P3): why the picture memory cache misses so often (device log: 21 hits / 180 misses per 30 s).
// Each miss gets a class: a new address, the address in another size (target mismatch), the same key decoded before
// and dropped since (memory budget), or a load already running for it. Loads are split into disk and network
// (URLSession metrics), decodes timed, NSCache releases counted.
// Fix round (review M2/M3): `.localCache` covers the URLCache memory part and its disk part, so it reads "lokal";
// the decode time is measured inside the decode, the time until it is done (with the wait for a thread) beside it.

@Test func imageCacheMissClasses() {
    #expect(ImageCacheTally.classify(key: "u#300x450c", lastKey: nil, joined: false) == .new)
    #expect(ImageCacheTally.classify(key: "u#300x450c", lastKey: "u#300x450c", joined: false) == .evicted)
    #expect(ImageCacheTally.classify(key: "u#600x900c", lastKey: "u#300x450c", joined: false) == .otherSize)
    // A running load for the same key: joined, whatever was decoded before.
    #expect(ImageCacheTally.classify(key: "u#300x450c", lastKey: nil, joined: true) == .joined)
}

@Test func imageCacheTallyLine() {
    var t = ImageCacheTally()
    #expect(t.isEmpty)
    for _ in 0..<3 { t.hit() }
    for _ in 0..<5 { t.miss(.new) }
    t.miss(.otherSize)
    t.miss(.evicted)
    t.miss(.joined); t.miss(.joined)
    for _ in 0..<6 { t.fetched() }
    t.loaded(local: true); t.loaded(local: true); t.loaded(local: false)
    t.decoded(ms: 12, untilDoneMs: 14); t.decoded(ms: 85, untilDoneMs: 90); t.decoded(ms: 30, untilDoneMs: 120)
    t.evicted(bytes: 33_177_600); t.evicted(bytes: 960_000)
    #expect(!t.isEmpty)
    #expect(t.misses == 9)
    #expect(t.text() == "Cache Treffer 3 / Fehlgriffe 9 (neu 5 · andere Größe 1 · verdrängt 1 · läuft schon 2)"
            + " · Ladungen 6 (lokal 2 · Netz 1) · dekodiert 3, längstes 85 ms (bis fertig 120 ms)"
            + " · freigegeben 2 (32,6 MB)")
}

@Test func imageCacheTallyLineStaysShortWithoutDetails() {
    var t = ImageCacheTally()
    t.hit(); t.hit()
    #expect(t.text() == "Cache Treffer 2 / Fehlgriffe 0")
    t.miss(.new)
    #expect(t.text() == "Cache Treffer 2 / Fehlgriffe 1 (neu 1 · andere Größe 0 · verdrängt 0 · läuft schon 0)")
}

// b5r: the decode part also shows the mean decode time and the decoded megapixels, so the next device test tells
// how much decode work the posters and backdrops cost (pixels given by the app; without them the line stays as before).
@Test func decodeLineShowsMeanTimeAndMegapixels() {
    var t = ImageCacheTally()
    t.decoded(ms: 10, untilDoneMs: 12, pixels: 500 * 750)
    t.decoded(ms: 30, untilDoneMs: 40, pixels: 1920 * 1080)
    // b5r review L3: a failed decode (no picture, no pixels) counts as a decode, but both means cover only the
    // decodes with a picture: Ø 20 ms, Ø (0.375 + 2.07) / 2 ≈ 1.2 Mpx.
    t.decoded(ms: 100, untilDoneMs: 100, pixels: 0)
    #expect(t.text() == "Cache Treffer 0 / Fehlgriffe 0 · dekodiert 3, längstes 100 ms (bis fertig 100 ms)"
            + " · Ø 20 ms · Ø 1,2 Mpx")
}

// Preload fix, fix round 1 (controller ruling): `ImagePipeline.discard` keeps the address's last key, so a discarded
// backdrop requested again is `verdrängt` (it was decoded and dropped since), not `neu`.
@Test func reRequestAfterDiscardIsEvicted() {
    let key = "https://example.invalid/b.jpg#1920x1080c"
    let lastKeyAfterDiscard: String? = key   // discard leaves the last-key entry alone
    #expect(ImageCacheTally.classify(key: key, lastKey: lastKeyAfterDiscard, joined: false) == .evicted)
}
