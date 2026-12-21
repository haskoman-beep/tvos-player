import Foundation
import Testing
@testable import PlayerCore

// MARK: Reload after an error

@Test func seekGoalStaysOpenUntilPlaybackArrives() {
    var g = SeekGoal()
    g.issued(3600)
    g.playing(at: 610)   // one tick at the old place
    #expect(g.target == 3600)
    g.playing(at: 3596)  // key frame a little earlier
    #expect(g.target == nil)
}

@Test func seekGoalGivesUpWhenPlaybackStaysElsewhere() {
    var g = SeekGoal()
    g.issued(3600)
    for i in 0..<5 { g.playing(at: 610 + Double(i)) }
    #expect(g.target == nil)
    g.issued(100); g.issued(200)
    #expect(g.target == 200)
}

/// A failed reload empties the engine: position and tracks read from it then are worthless.
@Test func reloadMemoryKeepsTheChoiceUntilAReloadWorked() {
    var m = ReloadMemory<String>()
    let first = m.begin(current: "deu, UT 5", openSeek: false)
    let second = m.begin(current: "leer", openSeek: false)
    m.loaded(); m.restored()
    let later = m.begin(current: "eng", openSeek: false)
    #expect(first == ("deu, UT 5", true) && second == ("deu, UT 5", false) && later == ("eng", true))
}

@Test func reloadWithAnOpenSeekDoesNotUseTheEnginePosition() {
    var m = ReloadMemory<Int>()
    let r = m.begin(current: 1, openSeek: true)
    #expect(r == (1, false))
}

/// The load worked, but the tracks were not chosen again yet (audio reload, subtitle addons) when it failed again.
@Test func reloadMemoryKeepsTheChoiceUntilTheTracksAreBack() {
    var m = ReloadMemory<String>()
    _ = m.begin(current: "deu", openSeek: false)
    m.restored()                     // engine still empty: nothing is back
    m.loaded()
    let again = m.begin(current: "eng", openSeek: false)
    m.loaded(); m.userChose()
    let own = m.begin(current: "fra", openSeek: false)
    #expect(again == ("deu", true) && own == ("fra", true))
}

// MARK: Leaving after Dolby Vision (log 19 Dec 2026: the flag was stuck before the stop)

private func step(_ e: inout ModeSwitchExit, _ switching: Bool, _ now: Double) -> ModeSwitchExit.Step { e.observe(switching: switching, now: now) }

@Test func exitFollowsTheNotificationsWhenTheFlagIsStuck() {
    var e = ModeSwitchExit(stoppedAt: 0, flagStuck: true)
    e.noteStart()
    let running = step(&e, true, 2.8)
    e.noteEnd()
    let ended = step(&e, true, 2.9), settled = step(&e, true, 3.3)
    #expect(running == .wait && ended == .wait && settled == .close(reason: "Moduswechsel fertig"))
}

@Test func exitWithAStuckFlagAndNoMessageWaitsForOneSwitchOnly() {
    var e = ModeSwitchExit(stoppedAt: 0, flagStuck: true)
    let early = step(&e, true, 2.9), late = step(&e, true, ModeSwitchExit.stuckWait)
    #expect(early == .wait && late == .close(reason: "Kennzeichen hängt, kein Wechsel gemeldet"))
}

@Test func exitWaitsForAnAnnouncedSwitchUpToTheLimit() {
    var e = ModeSwitchExit(stoppedAt: 0, flagStuck: true)
    e.noteStart()
    let a = step(&e, true, 5.9), b = step(&e, true, 6)
    #expect(a == .wait && b == .close(reason: "Zeitgrenze 6 s"))
}

@Test func exitWaitsAgainWhenASecondSwitchStarts() {
    var e = ModeSwitchExit(stoppedAt: 0, flagStuck: true)
    e.noteStart(); e.noteEnd()          // the switch of the start ends only now
    let a = step(&e, true, 0.5)
    e.noteStart()                       // back to the menu's mode
    let b = step(&e, true, 1.5)
    e.noteEnd()
    _ = step(&e, false, 3)
    let c = step(&e, false, 3.4)
    #expect(a == .wait && b == .wait && c == .close(reason: "Moduswechsel fertig"))
}

@Test func exitTrustsAStuckFlagOnceItClears() {
    var e = ModeSwitchExit(stoppedAt: 0, flagStuck: true)
    _ = step(&e, true, 1)
    _ = step(&e, false, 1.1)
    let r = step(&e, false, 1.5)
    #expect(r == .close(reason: "kein neuer Moduswechsel"))
}

