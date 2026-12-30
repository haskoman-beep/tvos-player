import Foundation
import Synchronization

/// Ein gemeinsamer Datumsleser für ISO-8601-Texte aus APIs (Trakt, TMDB, Stremio, GitHub, TVmaze), einmal angelegt
/// statt je Aufruf neue Formatierer.
///
/// The formatters sit behind a `Mutex`: callers run on any thread (network clients, actors, the main actor), and one
/// `ISO8601DateFormatter` instance is not safe for concurrent use in swift-corelibs-foundation (parallel tests crashed
/// with signal 11). Keeping the same three formatters with the same options keeps accepted inputs and results exactly
/// as before on every platform. Measured on Linux (debug test build, single thread): the lock adds no measurable cost
/// next to the parse itself (~74 µs/call either way); fresh formatters per call cost ~4× that, a per-thread cache ~5 %.
public enum ISODate {
    private struct Formatters {
        let fractional = make([.withInternetDateTime, .withFractionalSeconds])
        let internet = make([.withInternetDateTime])
        let fullDate = make([.withFullDate])

        static func make(_ options: ISO8601DateFormatter.Options) -> ISO8601DateFormatter {
            let f = ISO8601DateFormatter(); f.formatOptions = options; return f
        }
    }

    private static let formatters = Mutex(Formatters())

    /// Zeitpunkt mit Uhrzeit (mit oder ohne Sekundenbruchteile); nil sonst.
    public static func dateTime(_ s: String) -> Date? {
        formatters.withLock { $0.fractional.date(from: s) ?? $0.internet.date(from: s) }
    }

    /// Zeitpunkt mit Uhrzeit, sonst reines Datum "JJJJ-MM-TT" (Mitternacht UTC, auch mit angehängter Uhrzeit).
    /// The usual forms (at most milliseconds, which the formatters cut to) are read by hand: an episode list can be
    /// thousands of dates.
    public static func parse(_ s: String) -> Date? {
        if s.utf8.count <= 24, let d = NuvioSeriesWatched.fastDate(s) { return d }
        return formatters.withLock {
            $0.fractional.date(from: s) ?? $0.internet.date(from: s) ?? $0.fullDate.date(from: String(s.prefix(10)))
        }
    }

    /// "2024-03-05" → "05.03.2024"; anderes bleibt unverändert.
    public static func germanDay(_ s: String) -> String {
        let p = s.prefix(10).split(separator: "-")
        guard p.count == 3, p[0].count == 4, p.allSatisfy({ $0.allSatisfy(\.isNumber) }) else { return s }
        return "\(p[2]).\(p[1]).\(p[0])"
    }
}
