import Foundation

/// Wave 0 T3 (IMG-06): network time per picture host for one 30 s window of the picture cache line. Per host: the
/// network downloads (count, median and p95 of fetch start → response end, share of reused connections, protocols,
/// body bytes) and the answers from the URLCache. Every addon may bring its own picture host, so at most
/// `maxHostLines` hosts get a line of their own; the rest is summed under `andere`. Only host names are kept, never
/// paths or queries.
public struct ImageHostTally: Sendable, Equatable {
    public static let maxHostLines = 6
    public static let maxSamplesPerHost = 500

    /// Protocol buckets in print order.
    private enum Proto: Int, CaseIterable {
        case h1, h2, h3, unknown

        init(_ name: String?) {
            switch name?.lowercased() {
            case "http/1.1": self = .h1
            case "h2": self = .h2
            case "h3": self = .h3
            default: self = .unknown
            }
        }

        var label: String {
            switch self {
            case .h1: "h1"
            case .h2: "h2"
            case .h3: "h3"
            case .unknown: "?"
            }
        }
    }

    private struct Host: Sendable, Equatable {
        var network = 0
        var local = 0
        var reused = 0
        var bytes = 0
        /// The first `maxSamplesPerHost` network times (ms).
        var samples: [Int] = []
        var protos = [Int](repeating: 0, count: Proto.allCases.count)

        mutating func add(_ other: Host) {
            network += other.network
            local += other.local
            reused += other.reused
            bytes += other.bytes
            samples += other.samples
            for i in protos.indices { protos[i] += other.protos[i] }
        }
    }

    private var hosts: [String: Host] = [:]

    public init() {}

    public var isEmpty: Bool { hosts.isEmpty }

    /// One finished network download. `proto`: URLSession's protocol name ("h2", "h3", "http/1.1"), nil = unknown.
    public mutating func network(host: String, ms: Int, bytes: Int, reused: Bool, proto: String?) {
        let key = Self.key(host)
        var h = hosts[key] ?? Host()
        h.network += 1
        if reused { h.reused += 1 }
        h.bytes += max(0, bytes)
        if h.samples.count < Self.maxSamplesPerHost { h.samples.append(max(0, ms)) }
        h.protos[Proto(proto).rawValue] += 1
        hosts[key] = h
    }

    /// One download answered from the URLCache.
    public mutating func local(host: String) {
        hosts[Self.key(host), default: Host()].local += 1
    }

    /// One line per host, most network downloads first; hosts beyond `maxHostLines` are summed under the name `andere`.
    public func lines() -> [String] {
        let ordered = hosts.sorted { a, b in
            if a.value.network != b.value.network { return a.value.network > b.value.network }
            if a.value.local != b.value.local { return a.value.local > b.value.local }
            return a.key < b.key
        }
        var out = ordered.prefix(Self.maxHostLines).map { Self.line(name: $0.key, $0.value) }
        if ordered.count > Self.maxHostLines {
            var rest = Host()
            for entry in ordered.dropFirst(Self.maxHostLines) { rest.add(entry.value) }
            out.append(Self.line(name: "andere", rest))
        }
        return out
    }

    // MARK: - private

    private static func key(_ host: String) -> String { host.isEmpty ? "unbekannt" : host }

    private static func line(name: String, _ h: Host) -> String {
        var line = "Netz \(name) \(h.network)"
        if h.network > 0 {
            let sorted = h.samples.sorted()
            if !sorted.isEmpty {
                line += " · Median \(percentile(sorted, 0.5)) ms · p95 \(percentile(sorted, 0.95)) ms"
            }
            let share = Int((Double(h.reused) / Double(h.network) * 100).rounded())
            line += " · wiederverwendet \(share) %"
            for p in Proto.allCases where h.protos[p.rawValue] > 0 {
                line += " · \(p.label) \(h.protos[p.rawValue])"
            }
            line += " · \(PictureArrivalStats.mb(h.bytes)) MB"
        }
        if h.local > 0 { line += " · lokal \(h.local)" }
        return line
    }

    /// Nearest rank on sorted, non-empty values.
    private static func percentile(_ sorted: [Int], _ p: Double) -> Int {
        sorted[min(sorted.count - 1, max(0, Int((p * Double(sorted.count)).rounded(.up)) - 1))]
    }
}
