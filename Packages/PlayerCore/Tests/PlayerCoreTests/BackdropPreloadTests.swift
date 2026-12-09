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
    #expect(t.take() == "Hintergrund vorgeladen 2 · genutzt 1 · schon da 1")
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
