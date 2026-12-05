import Foundation
import Testing
@testable import PlayerCore

// Wave 0 T3 (IMG-06): network time per picture host, one `bilder` line per host and 30 s window. Every addon may bring
// its own picture host, so the lines are capped (`maxHostLines`, the rest summed as `andere`), and a host with one
// sample or local answers only must still give a sensible line.

@Suite struct ImageHostTallyTests {

    /// 14 downloads: median (rank 7) 182 ms, p95 (rank 14) 640 ms, 13 of 14 reused (93 %), 12 × h2 and 2 × h3,
    /// 1.4 MB together, plus 3 URLCache answers.
    private static func exampleTally(host: String = "image.tmdb.org") -> ImageHostTally {
        var t = ImageHostTally()
        let ms = [90, 640, 120, 182, 150, 300, 160, 175, 200, 182, 400, 130, 250, 500]
        let total = 1_468_006   // 1.4 MB (2^20) after rounding
        for (i, v) in ms.enumerated() {
            let bytes = i == 0 ? total - 13 * 100_000 : 100_000
            t.network(host: host, ms: v, bytes: bytes, reused: i != 0, proto: i < 2 ? "h3" : "h2")
        }
        for _ in 0..<3 { t.local(host: host) }
        return t
    }

    @Test func hostLineFormat() {
        let t = Self.exampleTally()
        #expect(!t.isEmpty)
        #expect(t.lines() == [
            "Netz image.tmdb.org 14 · Median 182 ms · p95 640 ms · wiederverwendet 93 % · h2 12 · h3 2 · 1,4 MB · lokal 3",
        ])
    }

    @Test func singleSample() {
        var t = ImageHostTally()
        t.network(host: "example.org", ms: 77, bytes: 52_429, reused: false, proto: "http/1.1")
        #expect(t.lines() == [
            "Netz example.org 1 · Median 77 ms · p95 77 ms · wiederverwendet 0 % · h1 1 · 0,1 MB",
        ])
    }

    @Test func protocolLabelsInFixedOrder() {
        var t = ImageHostTally()
        t.network(host: "example.org", ms: 10, bytes: 0, reused: true, proto: nil)
        t.network(host: "example.org", ms: 10, bytes: 0, reused: true, proto: "h3")
        t.network(host: "example.org", ms: 10, bytes: 0, reused: true, proto: "spdy/3")
        t.network(host: "example.org", ms: 10, bytes: 0, reused: true, proto: "http/1.1")
        #expect(t.lines() == [
            "Netz example.org 4 · Median 10 ms · p95 10 ms · wiederverwendet 100 % · h1 1 · h3 1 · ? 2 · 0,0 MB",
        ])
    }

    @Test func localOnly() {
        var t = ImageHostTally()
        for _ in 0..<3 { t.local(host: "example.org") }
        #expect(!t.isEmpty)
        #expect(t.lines() == ["Netz example.org 0 · lokal 3"])
    }

    @Test func emptyHostIsUnknown() {
        var t = ImageHostTally()
        t.local(host: "")
        #expect(t.lines() == ["Netz unbekannt 0 · lokal 1"])
    }

    @Test func capsHosts() {
        var t = ImageHostTally()
        // host1 gets 8 downloads, host2 7, … host8 1; the two smallest (host7: 2, host8: 1) are summed.
        for h in 1...8 {
            for _ in 0..<(9 - h) {
                t.network(host: "h\(h).example.org", ms: 100 * h, bytes: 0, reused: true, proto: "h2")
            }
        }
        let lines = t.lines()
        #expect(lines.count == ImageHostTally.maxHostLines + 1)
        #expect(lines.first == "Netz h1.example.org 8 · Median 100 ms · p95 100 ms · wiederverwendet 100 % · h2 8 · 0,0 MB")
        #expect(lines[5].hasPrefix("Netz h6.example.org 3 "))
        // andere: host7 (2 × 700 ms) and host8 (1 × 800 ms): sorted 700, 700, 800 → median 700, p95 800.
        #expect(lines.last == "Netz andere 3 · Median 700 ms · p95 800 ms · wiederverwendet 100 % · h2 3 · 0,0 MB")
    }

    @Test func hostOrderCountsNetworkFirstThenName() {
        var t = ImageHostTally()
        for _ in 0..<5 { t.local(host: "b.example.org") }
        t.network(host: "c.example.org", ms: 1, bytes: 0, reused: false, proto: "h2")
        t.network(host: "a.example.org", ms: 1, bytes: 0, reused: false, proto: "h2")
        #expect(t.lines().map { $0.split(separator: " ")[1] } == ["a.example.org", "c.example.org", "b.example.org"])
    }

    @Test func samplesBeyondCapCountButDoNotRank() {
        var t = ImageHostTally()
        for _ in 0..<ImageHostTally.maxSamplesPerHost {
            t.network(host: "example.org", ms: 50, bytes: 1_048_576, reused: true, proto: "h2")
        }
        for _ in 0..<10 { t.network(host: "example.org", ms: 9_999, bytes: 1_048_576, reused: true, proto: "h2") }
        let n = ImageHostTally.maxSamplesPerHost + 10
        #expect(t.lines() == [
            "Netz example.org \(n) · Median 50 ms · p95 50 ms · wiederverwendet 100 % · h2 \(n) · \(n),0 MB",
        ])
    }

    @Test func emptyTallyHasNoLines() {
        let t = ImageHostTally()
        #expect(t.isEmpty)
        #expect(t.lines().isEmpty)
    }

    @Test func survivesRedaction() {
        var lines = Self.exampleTally().lines() + Self.exampleTally(host: "example.invalid").lines()
        var t = ImageHostTally()
        t.local(host: "")
        t.network(host: "example.invalid", ms: 5, bytes: 10, reused: false, proto: "http/1.1")
        lines += t.lines()
        #expect(lines.count == 4)
        for line in lines { #expect(LogRedact.text(line) == line) }
    }
}
