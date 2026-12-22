import Foundation
import Testing
@testable import PlayerCore

private let t0 = Date(timeIntervalSince1970: 1_000_000)
private func at(_ s: Double) -> Date { t0.addingTimeInterval(s) }

@Test func sleepTimerCountsDownWarnsAndPauses() {
    var t = SleepTimer()
    #expect(t.step(isPlaying: true, isLoading: false, now: t0) == .none)
    t.set(.minutes(15), titleID: "tt1", now: t0)
    #expect(t.remaining(now: at(60)) == 840)
    #expect(t.warningSeconds(now: at(839)) == nil)
    #expect(t.warningSeconds(now: at(840)) == 60)
    #expect(t.warningSeconds(now: at(899.2)) == 1)
    #expect(t.step(isPlaying: true, isLoading: false, now: at(899)) == .none)
    #expect(t.step(isPlaying: true, isLoading: false, now: at(900)) == .pause)
    #expect(t.warningSeconds(now: at(900)) == nil)
}

/// Pressing Play after a break must not be answered with a pause at once; a loading source is paused when it plays.
@Test func sleepTimerDueWhileNotPlaying() {
    var t = SleepTimer()
    t.set(.minutes(15), titleID: "tt1", now: t0)
    #expect(t.step(isPlaying: false, isLoading: false, now: at(950)) == .drop)
    #expect(t.step(isPlaying: false, isLoading: true, now: at(950)) == .none)
}

@Test func sleepTimerExtends() {
    var t = SleepTimer()
    t.set(.minutes(30), titleID: "tt1", now: t0)
    t.extend(now: at(1770))
    #expect(t.remaining(now: at(1770)) == 930)
    #expect(t.warningSeconds(now: at(1770)) == nil)
    var off = SleepTimer()
    off.extend(now: t0)
    #expect(off == SleepTimer())
}

/// Within the last minute no next episode starts by itself (it would be paused after seconds).
@Test func sleepTimerStopsNextEpisode() {
    var t = SleepTimer()
    #expect(!t.stopsNext(titleID: "tt1:1:1", now: t0))
    t.set(.minutes(15), titleID: "tt1:1:1", now: t0)
    #expect(!t.stopsNext(titleID: "tt1:1:1", now: at(800)))
    #expect(t.stopsNext(titleID: "tt1:1:1", now: at(850)))
    #expect(t.stopsNext(titleID: "tt1:1:1", now: at(2000)))
}

@Test func sleepTimerEndOfTitle() {
    var t = SleepTimer()
    t.set(.endOfTitle, titleID: "tt1:1:1", now: t0)
    #expect(t.stopsNext(titleID: "tt1:1:1", now: at(9000)))
    #expect(!t.stopsNext(titleID: "tt1:1:2", now: at(9000)))
    #expect(!t.stopsNext(titleID: nil, now: at(9000)))
    #expect(t.step(isPlaying: true, isLoading: false, now: at(9000)) == .none)
    // The same title again (other source) keeps it, another title drops it.
    t.titleStarted("tt1:1:1", now: at(60))
    #expect(t.choice == .endOfTitle)
    t.titleStarted("tt1:1:2", now: at(60))
    #expect(t == SleepTimer())
    // Minutes run on over several episodes.
    t.set(.minutes(60), titleID: "tt1:1:1", now: t0)
    t.titleStarted("tt1:1:2", now: at(60))
    #expect(t.choice == .minutes(60))
}

@Test func sleepTimerTexts() {
    var t = SleepTimer()
    #expect(SleepTimer.choices == [.off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .minutes(90), .endOfTitle])
    #expect(SleepTimer.name(.minutes(45), isSeries: true) == "45 Minuten")
    #expect(SleepTimer.name(.endOfTitle, isSeries: true) == "Ende der Folge")
    #expect(SleepTimer.name(.endOfTitle, isSeries: false) == "Ende des Films")
    #expect(t.detail(isSeries: true, now: t0) == "Aus")
    t.set(.minutes(30), titleID: "a", now: t0)
    #expect(t.detail(isSeries: true, now: at(1)) == "noch 30 min")
    #expect(t.detail(isSeries: true, now: at(1790)) == "noch 1 min")
    t.set(.endOfTitle, titleID: "a", now: t0)
    #expect(t.detail(isSeries: false, now: t0) == "Ende des Films")
    t.set(.off, titleID: "a", now: t0)
    #expect(t == SleepTimer())
}

@Test func sidePanelShowsTheSleepTimer() {
    let e = SidePanelMenu.entries(SidePanelAvailability(chapterCount: 3, sleepTimer: "Aus"))
    #expect(e.map(\.page) == [.chapters, .sleep, .info])
    #expect(e[1].title == "Schlaf-Timer" && e[1].detail == "Aus")
    #expect(SidePanelMenu.hint(trackStyle: .topBar, pages: [.sleep, .info]) == "▲ Timer · Infos")
}

/// Ran out while no player was open: a title the user starts later must not pause at once. Trailers (nil) too.
@Test func sleepTimerFromBeforeDoesNotPauseALaterTitle() {
    for id in ["tt2", nil] {
        var t = SleepTimer()
        t.set(.minutes(15), titleID: "tt1", now: t0)
        t.titleStarted(id, now: at(899))
        #expect(t.choice == .minutes(15))
        t.titleStarted(id, now: at(5000))
        #expect(t == SleepTimer())
    }
}

/// „Ende der Folge“ is for this evening: the same episode opened the next day plays on normally.
@Test func sleepTimerEndOfTitleIsOverTheNextDay() {
    var t = SleepTimer()
    t.set(.endOfTitle, titleID: "tt1", now: t0)
    t.titleStarted(nil, now: at(60))      // a trailer in between changes nothing
    t.titleStarted("tt1", now: at(3600))
    #expect(t.choice == .endOfTitle)
    t.titleStarted("tt1", now: at(8 * 3600))
    #expect(t == SleepTimer())
}
