import Foundation
import Testing
@testable import PlayerCore

// MARK: Start view of the search page

@Test func searchHistoryKeepsTheNewestFirstWithoutDuplicates() {
    var h = SearchHistory()
    for t in ["Nacht", "Turm", " nacht ", "x", ""] { h.add(t) }
    #expect(h.texts == ["nacht", "Turm"])
}

@Test func searchHistoryIsLimited() {
    var h = SearchHistory()
    for n in 1...9 { h.add("Film \(n)") }
    #expect(h.texts == ["Film 9", "Film 8", "Film 7", "Film 6", "Film 5"])
}

@Test func storedSearchHistoryKeepsItsOrderAndIsChecked() {
    #expect(SearchHistory(["a1", "b2", "A1", "c", "d4"]).texts == ["a1", "b2", "d4"])
}

@Test func trendingAsksForTheWeekAndSkipsPeople() async throws {
    let json = """
    {"results":[{"id":1,"media_type":"movie","title":"Film"},{"id":2,"media_type":"person","name":"Person"},
    {"id":3,"media_type":"tv","name":"Serie"}]}
    """
    let http = TrendingHTTP(body: Data(json.utf8))
    let hits = try await TMDBClient(apiKey: "k", language: "de-DE", http: http).trending()
    #expect(hits.map(\.name) == ["Film", "Serie"])
    #expect(hits.map(\.type) == ["movie", "series"])
    #expect(http.paths.value == ["/3/trending/all/week"])
}

private final class TrendingPaths: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var value: [String] { lock.withLock { list } }
    func add(_ p: String) { lock.withLock { list.append(p) } }
}

private struct TrendingHTTP: HTTPFetching {
    let body: Data
    let paths = TrendingPaths()
    func data(from url: URL) async throws -> Data { paths.add(url.path); return body }
}
