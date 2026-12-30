import Foundation

/// Episodes marked watched or unwatched by hand (long press on an episode, menu of „Weiterschauen“).
public enum EpisodeMarks {
    /// „Alle bis hier“: the regular episodes up to and including `ref` that are not watched yet.
    public static func upTo(_ ref: EpisodeRef, in list: [EpisodeRef], isWatched: (EpisodeRef) -> Bool) -> [EpisodeRef] {
        list.filter { $0.season > 0 && ($0.season, $0.episode) <= (ref.season, ref.episode) && !isWatched($0) }
    }
}

extension ProgressBook {
    static func episodeID(_ itemID: String, _ r: EpisodeRef) -> String { "\(itemID):\(r.season):\(r.episode)" }

    /// Marks single episodes watched; those already watched keep their date. „Weiterschauen“ then goes on as after
    /// playing the furthest of them. `all`: the aired episodes of the series; empty (not loaded): the next one is
    /// looked up later (`pendingNextEpisodes`).
    public mutating func markWatched(item: MetaPreview, episodes: [EpisodeRef], all: [EpisodeRef], now: Date = Date()) {
        let ids = Set(episodes.map { Self.episodeID(item.id, $0) })
        let wasInRow = continueWatching(limit: .max).contains { ids.contains($0.id) }
        // One second apart, the furthest one last: the newest entry says where the series goes on (`latest(forItem:)`).
        let open = episodes.filter { !isWatched(Self.episodeID(item.id, $0)) }.sorted { ($0.season, $0.episode) < ($1.season, $1.episode) }
        for (i, r) in open.enumerated() {
            let id = Self.episodeID(item.id, r), old = entries[id], time = now.addingTimeInterval(Double(i + 1 - open.count))
            entries[id] = WatchProgress(id: id, item: Self.filled(item, from: old?.item), season: r.season, episode: r.episode,
                                        position: 0, duration: old?.duration ?? 0, updated: ProgressNumbers.date(time), finished: true)
        }
        guard let last = episodes.filter({ $0.season > 0 }).max(by: { ($0.season, $0.episode) < ($1.season, $1.episode) }),
              let e = entries[Self.episodeID(item.id, last)] else { return }
        // An episode further on that is open, or was watched before, keeps its say about where the series goes on.
        let later = entries.values.filter { $0.item.id == item.id && $0.episode != nil && Self.episodeOrder($0) > Self.episodeOrder(e) }
        if later.contains(where: { !$0.finished && Self.showsInRow($0) }) { return }
        if !wasInRow, later.contains(where: \.finished) { return }
        if all.isEmpty { entries[e.id]?.needsNext = true } else { recordNext(after: e, episodes: all) }
    }

    /// Marks one episode unwatched; the services' history does not bring it back. When the whole series was marked,
    /// its other aired episodes get entries of their own in place of that mark.
    public mutating func markUnwatched(item: MetaPreview, episode: EpisodeRef, videos: [MetaVideo], now: Date = Date()) {
        let id = Self.episodeID(item.id, episode)
        entries[id] = nil
        dismiss(id, unwatched: now)
        guard let marker = entries[item.id], marker.finished, Self.isSeriesMarker(marker) else { return }
        for v in videos {
            guard let s = v.season, let n = v.episode, (s, n) != (episode.season, episode.episode),
                  isEpisodeWatched(series: item.id, season: s, episode: n, released: v.released) else { continue }
            let other = Self.episodeID(item.id, EpisodeRef(season: s, episode: n))
            if isWatched(other) { continue }
            entries[other] = WatchProgress(id: other, item: marker.item, season: s, episode: n, position: 0,
                                           duration: entries[other]?.duration ?? 0, updated: marker.updated, finished: true)
        }
        entries[item.id] = nil
    }
}

extension SyncQueue {
    /// Queues episodes marked watched; a waiting „ungesehen“ of one of them goes.
    public mutating func recordEpisodesWatched(_ ids: [String], services: Set<String>, now: Date = Date()) {
        dropEpisodeActions { ids.contains($0) }
        guard !ids.isEmpty else { return }
        enqueue(.episodesWatched(ids: ids, at: now), services: services, now: now)
    }

    /// Queues one episode marked unwatched; a waiting „gesehen“ of it goes.
    public mutating func recordEpisodeUnwatched(_ id: String, services: Set<String>, now: Date = Date()) {
        dropEpisodeActions { $0 == id }
        enqueue(.episodeUnwatched(id: id, at: now), services: services, now: now)
    }

    /// Takes the episodes out of every waiting action that speaks of them (sent later, it would undo the newer mark).
    mutating func dropEpisodeActions(_ gone: (String) -> Bool) {
        actions = actions.compactMap { e in
            switch e.action {
            case .episodesWatched(let ids, let at):
                let rest = ids.filter { !gone($0) }
                if rest.count == ids.count { return e }
                var out = e
                out.action = .episodesWatched(ids: rest, at: at)
                return rest.isEmpty ? nil : out
            case .episodeUnwatched(let id, _), .scrobbleStop(let id, _, _): return gone(id) ? nil : e
            case .resolveThen, .change: return e
            }
        }
    }
}

extension NuvioState {
    /// Queues episodes marked watched for the account, with their runtime from the metadata. The furthest one goes out
    /// with the time of the mark, so it wins over an open position the account holds; the ones before it with their
    /// air date, like the episodes of a whole series (`NuvioSeriesWatched`). Returns how many were queued.
    @discardableResult
    public mutating func noteEpisodesWatched(item: MetaPreview, episodes: [EpisodeRef], meta: MetaDetail?, markedAt: Date,
                                             now: Date) -> Int {
        let probe = WatchProgress(id: item.id, item: item, position: 0, duration: 0, updated: markedAt, finished: true)
        guard noteLocalAllowed(probe),
              let last = episodes.max(by: { ($0.season, $0.episode) < ($1.season, $1.episode) }) else { return 0 }
        let ids = Set(episodes.map { ProgressBook.episodeID(item.id, $0) })
        tombstones.removeAll { ids.contains($0.itemID) }
        let known = Dictionary(NuvioSeriesWatched.episodes(meta: meta, now: markedAt).map { ([$0.season, $0.episode], $0) }) { a, _ in a }
        let contentID = remoteID(local: item.id, series: true)
        let pushes = episodes.compactMap { r -> NuvioProgressPush? in
            let own = known[[r.season, r.episode]], isLast = (r.season, r.episode) == (last.season, last.episode)
            guard let minutes = own?.minutes ?? NuvioWatchedLength.minutes(meta?.runtime),
                  let at = isLast ? markedAt : own?.aired.map({ min($0, markedAt) }) else { return nil }
            let seconds = Double(minutes * 60)
            return NuvioMapping.push(WatchProgress(id: ProgressBook.episodeID(item.id, r), item: item, season: r.season,
                                                   episode: r.episode, position: seconds, duration: seconds, updated: at,
                                                   finished: true), contentID: contentID)
        }
        return outbox.noteBulk(pushes, markedAt: markedAt, now: now).queued
    }

    /// One episode marked unwatched: its waiting push goes and pulls do not bring it back; the rest of the series stays.
    @discardableResult
    public mutating func noteEpisodeRemoval(itemID: String, episode: EpisodeRef, now: Date) -> Bool {
        let content = [itemID, remoteID(local: itemID, series: true)]
        outbox.remove(keys: Set(content.map { NuvioMapping.progressKey(contentID: $0, season: episode.season, episode: episode.episode) }))
        return noteRemoval([ProgressBook.episodeID(itemID, episode)], kind: .markedUnwatched, now: now)
    }
}
