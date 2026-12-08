import Foundation
import Testing
@testable import PlayerCore

// W3 final review F1: an early „Abspielen“ press is kept only while the user still waits for it.

private let t0 = Date(timeIntervalSinceReferenceDate: 1_000)

@Test func pendingPlayRunsWhileFocusStaysAndWithinFiveSeconds() {
    let p = PendingPlay(pressedAt: t0)
    #expect(p.dropReason(now: t0, focusOnPlay: true, sheetOpen: false) == nil)
    #expect(p.shouldRun(now: t0.addingTimeInterval(4.9), focusOnPlay: true, sheetOpen: false))
    #expect(p.shouldRun(now: t0.addingTimeInterval(5), focusOnPlay: true, sheetOpen: false))
}

@Test func pendingPlayExpiresAfterFiveSeconds() {
    let p = PendingPlay(pressedAt: t0)
    #expect(PendingPlay.expiry == 5)
    #expect(p.dropReason(now: t0.addingTimeInterval(5.1), focusOnPlay: true, sheetOpen: false) == .expired)
    #expect(!p.shouldRun(now: t0.addingTimeInterval(60), focusOnPlay: true, sheetOpen: false))
}

@Test func pendingPlayDropsWhenFocusLeavesOrSheetOpens() {
    let p = PendingPlay(pressedAt: t0)
    #expect(p.dropReason(now: t0.addingTimeInterval(1), focusOnPlay: false, sheetOpen: false) == .focusLeft)
    #expect(p.dropReason(now: t0.addingTimeInterval(1), focusOnPlay: true, sheetOpen: true) == .sheetOpened)
    // The sheet outranks the focus (opening it also moves the focus); expiry outranks both.
    #expect(p.dropReason(now: t0.addingTimeInterval(1), focusOnPlay: false, sheetOpen: true) == .sheetOpened)
    #expect(p.dropReason(now: t0.addingTimeInterval(9), focusOnPlay: false, sheetOpen: true) == .expired)
    #expect(!p.shouldRun(now: t0.addingTimeInterval(1), focusOnPlay: false, sheetOpen: false))
}

@Test func pendingPlayClockGoingBackIsNoExpiry() {
    let p = PendingPlay(pressedAt: t0)
    #expect(p.dropReason(now: t0.addingTimeInterval(-3), focusOnPlay: true, sheetOpen: false) == nil)
}

@Test func pendingPlayDropTexts() {
    #expect(PendingPlay.Drop.focusLeft.logText == "Fokus verlassen")
    #expect(PendingPlay.Drop.sheetOpened.logText == "Volltext geöffnet")
    #expect(PendingPlay.Drop.expired.logText == "keine ID nach 5 s")
    #expect(PendingPlay.Drop.noID.logText == "keine IMDb-ID")
    #expect(PendingPlay.Drop.expired.logLine == "Abspielen verworfen – keine ID nach 5 s")
}
