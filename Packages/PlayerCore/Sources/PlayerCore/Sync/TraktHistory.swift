import Foundation

// What was finished on another device: Trakt drops the playback entry then, only the history still knows it.

extension TraktClient {
    static let historyLimit = 250
    /// Newest first, so past this many pages only the oldest rows are left out.
    static let historyMaxPages = 10

    /// Films and episodes watched since `since`, as finished progress (fraction 1, `updated` = `watched_at`).
    /// All pages or an error: the caller keeps what it has and asks for the same time again.
    public func history(since: Date, token: SyncToken) async throws -> [RemoteProgress] {
        var out: [RemoteProgress] = []
        for type in ["episodes", "movies"] {
            for page in 1...Self.historyMaxPages {
                let r = try await perform(request("GET", "/sync/history/\(type)?start_at=\(SyncWriteBody.iso(since))&page=\(page)&limit=\(Self.historyLimit)",
                                                  token: token), token: token)
                guard (200..<300).contains(r.status) else { throw APIError.status(r.status) }
                guard let rows = try JSONSerialization.jsonObject(with: r.data) as? [[String: Any]] else { throw APIError.decoding("history") }
                out += rows.compactMap(Self.watched)
                // The service may lower the limit, so its page count decides; without one a short page is the last.
                let more = r.headers["x-pagination-page-count"].flatMap { Int($0) }.map { page < $0 } ?? (rows.count >= Self.historyLimit)
                if !more || rows.isEmpty { break }
            }
        }
        return out
    }

    private static func watched(_ o: [String: Any]) -> RemoteProgress? {
        guard let at = (o["watched_at"] as? String).flatMap(date) else { return nil }
        if let m = o["movie"] as? [String: Any], let item = meta(m, type: "movie") {
            return RemoteProgress(id: item.id, item: item, fraction: 1, updated: at)
        }
        guard let sh = o["show"] as? [String: Any], let ep = o["episode"] as? [String: Any], let item = meta(sh, type: "series"),
              let s = ep["season"] as? Int, let e = ep["number"] as? Int else { return nil }
        return RemoteProgress(id: "\(item.id):\(s):\(e)", item: item, season: s, episode: e, fraction: 1, updated: at)
    }
}

/// From when on the history is read.
public enum TraktHistoryWindow {
    public static let firstDays = 30.0
    public static let maxDays = 365.0
    /// Plays another device reports late, with their own time.
    public static let overlap: TimeInterval = 86400

    /// First pull of an app run: 30 days, or back to the oldest open entry (only a later play can finish it), a year
    /// at most. Then from the last complete pull on.
    public static func start(book: ProgressBook, lastPull: Date?, now: Date) -> Date {
        if let lastPull { return lastPull.addingTimeInterval(-overlap) }
        let oldestOpen = book.entries.values.filter { !$0.finished }.map(\.updated).min() ?? now
        return max(now.addingTimeInterval(-maxDays * 86400), min(now.addingTimeInterval(-firstDays * 86400), oldestOpen))
    }
}

extension ProgressBook {
    /// Takes watched history rows (filter them with `SyncQueue.filterRemote` first) by the rules of `merge(remote:)`:
    /// a newer local state wins, nothing is ever removed. An entry already finished stays untouched (the service
    /// reports our own plays too, for a whole series one row per episode), a title marked unwatched later stays so. Returns how many entries became finished.
    @discardableResult
    public mutating func merge(history: [RemoteProgress]) -> Int {
        let new = history.filter { r in
            if isWatched(r.id) || dismissed(\.unwatched, id: r.id, itemID: r.item.id, at: r.updated) { return false }
            guard r.id != r.item.id, let m = entries[r.item.id], m.season == nil, m.finished else { return true }
            return r.updated > m.updated.addingTimeInterval(SyncQueue.clockTolerance)
        }
        guard !new.isEmpty else { return 0 }
        merge(remote: new)
        return Set(new.map(\.id)).filter(isWatched).count
    }

    /// Episodes finished on another device whose series would be gone from "continue watching" without its next
    /// episode: only the furthest finished one of a series, not while a later one is in the row or after the user took
    /// the series out. The newest `limit`, watched within 30 days (a full pull brings years). They wait in the book
    /// until `recordNext`, so a failed lookup or a restart loses nothing.
    public func pendingNextEpisodes(now: Date, limit: Int = 10) -> [WatchProgress] {
        let recent = now.addingTimeInterval(-TraktHistoryWindow.firstDays * 86400)
        guard entries.values.contains(where: { $0.needsNext == true && $0.updated >= recent }) else { return [] }
        var furthest: [String: WatchProgress] = [:]
        for e in entries.values where e.finished && (e.season ?? 0) > 0 && e.episode != nil {
            if let have = furthest[e.item.id], Self.episodeOrder(have) >= Self.episodeOrder(e) { continue }
            furthest[e.item.id] = e
        }
        for o in entries.values where !o.finished && Self.showsInRow(o) {
            if let e = furthest[o.item.id], Self.episodeOrder(o) > Self.episodeOrder(e) { furthest[o.item.id] = nil }
        }
        let due = furthest.values.filter { e in
            e.needsNext == true && e.updated >= recent && !isTileWatched(e.item.id)
                && !dismissed(\.removed, id: e.id, itemID: e.item.id, at: e.updated)
        }
        return Array(due.sorted { ($0.updated, $0.id) > ($1.updated, $1.id) }.prefix(limit))
    }

    /// Notes the next unwatched episode after the finished `e` with its time, or that `e` was the last one.
    /// An empty list (not loaded) says nothing. Returns whether something was noted.
    @discardableResult
    public mutating func recordNext(after e: WatchProgress, episodes: [EpisodeRef]) -> Bool {
        guard !episodes.isEmpty, isWatched(e.id), let s = e.season, let n = e.episode else { return false }
        entries[e.id]?.needsNext = nil
        guard var next = EpisodeRef.next(after: s, n, in: episodes) else { markLastEpisode(id: e.id); return true }
        while isWatched("\(e.item.id):\(next.season):\(next.episode)") {
            guard let further = EpisodeRef.next(after: next.season, next.episode, in: episodes) else { return false }
            next = further
        }
        recordNextUp(id: "\(e.item.id):\(next.season):\(next.episode)", item: e.item, season: next.season, episode: next.episode, now: e.updated)
        return true
    }
}
