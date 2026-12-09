import Foundation
import Testing
@testable import PlayerCore

/// W4 (4.2, IMG-02): which home cards the poster prefetch asks for, and its addon budget.
@Suite struct HomePosterPrefetchTests {
    private func keys(_ n: Int) -> [String] { (0..<n).map { "k\($0)" } }

    @Test func aheadTakesTheNextSixOnce() {
        var plan = HomePosterPrefetchPlan()
        let k = keys(20)
        do { let r = plan.ahead(k, focus: 3); #expect(r == ["k4", "k5", "k6", "k7", "k8", "k9"]) }
        do { let r = plan.ahead(k, focus: 4); #expect(r == ["k10"]) }
    }

    @Test func aheadStopsAtTheRowEnd() {
        var plan = HomePosterPrefetchPlan()
        let k = keys(8)
        do { let r = plan.ahead(k, focus: 5); #expect(r == ["k6", "k7"]) }
        do { let r = plan.ahead(k, focus: 7); #expect(r == []) }
        var fresh = HomePosterPrefetchPlan()
        do { let r = fresh.ahead(k, focus: -1); #expect(r == []) }
        do { let r = fresh.ahead(k, focus: 8); #expect(r == []) }
        do { let r = fresh.ahead(k, focus: 99); #expect(r == []) }
    }

    @Test func belowNeedsLoadedItems() {
        var plan = HomePosterPrefetchPlan()
        do { let r = plan.below([]); #expect(r == []) }
        let k = keys(10)
        do { let r = plan.below(k); #expect(r == ["k0", "k1", "k2", "k3", "k4", "k5"]) }
        do { let r = plan.below(k); #expect(r == []) }
        var other = HomePosterPrefetchPlan()
        do { let r = other.ahead(["a", "b", "c"], focus: 0); #expect(r == ["b", "c"]) }
        do { let r = other.below(["b", "x"]); #expect(r == ["x"]) }
    }

    @Test func addonBudgetAllowsThirtyPerMinute() {
        var plan = HomePosterPrefetchPlan()
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        for _ in 0..<30 { do { let r = plan.takeAddon(now: t0); #expect(r) } }
        do { let r = plan.takeAddon(now: t0); #expect(!r) }
        do { let r = plan.takeAddon(now: t0.addingTimeInterval(59)); #expect(!r) }
        do { let r = plan.takeAddon(now: t0.addingTimeInterval(60)); #expect(r) }
    }

    @Test func askedMemoryIsBounded() {
        var plan = HomePosterPrefetchPlan()
        for i in 0...HomePosterPrefetchPlan.rememberLimit { _ = plan.below(["u\(i)"]) }
        do { let r = plan.below(["u0"]); #expect(r == ["u0"]) }
        do { let r = plan.below(["u\(HomePosterPrefetchPlan.rememberLimit)"]); #expect(r == []) }
    }

    @Test func resetForgetsAskedAndBudget() {
        var plan = HomePosterPrefetchPlan()
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        _ = plan.below(keys(3))
        for _ in 0..<30 { _ = plan.takeAddon(now: t0) }
        do { let r = plan.takeAddon(now: t0); #expect(!r) }
        plan.reset()
        do { let r = plan.below(keys(3)); #expect(r == ["k0", "k1", "k2"]) }
        do { let r = plan.takeAddon(now: t0); #expect(r) }
    }

    /// Fix round 1 (W4-2): a known addon poster address counts against the budget unless TMDB serves the picture.
    @Test func knownAddressCountsUnlessTMDBImageHost() {
        #expect(!HomePosterPrefetchPlan.countsAsAddon("https://image.tmdb.org/t/p/w342/abc.jpg"))
        #expect(!HomePosterPrefetchPlan.countsAsAddon("https://IMAGE.TMDB.ORG/t/p/original/abc.jpg"))
        #expect(HomePosterPrefetchPlan.countsAsAddon("https://addon.example.invalid/poster/tmdb:42.jpg"))
        #expect(HomePosterPrefetchPlan.countsAsAddon("https://image.tmdb.org.example.invalid/x.jpg"))
        #expect(HomePosterPrefetchPlan.countsAsAddon("not a url"))
    }

    /// Fix round 1: a card whose addon request was refused (budget, pause) can be asked again later.
    @Test func forgottenKeyIsAskedAgain() {
        var plan = HomePosterPrefetchPlan()
        let k = keys(10)
        do { let r = plan.ahead(k, focus: 0); #expect(r == ["k1", "k2", "k3", "k4", "k5", "k6"]) }
        plan.forget("k2")
        do { let r = plan.ahead(k, focus: 0); #expect(r == ["k2"]) }
        do { let r = plan.below(k); #expect(r == ["k0"]) }
    }

    @Test func constantsMatchTheBrief() {
        #expect(HomePosterPrefetchPlan.ahead == 6)
        #expect(HomePosterPrefetchPlan.below == 6)
        #expect(HomePosterPrefetchPlan.belowRestMilliseconds == 400)
        #expect(HomePosterPrefetchPlan.addonPerMinute == 30)
        #expect(HomePosterPrefetchPlan.rememberLimit == 600)
    }

    /// The pause line `tools/log_stats.py` reads (`RE_POSTER_PAUSE`; fixture `sample.log` carries this exact text).
    @Test func pauseLineOnlyWhenAPauseStarts() {
        var b = OverlayBackoff()
        let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)
        do { let r = b.noteFailurePauseLine(now: t0); #expect(r == "Addon-Poster pausiert 15 s (Fehler 1)") }
        do { let r = b.noteFailurePauseLine(now: t0.addingTimeInterval(1)); #expect(r == nil) }
        do { let r = b.noteFailurePauseLine(now: t0.addingTimeInterval(40)); #expect(r == "Addon-Poster pausiert 60 s (Fehler 3)") }
        b.noteSuccess()
        do { let r = b.noteFailurePauseLine(now: t0.addingTimeInterval(200)); #expect(r == "Addon-Poster pausiert 15 s (Fehler 1)") }
    }
}
