import Foundation
import PlayerCore

/// MDBList-Bewertungen mit Plattencache (24 h, „nicht gefunden“ 6 h), eine Anfrage je Titel zur Zeit,
/// nach Tageslimit 1 h Pause und alte Werte zeigen.
actor RatingsStore {
    static let shared = RatingsStore()

    private struct Entry: Codable { var storedAt: Date; var ratings: ExternalRatings? }
    private var entries: [String: Entry] = [:]
    private var inFlight: [String: Task<MDBList.Answer, Never>] = [:]
    private var pausedUntil: Date?
    private var loaded = false
    private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ratings.json")

    func ratings(imdb: String, series: Bool, apiKey: String) async -> ExternalRatings? {
        await answer(imdb: imdb, series: series, apiKey: apiKey).ratings
    }

    /// Like `ratings`, but tells a real "not found" (definitive) from a timeout, error or pause (stale value only).
    func answer(imdb: String, series: Bool, apiKey: String) async -> MDBList.Answer {
        load()
        let key = "\(series ? "s" : "m"):\(imdb)"
        let old = entries[key]
        if let e = old, MDBList.isFresh(storedAt: e.storedAt, found: e.ratings != nil) { return MDBList.Answer(ratings: e.ratings, definitive: true) }
        if let p = pausedUntil, p > Date() { return MDBList.Answer(ratings: old?.ratings, definitive: false) }
        if let t = inFlight[key] { return await t.value }
        let task = Task<MDBList.Answer, Never> { await self.fetch(key: key, imdb: imdb, series: series, apiKey: apiKey, old: old?.ratings) }
        inFlight[key] = task
        let r = await task.value
        inFlight[key] = nil
        return r
    }

    private func fetch(key: String, imdb: String, series: Bool, apiKey: String, old: ExternalRatings?) async -> MDBList.Answer {
        guard let url = MDBList.url(imdb: imdb, series: series, apiKey: apiKey),
              // Task 3.10: via the shared HTTPClient (MDBList.limits: 4 s idle, 6 s total, 8 MiB).
              let (data, resp) = try? await LimitedHTTPClient.shared.data(URLRequest(url: url), limits: MDBList.limits, fresh: false)
        else { return .from(nil, stale: old) }
        let result = MDBList.parse(status: resp.statusCode, data: data)
        switch result {
        case .ratings(let r):
            await MainActor.run { RemoteLog.info("bewertung", "\(imdb): \(r.values.keys.sorted().joined(separator: ",")) · Freigabe \(r.certification ?? "-")") }
            entries[key] = Entry(storedAt: Date(), ratings: r); save()
        case .notFound:
            entries[key] = Entry(storedAt: Date(), ratings: nil); save()
        case .limitReached:
            pausedUntil = Date().addingTimeInterval(3600)
            await MainActor.run { RemoteLog.info("bewertung", "MDBList-Tageslimit erreicht, 1 h Pause") }
        case .failed:
            await MainActor.run { RemoteLog.error("bewertung", "MDBList-Fehler für \(imdb)") }
        }
        return .from(result, stale: old)
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([String: Entry].self, from: d) { entries = e }
    }

    private func save() {
        if entries.count > 4000 {
            for k in entries.sorted(by: { $0.value.storedAt < $1.value.storedAt }).prefix(entries.count - 4000).map(\.key) { entries[k] = nil }
        }
        if let d = try? JSONEncoder().encode(entries) { try? d.write(to: file, options: .atomic) }
    }
}
