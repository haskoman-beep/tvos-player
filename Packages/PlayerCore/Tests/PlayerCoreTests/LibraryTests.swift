import Foundation
import Testing
@testable import PlayerCore

private func m(_ id: String, _ name: String, _ year: String? = nil, _ rating: String? = nil) -> MetaPreview {
    MetaPreview(id: id, type: "movie", name: name, releaseInfo: year, imdbRating: rating)
}
private let list = [m("1", "Ödland", "2019", "7.1"), m("2", "alien", "1979–", "8,5"), m("3", "Zodiac"), m("4", "Oben", "2019", "8.3")]

@Test func recentKeepsTheOrderOfTheList() {
    #expect(LibrarySort.recent.apply(list).map(\.id) == ["1", "2", "3", "4"])
}

@Test func titlesSortTheGermanWay() {
    #expect(LibrarySort.title.apply(list).map(\.name) == ["alien", "Oben", "Ödland", "Zodiac"])
}

@Test func yearAndRatingPutUnknownOnesLast() {
    // Same year: the order of the list stays.
    #expect(LibrarySort.year.apply(list).map(\.id) == ["1", "4", "2", "3"])
    #expect(LibrarySort.rating.apply(list).map(\.id) == ["2", "4", "1", "3"])
}

@Test func theFirstSortIsNamedAfterItsList() {
    #expect(LibrarySort.recent.title(in: .watchlist) == "Zuletzt gemerkt")
    #expect(LibrarySort.recent.title(in: .history) == "Zuletzt gesehen")
    #expect(LibrarySort.year.title(in: .history) == "Neueste zuerst")
}

@Test func sectionsShowTheirCountOnceKnown() {
    #expect(LibrarySection.watchlist.label(count: 48) == "Merkliste · 48")
    #expect(LibrarySection.watchlist.label(count: nil) == "Merkliste")
    #expect(LibrarySection.history.label(count: 0) == "Verlauf")
}
