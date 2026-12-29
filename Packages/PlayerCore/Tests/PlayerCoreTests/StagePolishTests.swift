import Foundation
import Testing
@testable import PlayerCore

// MARK: Way back from the tab bar

@Test func downFromTheBarOnlyReachesTheRowTheFocusLeft() {
    var r = BarReturn<Int>()
    r.focused(row: 3)
    r.bar(entered: true)
    #expect(r.isBlocked(row: 1, order: [1, 2, 3, 4]))
    #expect(r.isBlocked(row: 2, order: [1, 2, 3, 4]))
    #expect(!r.isBlocked(row: 3, order: [1, 2, 3, 4]))
    #expect(!r.isBlocked(row: 4, order: [1, 2, 3, 4]))
    #expect(r.blocksButtons(order: [1, 2, 3, 4]))
}

/// „Up“ reaches the row above and never jumps over it: the first row stays loaded while the second is dropped once it
/// is scrolled out, and tvOS then took the first.
@Test func inThePageOnlyTheRowAboveIsWithinReach() {
    var r = BarReturn<Int>()
    r.focused(row: 3)
    #expect(r.isBlocked(row: 1, order: [1, 2, 3]))
    #expect(!r.isBlocked(row: 2, order: [1, 2, 3]))
    #expect(!r.isBlocked(row: 4, order: [1, 2, 3, 4]))
    #expect(!r.blocksButtons(order: [1, 2, 3]))
    #expect(r.returning == nil)
}

/// The focus leaves the bar onto an invisible filler of a focus section first; no card has it yet.
@Test func theBlockHoldsUntilARowHasTheFocusAgain() {
    var r = BarReturn<Int>()
    r.focused(row: 3)
    r.bar(entered: true)
    #expect(r.returning == nil)
    r.bar(entered: false)
    #expect(r.returning == 3)
    #expect(r.isBlocked(row: 2, order: [1, 2, 3]))
    r.focused(row: 3)
    #expect(r.returning == nil)
    #expect(!r.isBlocked(row: 2, order: [1, 2, 3]))
}

@Test func leavingThePageEndsTheWayBackButKeepsItsRow() {
    var r = BarReturn<Int>()
    r.focused(row: 3)
    r.bar(entered: true)
    r.bar(entered: false)
    r.pageLeft()
    #expect(r.returning == nil)
    #expect(!r.isBlocked(row: 2, order: [1, 2, 3]))
    r.bar(entered: true)
    #expect(r.isBlocked(row: 2, order: [1, 2, 3]))
}

@Test func fromTheButtonsTheWayBackIsTheButtons() {
    var r = BarReturn<Int>()
    r.focused(row: 3)
    r.focusedButtons()
    r.bar(entered: true)
    #expect(!r.isBlocked(row: 1, order: [1, 2, 3]))
    #expect(!r.blocksButtons(order: [1, 2, 3]))
}

@Test func aRowThatIsGoneBlocksNothing() {
    var r = BarReturn<Int>()
    r.focused(row: 3)
    r.bar(entered: true)
    #expect(!r.isBlocked(row: 1, order: [1, 2]))
    #expect(!r.blocksButtons(order: [1, 2]))
}

// MARK: Whole series watched

private let marked = Date(timeIntervalSince1970: 1_700_000_000)   // 14 Nov 2023

private func series() -> MetaPreview { MetaPreview(id: "tt9", type: "series", name: "S") }

@Test func aSeriesMarkedAsWatchedCountsForItsAiredEpisodes() {
    var b = ProgressBook()
    b.markWatched(item: series(), series: true, now: marked)
    #expect(b.isEpisodeWatched(series: "tt9", season: 1, episode: 4, released: "2023-01-01T00:00:00.000Z"))
    #expect(b.isEpisodeWatched(series: "tt9", season: 1, episode: 4, released: nil))
    #expect(!b.isEpisodeWatched(series: "tt9", season: 2, episode: 1, released: "2025-01-01T00:00:00.000Z"))
    #expect(!b.isEpisodeWatched(series: "tt8", season: 1, episode: 4, released: nil))
}

@Test func singleEpisodesStillCountOnTheirOwn() {
    var b = ProgressBook()
    b.record(id: "tt9:1:2", item: series(), season: 1, episode: 2, position: 99, duration: 100, now: marked)
    #expect(b.isEpisodeWatched(series: "tt9", season: 1, episode: 2, released: nil))
    #expect(!b.isEpisodeWatched(series: "tt9", season: 1, episode: 3, released: nil))
}

@Test func theMainButtonOfASeriesSaysWhatItDoes() {
    #expect(StagePage.seriesLabel(season: 1, episode: 8, started: true, watched: false) == "Weiter · S1 F8")
    #expect(StagePage.seriesLabel(season: 1, episode: 1, started: false, watched: false) == "Abspielen · S1 F1")
    #expect(StagePage.seriesLabel(season: 1, episode: 1, started: true, watched: true) == "Von vorn · S1 F1")
}

// MARK: Seasons, studio logos

@Test func moreThanSixSeasonsBecomeAMenu() {
    #expect(!StagePage.seasonsAsMenu(6))
    #expect(StagePage.seasonsAsMenu(7))
}

@Test func aFilledLogoWithInnerDrawingIsLostInOneColour() {
    // A plate, half of it dark and half of it light: one colour leaves only its outline.
    let alpha = [UInt8](repeating: 255, count: 100)
    let mixed = (0..<100).map { UInt8($0 % 2 == 0 ? 20 : 230) }
    #expect(LogoShape.lostInOneColour(alpha: alpha, luminance: mixed, width: 10, height: 10))
    // The same plate in one colour, and letters with gaps: nothing is lost.
    #expect(!LogoShape.lostInOneColour(alpha: alpha, luminance: [UInt8](repeating: 20, count: 100), width: 10, height: 10))
    let letters = (0..<100).map { UInt8($0 % 3 == 0 ? 255 : 0) }
    #expect(!LogoShape.lostInOneColour(alpha: letters, luminance: mixed, width: 10, height: 10))
    #expect(!LogoShape.lostInOneColour(alpha: [], luminance: [], width: 10, height: 10))
}
