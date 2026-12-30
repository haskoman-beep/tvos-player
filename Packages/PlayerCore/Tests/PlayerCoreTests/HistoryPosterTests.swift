import Foundation
import Testing
@testable import PlayerCore

/// A season marked as seen at once: only one of its entries keeps the poster on disk, whichever the list picks.
@Test func historyKeepsThePosterOfASeasonSeenAtOnce() throws {
    let item = MetaPreview(id: "tt1", type: "series", name: "S", poster: "http://x/p.jpg")
    let at = Date(timeIntervalSince1970: 1_790_000_000)
    for bearer in 1...6 {
        var book = ProgressBook()
        for e in 1...6 {
            var i = item
            if e != bearer { i.poster = nil }
            _ = book.record(id: "tt1:1:\(e)", item: i, season: 1, episode: e, position: 595, duration: 600, now: at)
        }
        #expect(book.history().map(\.item.poster) == ["http://x/p.jpg"])
    }
}