/// The stop itself clears the stuck flag; the way back starts up to a second later.
@Test func exitDoesNotTakeTheClearedFlagForTheWayBack() {
    var e = ModeSwitchExit(stoppedAt: 0, flagStuck: true)
    let a = step(&e, false, 0), b = step(&e, false, 0.4)
    let c = step(&e, true, 0.8), d = step(&e, true, 3.3)
    _ = step(&e, false, 3.4)
    let f = step(&e, false, 3.8)
    #expect(a == .wait && b == .wait && c == .wait && d == .wait && f == .close(reason: "Moduswechsel fertig"))
}

@Test func exitDoesNotTakeALateEndOfTheStartForTheWayBack() {
    var e = ModeSwitchExit(stoppedAt: 0, flagStuck: true)
    e.noteEnd()
    let a = step(&e, true, 0.1), b = step(&e, true, 0.5)
    e.noteStart()
    let c = step(&e, true, 0.8)
    e.noteEnd()
    _ = step(&e, true, 3.4)
    let d = step(&e, true, 3.8)
    #expect(a == .wait && b == .wait && c == .wait && d == .close(reason: "Moduswechsel fertig"))
}

@Test func exitTakesTheFlagForTheEndWhenTheMessageIsMissing() {
    var e = ModeSwitchExit(stoppedAt: 0)
    e.noteStart()
    let a = step(&e, false, 0.1)   // announced, flag follows
    _ = step(&e, true, 0.3)
    _ = step(&e, false, 2.9)
    let b = step(&e, false, 3.3)
    #expect(a == .wait && b == .close(reason: "Moduswechsel fertig"))
}

// MARK: Film credits from chapters

@Test func longFilmCreditsCountOnlyLateAndByAClearName() {
    func kinds(_ name: String, at start: Double, length: Double, of total: Double = 7200, film: Bool = true) -> [SkipSegment.Kind] {
        SkipSegments.fromChapters([ChapterMark(name: name, start: start, duration: length)], duration: total, isMovie: film).map(\.kind)
    }
    #expect(kinds("End Credits", at: 6600, length: 600) == [.credits] && kinds("Abspann", at: 6700, length: 500) == [.credits])
    #expect(kinds("Ending", at: 6600, length: 600).isEmpty)           // may be the last chapter of the story
    #expect(kinds("Credits", at: 600, length: 600).isEmpty && kinds("Credits", at: 5000, length: 1500).isEmpty)
    #expect(kinds("Credits", at: 6600, length: 600, of: 0).isEmpty)
    #expect(kinds("Intro", at: 6600, length: 600).isEmpty)
    #expect(kinds("Credits", at: 1674, length: 1026, of: 2700, film: false).isEmpty)   // an episode: autoplay would skip the rest
}

/// The source failed for good after a jump: the engine is empty (0 of 0), so nothing was saved and the film began
/// at 0:00 the next time (found in the simulator, 21 December).
@Test func progressAfterAFailedReloadIsTheOpenJumpOrTheLastPlace() {
    #expect(ProgressPoint.toSave(engine: .init(620, of: 0), openSeek: 620, last: .init(40, of: 1800)) == .init(620, of: 1800))
    #expect(ProgressPoint.toSave(engine: .init(0, of: 0), openSeek: nil, last: .init(261, of: 1800)) == .init(261, of: 1800))
    #expect(ProgressPoint.toSave(engine: .init(0, of: 0), openSeek: 620, last: nil) == nil)   // never played
    // The engine still has the film, but the jump has not arrived.
    #expect(ProgressPoint.toSave(engine: .init(152, of: 1800), openSeek: 732, last: nil) == .init(732, of: 1800))
}

@Test func progressComesFromTheEngineWhileItHasTheFilm() {
    #expect(ProgressPoint.toSave(engine: .init(300, of: 1800), openSeek: nil, last: .init(290, of: 1800)) == .init(300, of: 1800))
    #expect(ProgressPoint.toSave(engine: .init(0, of: 1800), openSeek: nil, last: nil) == nil)   // not started yet
}

/// A jump close to the end that never arrived must not mark the film as watched.
@Test func aJumpThatNeverArrivedDoesNotFinishTheFilm() {
    #expect(ProgressPoint.toSave(engine: .init(0, of: 0), openSeek: 1700, last: .init(261, of: 1800)) == .init(261, of: 1800))
}

/// "Next episode" in the credits reports the episode as watched and stops the engine; the view disappears after that.
/// Saving the last place then would open the episode again (90 % is under the 92 % rule).
@Test func afterAnExitTheLastPlaceDoesNotReplaceWhatWasSaved() {
    #expect(ProgressPoint.toSave(engine: .init(0, of: 0), openSeek: nil, last: .init(2420, of: 2700), leaving: true) == nil)
    #expect(ProgressPoint.toSave(engine: .init(0, of: 0), openSeek: 620, last: .init(40, of: 1800), leaving: true) == nil)
    #expect(ProgressPoint.toSave(engine: .init(300, of: 1800), openSeek: nil, last: nil, leaving: true) == .init(300, of: 1800))
}
