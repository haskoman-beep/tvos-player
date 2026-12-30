import Foundation
import Testing
@testable import PlayerCore

// The `ruckler` line says after which kind of focus step frames were missed (up/down between rows or sideways in a
// row) and whether the main thread was busy during them, so one device test tells CPU load from waiting.

private let frame = 1.0 / 64   // binary-exact nominal frame (15.625 ms)

@Test func framePacingTellsRowChangesFromSideSteps() {
    var p = FramePacing(window: 5, keepAlive: 2)
    let first = p.moved(row: "a", at: 0)
    #expect(first)                                        // the first step starts the display link
    _ = p.frame(at: 0, nominal: frame)
    let second = p.moved(row: "a", at: 0.1), third = p.moved(row: "b", at: 0.2)
    #expect(!second && !third)
    let r = p.stop()
    #expect(r == nil)                                     // no frame interval counted
    _ = p.moved(row: "b", at: 1)
    _ = p.frame(at: 1, nominal: frame)
    _ = p.moved(row: "c", at: 1)
    _ = p.moved(row: "c", at: 1)
    _ = p.frame(at: 1 + frame, nominal: frame)
    let s = p.stop()
    #expect(s?.moves.rows == 1)
    #expect(s?.moves.sides == 2)                          // the step that started the window counts too
}

@Test func framePacingAttributesAMissToTheLatestStepOnly() {
    var p = FramePacing(window: 5, keepAlive: 2)
    _ = p.moved(row: "a", at: 0)
    _ = p.frame(at: 0, nominal: frame)
    _ = p.moved(row: "b", at: 0)
    _ = p.frame(at: 0.05, nominal: frame)                 // after the row change
    _ = p.moved(row: "b", at: 0.05)
    _ = p.frame(at: 0.10, nominal: frame)                 // after the side step, though the row change is close
    var t = 0.10
    for _ in 0..<64 { t += frame; _ = p.frame(at: t, nominal: frame) }
    _ = p.frame(at: t + 0.05, nominal: frame)             // a second later: at rest
    let r = p.stop()
    #expect(r?.missed == 3)
    #expect(r?.moves.missedAfterRow == 1)
    #expect(r?.moves.missedAfterSide == 1)
    #expect(r?.moves.missedAtRest == 1)
}

@Test func framePacingTellsBusyMissesFromWaiting() {
    var p = FramePacing(window: 5, keepAlive: 2)
    _ = p.activity(at: 0)
    _ = p.frame(at: 0, nominal: frame, mainBusy: 10)
    _ = p.frame(at: 0.05, nominal: frame, mainBusy: 10.04)     // 40 ms of work in a 50 ms frame
    _ = p.frame(at: 0.10, nominal: frame, mainBusy: 10.042)    // 2 ms of work: waited for something else
    let r = p.stop()
    #expect(r?.missed == 2)
    #expect(r?.missedBusy == 1)
    #expect(r?.mainPercent == 42)
}

@Test func framePacingWithoutThreadTimesReportsNoLoad() {
    var p = FramePacing(window: 5, keepAlive: 2)
    _ = p.activity(at: 0)
    _ = p.frame(at: 0, nominal: frame)
    _ = p.frame(at: 0.05, nominal: frame)
    let r = p.stop()
    #expect(r?.mainPercent == nil)
    #expect(r.map { FramePacing.text($0) }?.contains("Haupt-Thread") == false)
}

@Test func framePacingLoadIgnoresAPause() {
    var p = FramePacing(window: 5, keepAlive: 10)
    _ = p.activity(at: 0)
    _ = p.frame(at: 0, nominal: frame, mainBusy: 0)
    _ = p.frame(at: 3, nominal: frame, mainBusy: 2)            // over `pauseGap`: not counted
    _ = p.frame(at: 3 + frame, nominal: frame, mainBusy: 2)
    let r = p.stop()
    #expect(r?.mainPercent == 0)
}

@Test func framePacingTextNamesStepsAndLoad() {
    var r = FramePacing.Report(frames: 296, missed: 4, dropped: 5, longestMs: 48, hz: 60, tenths: 50, note: nil)
    r.moves = FramePacing.MoveTally(rows: 6, sides: 3, missedAfterRow: 2, missedAfterSide: 1, missedAtRest: 1)
    r.mainPercent = 34
    r.missedBusy = 3
    #expect(FramePacing.text(r, tag: "ruhe 800")
            == "Startseite 5,0 s: 296 Bilder (60 Hz) · 4 verpasst · ≈5 Bilder fehlen · längstes 48 ms"
            + " · Schritte: Reihe 6, seitlich 3 · verpasst nach: Reihe 2, seitlich 1, Ruhe 1"
            + " · Haupt-Thread 34 %, unter Last verpasst 3 · ruhe 800")
}

/// The detail page knows both cards of a step; the row remembered from the home page must not turn its first side step into a row change.
@Test func framePacingCountsStepsOfAPageThatKnowsBothCards() {
    var p = FramePacing()
    _ = p.moved(row: "Startseite", at: 0)
    _ = p.stop()
    let started = p.stepped(changedRow: false, at: 10)
    #expect(started)
    _ = p.frame(at: 10, nominal: 1.0 / 60)
    _ = p.frame(at: 10.1, nominal: 1.0 / 60)
    _ = p.stepped(changedRow: true, at: 10.2)
    _ = p.frame(at: 10.3, nominal: 1.0 / 60)
    let r = p.stop()
    #expect(r?.moves == FramePacing.MoveTally(rows: 1, sides: 1, missedAfterRow: 1, missedAfterSide: 1, missedAtRest: 0))
}
