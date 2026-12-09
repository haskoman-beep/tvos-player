import Foundation
import Testing
@testable import PlayerCore

// Build 5 (b5r): the home backdrop follows the focus only after a longer rest, and never while the user keeps
// pressing in a rhythm (device test 2: a swap every 1–1.5 s while pressing right, each one with crossfade and a hero
// info reload, missed frames mostly at "Hintergrund").

@Test func firstMoveRestsTheBaseTime() {
    var r = BackdropRest()
    #expect(r.moved(at: 10) == BackdropRest.baseMilliseconds)
    #expect(BackdropRest.baseMilliseconds == 800)
}

@Test func quickPressesKeepTheBaseRest() {
    var r = BackdropRest()
    _ = r.moved(at: 10)
    // 300 ms apart: 300 + margin is below the base, the base wins.
    #expect(r.moved(at: 10.3) == 800)
}

@Test func rhythmicPressesRestLongerThanTheirRhythm() {
    var r = BackdropRest()
    _ = r.moved(at: 10)
    // Pressing every 1.2 s: the rest is longer than the rhythm, so no swap lands between two presses.
    #expect(r.moved(at: 11.2) == 1200 + BackdropRest.marginMilliseconds)
    #expect(r.moved(at: 12.4) == 1500)
}

@Test func burstRestUsesTheLongestRecentGapAndIsCapped() {
    var r = BackdropRest()
    _ = r.moved(at: 0)
    _ = r.moved(at: 1.0)    // gap 1000
    #expect(r.moved(at: 1.4) == 1300)   // gap 400, longest recent 1000 → 1300
    #expect(r.moved(at: 1.8) == 1300)   // still within the last three gaps
    #expect(r.moved(at: 2.2) == 800)    // the 1000 ms gap fell out of the last three
    // Never above the cap.
    var c = BackdropRest()
    _ = c.moved(at: 0)
    #expect(c.moved(at: 1.45) == BackdropRest.maxMilliseconds)
}

@Test func longPauseEndsTheBurst() {
    var r = BackdropRest()
    _ = r.moved(at: 0)
    _ = r.moved(at: 1.2)
    // More than 2 s without a move: the user looked; the next move starts fresh (base rest, then the next short
    // gap alone decides).
    #expect(r.moved(at: 3.3) == 800)
    #expect(r.moved(at: 3.7) == 800)
}

// b5r review M2: device test 2 had swap gaps of 1.56–1.82 s; such a rhythm is a burst now and rests the cap.
@Test func pressesUpToTwoSecondsApartAreABurst() {
    #expect(BackdropRest.burstGapMilliseconds == 2000)
    var r = BackdropRest()
    _ = r.moved(at: 0)
    #expect(r.moved(at: 1.6) == BackdropRest.maxMilliseconds)
    #expect(r.moved(at: 3.4) == BackdropRest.maxMilliseconds)
    #expect(r.moved(at: 5.4) == BackdropRest.maxMilliseconds)   // exactly 2.0 s: still a burst
    #expect(r.moved(at: 7.5) == 800)                           // 2.1 s: a stop
}

// b5r review M1: badge pass and visible-tile prefetch on the home page wait out the longest rest plus the fade.
@Test func homeFocusQuietCoversTheLongestRestAndTheCrossfade() {
    #expect(BackdropRest.fadeMilliseconds == 600)
    #expect(BackdropRest.homeFocusQuiet == 2.1)
    #expect(BackdropRest.homeFocusQuiet * 1000 >= Double(BackdropRest.maxMilliseconds + BackdropRest.fadeMilliseconds))
    #expect(BackdropRest.homeFocusQuiet < BadgeBatch.Limits().maxHold)   // badges still come while browsing
}

@Test func resetStartsFreshAndClockGoingBackIsNoBurst() {
    var r = BackdropRest()
    _ = r.moved(at: 0)
    _ = r.moved(at: 1.2)
    r.reset()
    #expect(r.moved(at: 1.3) == 800)
    #expect(r.moved(at: 0.5) == 800)    // clock went back: no burst
    // b5r review L2: reset also clears the skipped-move count.
    r.reset()
    _ = r.moved(at: 2)
    #expect(r.swapped() == 0)
}

@Test func swapCountsTheMovesItSkipped() {
    var r = BackdropRest()
    _ = r.moved(at: 0)
    _ = r.moved(at: 0.4)
    _ = r.moved(at: 0.8)
    // The backdrop swapped after the third move: two moves before it never got a swap.
    #expect(r.swapped() == 2)
    _ = r.moved(at: 3)
    #expect(r.swapped() == 0)
    // b5r review L2: moves that want no swap (card shown already, follow off) are not counted as skipped.
    _ = r.moved(at: 3.4, wantsSwap: false)
    _ = r.moved(at: 3.8)
    #expect(r.swapped() == 0)
}

