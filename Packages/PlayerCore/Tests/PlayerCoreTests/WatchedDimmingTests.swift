import Foundation
import Testing
@testable import PlayerCore

// „Gesehene Titel“: dimmed cards in the suggestion rows, with a switch under Aussehen.

@Test func watchedCardsAreDimmedUntilSwitchedOff() throws {
    var p = Profile(name: "A")
    #expect(p.detailExtras.dimsWatched)
    p.setLook("watchedCards", to: "normal")
    #expect(!p.detailExtras.dimsWatched && p.isLookOverridden("watchedCards"))
    let back = try JSONDecoder().decode(Profile.self, from: JSONEncoder().encode(p))
    #expect(!back.detailExtras.dimsWatched)
    p.setLook("watchedCards", to: nil)
    #expect(p.detailExtras.dimsWatched)
}

@Test func theSwitchStandsWithTheCards() {
    #expect(LookOptionCatalog.isExtra("watchedCards"))
    #expect(AppearancePage.page(of: "watchedCards") == .home)
}

@Test func onlySuggestionRowsDim() {
    #expect(WatchedDimming.applies(to: .list(.addon("a", "b"))))
    #expect(!WatchedDimming.applies(to: .list(.continueWatching)))
    #expect(!WatchedDimming.applies(to: .list(.watchlist)))
    #expect(!WatchedDimming.applies(to: .list(.upcoming)))
}

private extension CatalogSource {
    static func addon(_ a: String, _ c: String) -> CatalogSource {
        CatalogSource(id: a + c, title: "T", kind: .addon(addonId: a, catalogId: c, type: "movie"), mediaType: .movie)
    }
}
