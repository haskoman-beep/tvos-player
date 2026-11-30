import Foundation
import Synchronization
import Testing
@testable import PlayerCore

/// Reference: the old implementation verbatim (three formatters, same options, same fallback order), private to one
/// test and used from one thread only, so it is race free.
private final class OldISODate {
    private func make(_ o: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
        let f = ISO8601DateFormatter(); f.formatOptions = o; return f
    }
    private lazy var fractional = make([.withInternetDateTime, .withFractionalSeconds])
    private lazy var internet = make([.withInternetDateTime])
    private lazy var fullDate = make([.withFullDate])

    func dateTime(_ s: String) -> Date? { fractional.date(from: s) ?? internet.date(from: s) }
    func parse(_ s: String) -> Date? { dateTime(s) ?? fullDate.date(from: String(s.prefix(10))) }
}

/// Every input form the old code saw: API and fixture forms (date-only, `Z` with and without fractions, offsets),
/// fractional digits 1–9, leap days, invalid dates and times, odd separators, trailing text and garbage.
private func generatedInputs() -> [String] {
    var rng: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next(_ n: Int) -> Int { rng = rng &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407; return Int((rng >> 33) % UInt64(n)) }
    func pad(_ v: Int, _ w: Int) -> String { let s = String(v); return String(repeating: "0", count: max(0, w - s.count)) + s }
    let years = [1999, 2023, 2024, 2100]
    let dates = [(2, 28), (2, 29), (2, 30), (12, 31), (1, 1), (13, 1), (0, 10), (4, 31), (6, 15), (11, 0), (1, 32)]
    let zones = ["Z", "z", "+00:00", "+02:00", "-05:30", "+14:00", "-12:00", "+0200", "+02", "", " Z", "+25:00"]
    let times = [(0, 0, 0), (23, 59, 59), (12, 30, 45), (24, 0, 0), (23, 59, 60), (25, 0, 0), (7, 61, 0)]
    var out: [String] = [
        "", " ", "kaputt", "null", "2024", "2024-01", "2024-1-2", "20240102", "2024-01-02", "2024-01-02 ",
        " 2024-01-02", "2024-01-02T", "2024-01-02T03:04", "2024-01-02T03:04Z", "2024-01-02T03:04:05",
        "2024-01-02 03:04:05Z", "2024-01-02t03:04:05Z", "2024-01-02T03:04:05.Z", "2024-01-02T03:04:05,123Z",
        "2024-01-02T03:04:05.123", "2024-01-02T03:04:05.1234567890Z", "2024-01-02T03:04:05ZZ",
        "2024-01-02T03:04:05Z trailing", "2024-01-02trailing", "2024-01-02T25:61:61Z", "2024-02-29garbage",
        "-2024-01-02", "+2024-01-02", "02.01.2024", "2024/01/02", "２０２４-01-02",
    ]
    for y in years {
        for (m, d) in dates {
            let day = "\(pad(y, 4))-\(pad(m, 2))-\(pad(d, 2))"
            out.append(day)
            for (h, mi, se) in times {
                let base = "\(day)T\(pad(h, 2)):\(pad(mi, 2)):\(pad(se, 2))"
                for z in zones {
                    out.append(base + z)
                    let digits = next(9) + 1
                    out.append(base + "." + (0..<digits).map { _ in String(next(10)) }.joined() + z)
                }
            }
        }
    }
    // Fractional digits 1–9 for every zone on a leap day, and random valid stamps.
    for z in zones { for digits in 1...9 { out.append("2024-02-29T23:59:59." + String(repeating: "9", count: digits) + z) } }
    for _ in 0..<400 {
        let base = "\(pad(1970 + next(130), 4))-\(pad(next(12) + 1, 2))-\(pad(next(31) + 1, 2))T"
            + "\(pad(next(24), 2)):\(pad(next(60), 2)):\(pad(next(60), 2))"
        let frac = next(3) == 0 ? "" : "." + (0..<(next(9) + 1)).map { _ in String(next(10)) }.joined()
        out.append(base + frac + zones[next(zones.count)])
    }
    return out
}

/// Pins behaviour: the shared, locked formatters give exactly what the old code gave for every generated input.
@Test func isoDateMatchesOldImplementationOnGeneratedInputs() {
    let inputs = generatedInputs(), old = OldISODate()
    #expect(inputs.count > 3_000)
    var parsed = 0, dateOnly = 0, rejected = 0
    for s in inputs {
        let want = old.parse(s), wantTime = old.dateTime(s)
        #expect(ISODate.parse(s) == want, "parse(\(s))")
        #expect(ISODate.dateTime(s) == wantTime, "dateTime(\(s))")
        if want == nil { rejected += 1 } else if wantTime == nil { dateOnly += 1 } else { parsed += 1 }
    }
    // The table covers all three outcomes, not just one.
    #expect(parsed > 500 && dateOnly > 50 && rejected > 50, "\(parsed) \(dateOnly) \(rejected)")
}

/// A few exact values, independent of the reference formatters.
@Test func isoDateExactValues() {
    #expect(ISODate.dateTime("2024-01-02T03:04:05Z") == Date(timeIntervalSince1970: 1_704_164_645))
    #expect(ISODate.dateTime("2024-01-02T05:04:05+02:00") == Date(timeIntervalSince1970: 1_704_164_645))
    #expect(ISODate.dateTime("2024-01-02T03:04:05.5Z") == Date(timeIntervalSince1970: 1_704_164_645.5))
    #expect(ISODate.dateTime("2024-01-02") == nil)
    #expect(ISODate.parse("2024-02-29") == Date(timeIntervalSince1970: 1_709_164_800))
    #expect(ISODate.parse("2024-01-02T03:04:05") == Date(timeIntervalSince1970: 1_704_153_600))   // no zone: day only
    #expect(ISODate.parse("") == nil)
}

/// Many threads calling at once with mixed inputs, the first ISODate use included (no warm-up on one thread).
/// With the old shared, unlocked formatters this crashed on Linux (bad pointer dereference in
/// CFDateFormatterGetAbsoluteTimeFromString, signal 11) or aborted.
@Test func isoDateParseIsSafeFromManyThreads() {
    let inputs = [
        "2024-01-02T03:04:05.123Z", "2024-01-02T03:04:05Z", "2024-01-02", "kaputt",
        "2024-02-29T23:59:59.999999+02:00", "2023-02-29", "2024-01-02T03:04:05", "",
    ]
    let old = OldISODate()
    let expected = inputs.map(old.parse), expectedTime = inputs.map(old.dateTime)
    let mismatches = Mutex(0)
    DispatchQueue.concurrentPerform(iterations: 16) { t in
        var bad = 0
        for i in 0..<400 {
            let k = (i + t) % inputs.count
            if i % 3 == 0 {
                if ISODate.dateTime(inputs[k]) != expectedTime[k] { bad += 1 }
            } else if ISODate.parse(inputs[k]) != expected[k] { bad += 1 }
        }
        mismatches.withLock { $0 += bad }
    }
    #expect(mismatches.withLock { $0 } == 0)
}
