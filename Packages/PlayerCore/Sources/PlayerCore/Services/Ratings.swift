import Foundation

/// Externe Bewertungen eines Titels (MDBList: ein Aufruf liefert IMDb, RT, Metacritic, Letterboxd, Trakt, TMDB …).
public struct ExternalRatings: Codable, Sendable, Equatable {
    /// Quelle → Wert in der Skala der Quelle (imdb 0–10, tomatoes 0–100, letterboxd 0–5 …).
    public var values: [String: Double]
    /// US-Freigabe laut MDBList, z. B. "PG-13".
    public var certification: String?
    public init(values: [String: Double] = [:], certification: String? = nil) {
        self.values = values; self.certification = certification
    }
}

/// Eine Plakette in der Infozeile.
public struct RatingBadge: Sendable, Equatable, Identifiable {
    public var source: String
    public var label: String
    public var text: String
    /// 0–100, für die Farbe (grün/gelb/rot).
    public var score: Double
    public var id: String { source }
}

public enum MDBList {
    /// NET-01: ratings are a side dish; give up after 4 s idle / 6 s total.
    public static let limits = HTTPLimits(requestTimeout: 4, resourceTimeout: 6, maxBytes: HTTPLimits.json.maxBytes)

    /// Answer of a ratings lookup with a distinction callers need: `definitive` is false when the request timed out,
    /// failed or hit the daily limit (then `ratings` is only the stale value, if any); a real "not found" is definitive.
    public struct Answer: Sendable, Equatable {
        public var ratings: ExternalRatings?
        public var definitive: Bool
        public init(ratings: ExternalRatings?, definitive: Bool) { self.ratings = ratings; self.definitive = definitive }
        /// `result == nil` means transport error or timeout.
        public static func from(_ result: TitleResult?, stale: ExternalRatings?) -> Answer {
            switch result {
            case .ratings(let r): return Answer(ratings: r, definitive: true)
            case .notFound: return Answer(ratings: nil, definitive: true)
            case .limitReached, .failed, nil: return Answer(ratings: stale, definitive: false)
            }
        }
    }

    public enum TitleResult: Equatable, Sendable { case ratings(ExternalRatings), notFound, limitReached, failed }

    /// Quelle → (Anzeigename, Skalenmaximum, Format).
    static let scales: [(source: String, label: String, max: Double, percent: Bool)] = [
        ("imdb", "IMDb", 10, false),
        ("tomatoes", "🍅", 100, true),
        ("popcorn", "🍿", 100, true),
        ("metacritic", "Metacritic", 100, false),
        ("letterboxd", "Letterboxd", 5, false),
        ("trakt", "Trakt", 100, true),
        ("tmdb", "TMDB", 100, true),
        ("myanimelist", "MAL", 10, false),
    ]

    public static func url(imdb: String, series: Bool, apiKey: String) -> URL? {
        var c = URLComponents(string: "https://api.mdblist.com/imdb/\(series ? "show" : "movie")/\(imdb)")
        c?.queryItems = [URLQueryItem(name: "apikey", value: apiKey)]
        return c?.url
    }

    public static func parse(status: Int, data: Data) -> TitleResult {
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let err = (obj?["error"] as? String)?.lowercased() ?? ""
        if status == 429 || err.contains("limit") { return .limitReached }
        if status == 404 || err.contains("not found") { return .notFound }
        guard (200..<300).contains(status), let obj, err.isEmpty else { return .failed }
        var values: [String: Double] = [:]
        for r in obj["ratings"] as? [[String: Any]] ?? [] {
            guard let src = r["source"] as? String, values[src] == nil,
                  let scale = scales.first(where: { $0.source == src }),
                  let v = (r["value"] as? NSNumber)?.doubleValue, v > 0, v <= scale.max else { continue }
            values[src] = v
        }
        let cert = (obj["certification"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return .ratings(ExternalRatings(values: values, certification: cert))
    }

    /// Plaketten in fester Reihenfolge.
    public static func badges(_ r: ExternalRatings) -> [RatingBadge] {
        scales.compactMap { s in
            guard let v = r.values[s.source] else { return nil }
            let text = s.percent ? "\(Int(v.rounded()))%" : (s.max == 100 ? "\(Int(v.rounded()))" : String(format: "%.1f", v))
            return RatingBadge(source: s.source, label: s.label, text: text, score: v / s.max * 100)
        }
    }

    /// Gefunden 24 h, „nicht gefunden“ 6 h gültig.
    public static func isFresh(storedAt: Date, found: Bool, now: Date = Date()) -> Bool {
        now.timeIntervalSince(storedAt) < (found ? 24 : 6) * 3600
    }
}