@Test func homeStopPrefetchesAfterTheRestAndTheCrossfade() {
    // Base rest: backdrop after 800 ms, prefetch after the 600 ms crossfade (1400 ms after the stop).
    #expect(FocusRest.stop(alreadyShown: false, backdropRest: 800)
            == FocusRest.Stop(backdropWait: 800, prefetchWait: 600))
    // A short rest keeps the 1 s prefetch rest in all.
    #expect(FocusRest.stop(alreadyShown: false, backdropRest: 300, fadeMilliseconds: 600)
            == FocusRest.Stop(backdropWait: 300, prefetchWait: 700))
    // Shown already: no swap, the full prefetch rest as before.
    #expect(FocusRest.stop(alreadyShown: true, backdropRest: 1500, fadeMilliseconds: 600)
            == FocusRest.Stop(backdropWait: nil, prefetchWait: 1000))
}

// Preload fix (device test w4: 34 of 59 preloads were for cards left before the swap): the preload starts a fixed
// lead before the swap, `max(250, rest − 250)`, never after the swap. The "last gap + margin" rule is gone.

@Test func preloadStartsALeadBeforeTheSwap() {
    #expect(BackdropRest.preloadMinMilliseconds == 250)
    #expect(BackdropRest.preloadLeadMilliseconds == 250)
    let r = BackdropRest()
    #expect(r.preloadWait(rest: 800) == 550)
    #expect(r.preloadWait(rest: 600) == 350)
    #expect(r.preloadWait(rest: 400) == 250)
    #expect(r.preloadWait(rest: 1500) == 1250)
    #expect(r.preloadWait(rest: 300) == 250)
    // Never more than the rest itself.
    #expect(r.preloadWait(rest: 200) == 200)
}

@Test func preloadLeadIgnoresTheLatestGap() {
    var r = BackdropRest()
    _ = r.moved(at: 0)
    _ = r.moved(at: 1.0)
    let rest = r.moved(at: 1.4)
    // Rhythm rest 1000 + 300; the preload starts 250 ms before it, whatever the latest gap (400 ms).
    #expect(rest == 1300)
    #expect(r.preloadWait(rest: rest) == 1050)

    var s = BackdropRest()
    let single = s.moved(at: 10)
    #expect(single == 800)
    #expect(s.preloadWait(rest: single) == 550)
}

@Test func preloadNeverAfterTheSwap() {
    // Fix round 1: every base of the test switch, every rest from 200 to 1500 ms: the preload never comes after
    // the swap and never earlier than 250 ms (unless the rest itself is shorter).
    for base in BackdropRestTest.options {
        let r = BackdropRest(base: base)
        for rest in stride(from: 200, through: 1500, by: 10) {
            let wait = r.preloadWait(rest: rest)
            #expect(wait <= rest)
            #expect(wait >= min(rest, BackdropRest.preloadMinMilliseconds))
        }
    }
}

// W4 task 3 (4.3): the diagnosis switch picks the base rest for the device A/B (800 / 600 / 400 ms).
@Test func restBaseFollowsTheTestVariant() {
    var r = BackdropRest(base: 400)
    #expect(r.moved(at: 0) == 400)
    #expect(r.moved(at: 0.3) == 600)   // gap 300 + margin 300 is above the 400 base
    var c = BackdropRest(base: 400)
    _ = c.moved(at: 0)
    #expect(c.moved(at: 1.45) == 1500)   // the cap is unchanged
}

@Test func restTestUnknownValuesMeanStandard() {
    #expect(BackdropRestTest.key == "diagnose.hintergrundRuhe")
    #expect(BackdropRestTest.options == [800, 600, 400])
    #expect(BackdropRestTest.base(stored: 0) == 800)
    #expect(BackdropRestTest.base(stored: 500) == 800)
    #expect(BackdropRestTest.base(stored: 600) == 600)
    #expect(BackdropRestTest.base(stored: 400) == 400)
    #expect(BackdropRest(base: 100).base == 800)
    #expect(BackdropRest().base == 800)
    #expect(BackdropRestTest.label(800) == "Standard (800 ms)")
    #expect(BackdropRestTest.label(600) == "600 ms")
    #expect(BackdropRestTest.label(400) == "400 ms")
}
