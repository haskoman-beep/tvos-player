import Foundation
import Testing
@testable import PlayerCore

@Test func titleNamesItsFilmSeries() throws {
    let film = #"{"id":2,"title":"Teil 2","belongs_to_collection":{"id":77,"name":"Teile Filmreihe"}}"#
    let m = try #require(TMDBClient.parseLocalized(Data(film.utf8), lang: "de", region: "DE", series: false))
    #expect(m.filmSeries == FilmSeries(id: 77, name: "Teile Filmreihe"))
    let single = try #require(TMDBClient.parseLocalized(Data(#"{"id":3,"title":"X","belongs_to_collection":null}"#.utf8), lang: "de", region: "DE", series: false))
    #expect(single.filmSeries == nil)
}

/// In order of release, without the title itself and without parts that have no date yet.
@Test func filmSeriesListsTheOtherPartsByRelease() async throws {
    let body = #"{"id":77,"parts":[{"id":3,"title":"Teil 3","release_date":"2026-12-18"},{"id":2,"title":"Teil 2","release_date":"2024-02-27"},{"id":4,"title":"Teil 4","release_date":""},{"id":1,"title":"Teil 1","release_date":"2021-09-15"}]}"#
    let probe = TMDBClient(apiKey: "k", language: "de-DE", http: FakeHTTP(routes: [:]))
    let u = try probe.url("/collection/77")
    let client = TMDBClient(apiKey: "k", language: "de-DE", http: FakeHTTP(routes: [u.absoluteString: body]))
    #expect(try await client.otherParts(of: FilmSeries(id: 77, name: "x"), than: 2).map(\.name) == ["Teil 1", "Teil 3"])
}
