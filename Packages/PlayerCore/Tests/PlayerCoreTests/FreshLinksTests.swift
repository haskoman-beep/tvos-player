import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PlayerCore

// Package C (A-1, A-4, NET-04): source lists never come from the URL cache, and a renewed link has a short limit.

private final class CountingClient: HTTPClient, @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [Bool] = []
    var fresh: [Bool] { lock.withLock { calls } }
    func data(_ request: URLRequest, limits: HTTPLimits, fresh: Bool) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { calls.append(fresh) }
        let body = request.url!.path.contains("/stream/") ? #"{"streams":[{"url":"https://cdn.example.com/1.mkv"}]}"#
            : request.url!.path.contains("/catalog/") ? #"{"metas":[]}"# : manifestJSON
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func streamRequestsUseTheUncachedClientOnly() async throws {
    let cached = CountingClient(), uncached = CountingClient()
    let c = AddonClient(http: HTTPClientFetcher(client: cached, uncached: uncached))
    let a = try await c.install(manifestURL: "https://a.example.com/manifest.json")
    _ = try await c.catalog(a, type: "movie", id: "top")
    #expect(cached.fresh == [false, false] && uncached.fresh.isEmpty)
    let s = try await c.streams(a, type: "movie", id: "tt1")
    #expect(s.count == 1)
    #expect(cached.fresh.count == 2 && uncached.fresh == [true])
}

@Test func renewedLinkWaitsForTheProfileLimitButAtMostTenSeconds() {
    #expect(AddonSearch.reresolveLimit(profile: 8) == 8)
    #expect(AddonSearch.reresolveLimit(profile: 15) == 10)
    #expect(AddonSearch.reresolveLimit(profile: 45) == 10)
}
