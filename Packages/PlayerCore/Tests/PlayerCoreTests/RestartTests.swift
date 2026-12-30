import Foundation
import Testing
@testable import PlayerCore

// „Von vorn“ from the long-press menu: the progress saved before the press does not count, what plays after it does
// (a source that fails after 20 minutes must go on there, not at the start again).

private let film = MetaPreview(id: "tt1", type: "movie", name: "Film")
private func book(position: Double, updated: Date) -> ProgressBook {
    var b = ProgressBook()
    b.entries["tt1"] = WatchProgress(id: "tt1", item: film, position: position, duration: 7200, updated: updated)
    return b
}

@Test func restartIgnoresProgressFromBeforeThePress() {
    let press = Date(timeIntervalSince1970: 1_000_000)
    let b = book(position: 1200, updated: press.addingTimeInterval(-60))
    #expect(b.resumePosition(for: "tt1", restartedAt: press) == nil)
    #expect(b.resumePosition(for: "tt1", restartedAt: nil) == 1200)
}

@Test func restartKeepsProgressMadeAfterThePress() {
    let press = Date(timeIntervalSince1970: 1_000_000)
    let b = book(position: 1500, updated: press.addingTimeInterval(1500))
    #expect(b.resumePosition(for: "tt1", restartedAt: press) == 1500)
}

@Test func restartIgnoresAnOldRemoteFraction() {
    let press = Date(timeIntervalSince1970: 1_000_000)
    var b = ProgressBook()
    b.entries["tt1"] = WatchProgress(id: "tt1", item: film, position: 0, duration: 0, updated: press.addingTimeInterval(-60),
                                     remoteFraction: 0.4)
    #expect(b.resumeFraction(for: "tt1", restartedAt: press) == nil)
    #expect(b.resumeFraction(for: "tt1", restartedAt: nil) == 0.4)
}

@Test func continueCardsWithATargetOfferRestartAndOtherSource() {
    #expect(TileMenuAction.menu(watchlistAvailable: true, onWatchlist: false, watched: false, inContinueRow: true, canResume: true)
            == [.restart, .otherSource, .watchlistAdd, .markWatched, .removeFromContinue, .openDetail])
    #expect(!TileMenuAction.menu(watchlistAvailable: true, onWatchlist: false, watched: false, inContinueRow: true, canResume: false)
        .contains(.restart))
    #expect(TileMenuAction.restart.change == nil && TileMenuAction.otherSource.change == nil)
    #expect(!TileMenuAction.restart.removesTile(inContinueRow: true, inWatchlistRow: false))
}
