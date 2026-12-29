import Foundation
import Testing
@testable import PlayerCore

private let resume = HomeRow(content: .list(.continueWatching))
private let marked = HomeRow(content: .list(.watchlist))
private let new = HomeRow(content: .list(CatalogSource(id: "n", title: "Neu", kind: .tmdbList(id: "1"), mediaType: .movie)))
private let studios = HomeRow(content: .collection(id: "s"))
private func ids(_ rows: [HomeRow]) -> [UUID] { rows.map(\.id) }

// MARK: order

@Test func continueWatchingAndWatchlistLeadTheHomePage() {
    let l = HomeLayout(rows: [studios, marked, new, resume])
    #expect(ids(l.rowsBelowHero(Appearance(heroEnabled: false))) == ids([resume, marked, studios, new]))
}

/// The watchlist moving up must not turn into the title pictures of the page.
@Test func watchlistFeedsTheHeroOnlyWithoutAnotherList() {
    #expect(HomeLayout(rows: [resume, marked, new]).heroSource(Appearance())?.id == new.id)
    #expect(HomeLayout(rows: [resume, marked, studios]).heroSource(Appearance())?.id == marked.id)
}

@Test func managerShowsAndKeepsTheSameOrder() {
    var m = HomeManager(layout: HomeLayout(rows: [studios, new, marked, resume]))
    #expect(ids(m.rows) == ids([resume, marked, studios, new]))
    let top = m.moveToTop(new.id).event
    #expect(top == .moved(new, RowMove(from: 3, to: 2)))
    #expect(ids(m.rows) == ids([resume, marked, new, studios]))
    let fixed = [m.moveToBottom(resume.id).event, m.move(marked.id, toPosition: 4).event]
    #expect(fixed == [nil, nil])
    let steps = [m.beginMove(new.id), m.step(up: true), m.step(up: false)]
    #expect(steps == [true, false, true])
    let dropped = m.endMove().event
    #expect(dropped == .moved(new, RowMove(from: 2, to: 3)))
}

@Test func onlyFreeRowsOfferTheWayUp() {
    let l = HomeLayout(rows: [resume, marked, studios, new])
    #expect(!l.canMoveUp(resume.id) && !l.canMoveUp(marked.id) && !l.canMoveUp(studios.id))
    #expect(l.canMoveUp(new.id))
}

@Test func theFocusedRowIsKnownOnlyWhileThePageHasTheFocus() {
    var r = BarReturn<Int>()
    #expect(r.focusedRow == nil)
    r.focused(row: 3)
    #expect(r.focusedRow == 3)
    r.bar(entered: true)
    #expect(r.focusedRow == nil)
}

// MARK: empty rows

@Test func listsKnownToBeEmptyAreLeftOut() {
    #expect(ids(HomeLayout.filled([resume, marked, studios, new], empty: ["builtin.watchlist"])) == ids([resume, studios, new]))
    #expect(ids(HomeLayout.filled([marked], empty: ["builtin.watchlist"])) == ids([marked]))   // never an empty page
}

@Test func focusOfARowThatLeftGoesToTheNextOne() {
    #expect(HomeLayout.neighbour(of: 2, old: [1, 2, 3], new: [1, 3]) == 3)
    #expect(HomeLayout.neighbour(of: 3, old: [1, 2, 3], new: [1, 2]) == 2)
    #expect(HomeLayout.neighbour(of: 1, old: [1, 2], new: [1, 2]) == nil)
}

// MARK: titles once

private func film(_ n: Int, id: String? = nil, year: String = "2024") -> MetaPreview {
    MetaPreview(id: id ?? "tt\(n)", type: "movie", name: "Film \(n)", releaseInfo: year)
}

@Test func aTitleStaysInTheTopmostRowOnly() {
    let below = (1...9).map { film($0) }
    #expect(RowItems.once(below, above: [film(2), film(5)]).map(\.id) == ["tt1", "tt3", "tt4", "tt6", "tt7", "tt8", "tt9"])
}

/// Addons use IMDb numbers, TMDB lists their own.
@Test func theSameFilmIsKnownAcrossServicesByNameAndYear() {
    let below = (1...8).map { film($0) }
    #expect(!RowItems.once(below, above: [film(3, id: "tmdb:3")]).contains { $0.id == "tt3" })
    #expect(RowItems.once(below, above: [film(3, id: "tmdb:3", year: "1984")]).count == 8)
}

/// A row never shrinks to a stub: the first repeated titles stay, in their place.
@Test func aRowKeepsSixCards() {
    let below = (1...8).map { film($0) }
    #expect(RowItems.once(below, above: (1...7).map { film($0) }).map(\.id) == ["tt1", "tt2", "tt3", "tt4", "tt5", "tt8"])
    #expect(RowItems.once(Array(below.prefix(3)), above: below).count == 3)
}

/// The card the user stands on or comes back to does not vanish under them.
@Test func theCardLeftLastStays() {
    let below = (1...9).map { film($0) }
    #expect(RowItems.once(below, above: [film(2), film(5)], keeping: film(5).rowKey).map(\.id)
            == ["tt1", "tt3", "tt4", "tt5", "tt6", "tt7", "tt8", "tt9"])
}

@Test func onlyListsAboveCountAndRankedRowsStayWhole() {
    let top = HomeRow(content: new.content, style: .top10)
    let last = HomeRow(content: .list(.upcoming))
    let rows = [resume, studios, top, last]
    #expect(RowItems.sourcesAbove(last.id, rows: rows).map(\.source.id) == ["builtin.continue", "n"])
    #expect(RowItems.sourcesAbove(last.id, rows: rows).map(\.shown) == [nil, 10])
    #expect(RowItems.sourcesAbove(top.id, rows: rows).isEmpty)
    #expect(RowItems.sourcesAbove(resume.id, rows: rows).isEmpty)
}

// MARK: row frames when the first row changes

private func span(_ y: Double) -> HomeRowSpan { HomeRowSpan(minY: y, maxY: y + 100) }

/// The row moving up exists twice for a moment: its old copy in the list reports last and must not win.
@Test func theRowMovingToTheTopKeepsTheFrameOfItsNewPlace() {
    var f = HomeRowPlaces<Int>()
    f.ordered([1, 2, 3])
    f.report(1, span(0), from: .head); f.report(2, span(100), from: .list)
    f.report(2, span(0), from: .head)
    f.report(2, span(150), from: .list)
    #expect(f.span(2) == span(150))   // still second
    f.ordered([2, 3])
    #expect(f.span(2) == span(0))
    f.report(2, span(170), from: .list)
    #expect(f.span(2) == span(0))
}

@Test func theRowMovingDownTakesTheFrameOfTheList() {
    var f = HomeRowPlaces<Int>()
    f.ordered([2, 3])
    f.report(2, span(0), from: .head)
    f.report(2, span(100), from: .list); f.report(1, span(0), from: .head)
    f.ordered([1, 2, 3])
    #expect(f.span(1) == span(0) && f.span(2) == span(100))
}

@Test func aPageWithOneListKnowsNoHead() {
    var f = HomeRowPlaces<Int>()
    f.ordered([1, 2])
    f.report(1, span(0), from: .head)
    f.report(1, span(40), from: .whole)
    #expect(f.span(1) == span(40))
}
