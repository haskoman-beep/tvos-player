import Foundation
import Testing
@testable import PlayerCore

// W4 task 1: measuring points for the home backdrop (focus landed until the crossfade begins), the backdrop
// preload tally and the home poster prefetch tally.

@Test func swapTimingMatchesOnlyTheStampedPicture() {
    let b = "https://example.invalid/b.jpg"
    #expect(BackdropSwapTiming.maxAge == 5)
    #expect(BackdropSwapTiming.ms(stampedURL: b, landedUptime: 10, url: b, shownUptime: 10.87) == 870)
    // Another address, no stamp, 6 s apart, shown before it landed: no figure.
    #expect(BackdropSwapTiming.ms(stampedURL: b, landedUptime: 10, url: "https://example.invalid/c.jpg", shownUptime: 10.87) == nil)
    #expect(BackdropSwapTiming.ms(stampedURL: nil, landedUptime: 10, url: b, shownUptime: 10.87) == nil)
    #expect(BackdropSwapTiming.ms(stampedURL: b, landedUptime: nil, url: b, shownUptime: 10.87) == nil)
    #expect(BackdropSwapTiming.ms(stampedURL: b, landedUptime: 10, url: b, shownUptime: 16) == nil)
    #expect(BackdropSwapTiming.ms(stampedURL: b, landedUptime: 10, url: b, shownUptime: 9.5) == nil)
}

@Test func preloadTallyLineAndEmptyWindow() {
    var t = BackdropPreloadTally()
    #expect(t.take() == nil)
    t.started(); t.started()
    t.alreadyThere()
    t.shown(preloaded: true)
    t.shown(preloaded: false)   // not preloaded: does not count as used
    #expect(t.take() == "Hintergrund vorgeladen 2 · genutzt 1 · unterwegs 0 · schon da 1")
    #expect(t.take() == nil)
}

@Test func homePrefetchTallyLine() {
    var t = HomePosterPrefetchTally()
    #expect(t.take() == nil)
    t.tiles(14, pictures: 9)
    var o = OverlayWarmTally(total: 6)
    o.record(.cache, found: true)
    for _ in 0..<4 { o.record(.network, found: true) }
    o.record(.network, found: false)
    t.add(o)
    #expect(t.take() == "Vorladen Startseite 14 Kacheln · Bilder 9 · Overlays 5/6 (Cache 1, Netz 5)")
    #expect(t.take() == nil)
}

// W4 task 2 (4.1): one backdrop preload at a time; while it runs only the newest request waits.

@Test func preloadSlotRunsOneAndKeepsOnlyTheNewest() {
    var s = BackdropPreloadSlot()
    #expect(s.request("a") == "a")
    #expect(s.request("b") == nil)
    #expect(s.request("c") == nil)
    #expect(s.finished() == "c")
    #expect(s.finished() == nil)
}

@Test func preloadSlotIgnoresTheSameURLAndDropsWaiting() {
    var s = BackdropPreloadSlot()
    #expect(s.request("a") == "a")
    #expect(s.request("a") == nil)
    #expect(s.request("b") == nil)
    #expect(s.request("b") == nil)   // the same as waiting
    s.dropWaiting()
    #expect(s.finished() == nil)
    // The slot is free again after the drop and the end.
    #expect(s.request("a") == "a")
}

@Test func heroPictureIsBackgroundElsePoster() {
    #expect(MetaPreview(id: "tt0000001", type: "movie", name: "", poster: "p", background: "b").heroPicture == "b")
    #expect(MetaPreview(id: "tt0000001", type: "movie", name: "", poster: "p").heroPicture == "p")
    #expect(MetaPreview(id: "tt0000001", type: "movie", name: "").heroPicture == nil)
}

// Fix round 1: a focus move drops the waiting request (no 7.9 MB load for a card the user passed long ago), and a
// swap to the waiting picture drops it too (the backdrop loads it itself).

@Test func preloadSlotFocusMoveDropsTheWaitingOne() {
    var s = BackdropPreloadSlot()
    #expect(s.request("a") == "a")
    #expect(s.request("b") == nil)
    s.dropWaiting()   // the focus moved on
    #expect(s.finished() == nil)
}

@Test func preloadSlotDropsOnlyTheMatchingWaitingOne() {
    var s = BackdropPreloadSlot()
    #expect(s.request("a") == "a")
    #expect(s.request("b") == nil)
    s.dropWaiting("c")
    s.dropWaiting("a")   // the running one is not waiting
    #expect(s.finished() == "b")
    #expect(s.request("c") == nil)
    s.dropWaiting("c")
    #expect(s.finished() == nil)
}

// Final review F2: a preload still running when the backdrop swaps to its picture is joined by `HeroPicture`
// (same in-flight load); it counts as `unterwegs`, not as unused.

@Test func preloadTallyCountsJoinedInFlight() {
    var t = BackdropPreloadTally()
    t.started(); t.started(); t.started()
    t.shown(preloaded: true)
    t.joinedInFlight()
    t.alreadyThere()
    #expect(t.take() == "Hintergrund vorgeladen 3 · genutzt 1 · unterwegs 1 · schon da 1")
    // A window with only a joined preload is activity too.
    t.joinedInFlight()
    #expect(t.take() == "Hintergrund vorgeladen 0 · genutzt 0 · unterwegs 1 · schon da 0")
    #expect(t.take() == nil)
}

@Test func preloadSlotKnowsTheRunningOne() {
    var s = BackdropPreloadSlot()
    #expect(!s.isRunning("a"))
    #expect(s.request("a") == "a")
    #expect(s.request("b") == nil)
    #expect(s.isRunning("a"))
    #expect(!s.isRunning("b"))   // waiting, not running
    #expect(s.finished() == "b")
    #expect(!s.isRunning("a"))
    #expect(s.isRunning("b"))
    #expect(s.finished() == nil)
    #expect(!s.isRunning("b"))
}
