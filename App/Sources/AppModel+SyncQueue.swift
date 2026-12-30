import Foundation
import PlayerCore

/// Wave L: the per-profile sync queue (PlayerCore `SyncQueue`), kept outside AppModel's stored properties.
@MainActor
final class SyncQueueHolder {
    static let shared = SyncQueueHolder()
    var profileID: UUID?
    var queue = SyncQueue()
    var store: SyncQueueStore?
    /// Processing runs once at a time; a request while it runs schedules one more pass.
    var running = false
    var again = false
    /// Failed sends count as an attempt at most once per hour and entry.
    var pacer = SyncAttemptPacer()
}

// Wave L: long-press actions on tiles (watchlist, watched, Continue Watching) and the sync queue behind them.
// - Every action shows at once locally and is queued until Trakt/Simkl confirm it.
// - Pulls (watchlist, playback) are filtered against the queue, so a removed title does not come back meanwhile.
extension AppModel {
    /// Queue of the active profile (loaded on first use and after a profile switch).
    var syncQueue: SyncQueue {
        get { ensureSyncQueue(); return SyncQueueHolder.shared.queue }
        set { ensureSyncQueue(); SyncQueueHolder.shared.queue = newValue; watchlistChanged() }
    }

    private func ensureSyncQueue() {
        let h = SyncQueueHolder.shared
        if h.store == nil { h.store = SyncQueueStore(storage: progressStore.storage) }
        guard h.profileID != profile.id, let store = h.store else { return }
        h.profileID = profile.id
        h.queue = store.load(profile: profile.id) { RemoteLog.error("sync", "Warteschlange nicht lesbar, leer neu begonnen") }
        let gone = h.queue.prune()
        if !h.queue.changes.isEmpty || gone > 0 {
            RemoteLog.info("sync", "Warteschlange: \(h.queue.pendingCount) ausstehend, \(h.queue.changes.count) gemerkt, \(gone) abgelaufen")
        }
    }

    private func saveSyncQueue() {
        ensureSyncQueue()
        do { try SyncQueueHolder.shared.store?.save(SyncQueueHolder.shared.queue, profile: profile.id) }
        catch { RemoteLog.error("sync", "Warteschlange nicht gespeichert: \(error)") }
    }

    /// A service with a watchlist is connected.
    var watchlistAvailable: Bool { Self.syncServices.contains(where: isConnected) }

    /// Watchlist state for the menu: last pull plus pending local changes.
    func isOnWatchlist(_ m: MetaPreview) -> Bool {
        _ = watchlistRevision   // observed: the cache and the queue are not
        let imdb = cachedIMDbID(for: m)
        let remote = cache[CatalogSource.watchlist.id]?.contains { $0.id == m.id || (imdb != nil && $0.id == imdb) } ?? false
        let q = syncQueue, byTile = q.isOnWatchlist(m.id, remote: remote)
        guard let imdb, imdb != m.id, byTile == remote else { return byTile }
        return q.isOnWatchlist(imdb, remote: remote)
    }

    /// Menu entries for a tile. The watchlist entry needs a title the services can address: an IMDb ID, or a TMDB
    /// ID that resolves to one (addon-only IDs would stay local forever, so they get no watchlist entry).
    func tileMenu(for m: MetaPreview, inContinueRow: Bool, canResume: Bool = false) -> [TileMenuAction] {
        let addressable = m.id.hasPrefix("tt") || m.id.hasPrefix("tmdb:") || cachedIMDbID(for: m) != nil
        return TileMenuAction.menu(watchlistAvailable: watchlistAvailable && addressable, onWatchlist: isOnWatchlist(m),
                            watched: progress.isTileWatched(m.id) || cachedIMDbID(for: m).map(progress.isTileWatched) == true,
                            inContinueRow: inContinueRow, canResume: canResume,
                            episode: inContinueRow && continueEpisode(m) != nil)
    }

    /// The episode a card of „Weiterschauen“ stands for; nil for a film.
    private func continueEpisode(_ m: MetaPreview) -> WatchProgress? {
        guard ContentKind.isEpisodic(type: m.type) else { return nil }
        let e = progress.latest(forItem: m.id).flatMap { $0.finished ? nil : $0 }
            ?? progress.continueWatching(limit: .max).first { $0.item.id == m.id }
        return e?.season != nil && e?.episode != nil ? e : nil
    }

    /// „Folge als gesehen markieren“ on a card of „Weiterschauen“: the card goes on with the next episode; `onLeave`
    /// runs first when there is none and the card leaves the row.
    func markContinueEpisode(_ m: MetaPreview, onLeave: (() -> Void)?) async {
        guard let e = continueEpisode(m), let s = e.season, let n = e.episode else { return }
        let owner = profile.id
        var meta: MetaDetail?
        if let imdb = await imdbID(for: e.item) { meta = await self.meta(type: "series", imdb: imdb) }
        // Judged again: played on or marked meanwhile.
        guard profile.id == owner, progress.isWatched(e.id) == false else { return }
        let ref = EpisodeRef(season: s, episode: n), videos = meta?.videos ?? []
        var after = progress
        after.markWatched(item: e.item, episodes: [ref], all: EpisodeRef.list(from: videos, includeSpecials: s == 0))
        if !after.continueWatching(limit: .max).contains(where: { $0.item.id == e.item.id }) { onLeave?() }
        await markEpisodes([ref], watched: true, item: e.item, meta: meta)
    }

    /// Marks episodes of `item` (its ID as in the progress book) watched, or one of them unwatched: book, Trakt/Simkl
    /// queue and Nuvio.
    func markEpisodes(_ refs: [EpisodeRef], watched: Bool, item: MetaPreview, meta: MetaDetail?) async {
        guard !refs.isEmpty else { return }
        let now = Date(), videos = meta?.videos ?? []
        let ids = refs.map { "\(item.id):\($0.season):\($0.episode)" }
        let services = item.id.hasPrefix("tt") ? Set(Self.syncServices.filter(isConnected)) : []
        var q = syncQueue
        if watched {
            let all = EpisodeRef.list(from: videos, now: now, includeSpecials: refs.contains { $0.season == 0 })
            editProgress { $0.markWatched(item: item, episodes: refs, all: all, now: now) }
            q.recordEpisodesWatched(ids, services: services, now: now)
            nuvioNoteEpisodes(refs, item: item, meta: meta, markedAt: now)
        } else {
            for r in refs { editProgress { $0.markUnwatched(item: item, episode: r, videos: videos, now: now) } }
            for id in ids { q.recordEpisodeUnwatched(id, services: services, now: now) }
            nuvioForgetEpisodes(refs, itemID: item.id)
        }
        syncQueue = q
        saveSyncQueue()
        catalogRevisions[CatalogSource.continueWatching.id, default: 0] += 1
        RemoteLog.info("sync", "\(refs.count == 1 ? ids[0] : "\(refs.count) Folgen bis \(ids[ids.count - 1])") als \(watched ? "gesehen" : "ungesehen") markiert"
                       + (services.isEmpty ? " · nur lokal" : " · ausstehend: \(services.sorted().joined(separator: ", "))"))
        await processSyncQueue()
    }

    /// Pulled list with the queue applied (watchlist only; other sources pass unchanged).
    func applySyncQueue(_ source: CatalogSource, _ items: [MetaPreview]) -> [MetaPreview] {
        guard case .watchlist = source.kind else { return items }
        return syncQueue.applyWatchlist(items)
    }

    /// Pulled playback with the queue applied (removed/marked titles stay as the user left them).
    func applySyncQueue(_ remote: [RemoteProgress]) -> [RemoteProgress] {
        let out = syncQueue.filterRemote(remote)
        if out.count < remote.count { RemoteLog.info("sync", "\(remote.count - out.count) abgeholte Einträge durch Warteschlange zurückgehalten") }
        return out
    }

    /// Runs a tile action: local effect first, then queue it for the services.
    func perform(_ action: TileMenuAction, on m: MetaPreview) async {
        guard let kind = action.change else { return }
        let profileID = profile.id
        let imdb = await imdbID(for: m)
        guard profile.id == profileID else { return }
        let series = ContentKind.isEpisodic(type: m.type)
        // Canonical ID, as playback records it for Continue Watching and history: IMDb first, else the tile's own.
        var canonical = m
        canonical.id = imdb ?? m.id
        let now = Date()   // one time for the book and the services, whose answer is compared with the book
        switch kind {
        case .markWatched:
            editProgress { b in
                if canonical.id != m.id { _ = b.removeFromContinueWatching(itemID: m.id, now: now) }
                b.markWatched(item: canonical, series: series, now: now)
            }
            // plan_nuvio_konto A8: no length: runtime looked up first; a whole series: every aired episode (owner
            // decision 30 Nov 2026), only from here (`wholeSeries`), never from the stop at 80 %.
            nuvioNoteWatched(canonical.id, wholeSeries: series)
        case .markUnwatched:
            // A catalog tile may carry a TMDB ID while playback recorded the IMDb ID: clear both.
            editProgress { b in
                b.markUnwatched(itemID: m.id, now: now)
                if let imdb, imdb != m.id { b.markUnwatched(itemID: imdb, now: now) }
            }
            nuvioTombstone([m.id] + (imdb.map { [$0] } ?? []), kind: .markedUnwatched)   // T9: pulls must not undo it
        case .removeFromContinue:
            editProgress { b in
                _ = b.removeFromContinueWatching(itemID: canonical.id, now: now)
                if canonical.id != m.id { _ = b.removeFromContinueWatching(itemID: m.id, now: now) }
            }
            nuvioTombstone([canonical.id, m.id], kind: .removedFromContinue)   // T9: pulls must not undo it
        case .watchlistAdd, .watchlistRemove: break
        }
        let services = Set(Self.syncServices.filter(isConnected))
        var q = syncQueue
        q.record(kind, item: m, imdb: imdb, series: series, services: services, now: now)
        // Build 2 (2.5): a TMDB tile whose IMDb ID could not be looked up (offline) waits for the lookup.
        if imdb == nil, m.id.hasPrefix("tmdb:"), !services.isEmpty {
            q.enqueue(.resolveThen(tmdbID: m.id, type: m.type, action: kind), services: services, now: now)
        }
        syncQueue = q
        saveSyncQueue()
        for s in [CatalogSource.watchlist, CatalogSource.continueWatching] { catalogRevisions[s.id, default: 0] += 1 }
        RemoteLog.info("sync", "Kachel: \(action.title) · \(m.name) (\(imdb ?? "ohne IMDb"))"
                       + (services.isEmpty || imdb == nil ? " · nur lokal" : " · ausstehend: \(services.sorted().joined(separator: ", "))"))
        await processSyncQueue()
    }

    /// Sends what is pending, service by service, oldest first. A retry stops that service until the next pass.
    func processSyncQueue() async {
        let h = SyncQueueHolder.shared
        if h.running { h.again = true; return }
        h.running = true
        defer { h.running = false }
        repeat {
            h.again = false
            await processSyncQueueOnce()
        } while h.again
    }

    private func processSyncQueueOnce() async {
        let profileID = profile.id
        var q = syncQueue
        q.prune()
        for s in Self.syncServices where !isConnected(s) { q.drop(service: s) }
        syncQueue = q
        await resolveWaitingTiles()
        guard profile.id == profileID else { return }
        for s in Self.syncServices where isConnected(s) {
            let due = syncQueue.due(for: s)
            guard !due.isEmpty else {
                await processActions(service: s, profileID: profileID)
                guard profile.id == profileID else { return }
                continue
            }
            // Wave 2, task 4 (BUG-02): token and clients of `profileID`, checked right after the await.
            let tok = await token(s, owner: profileID)
            guard profile.id == profileID else { return }
            guard let t = tok else { continue }
            guard let p = stored.profiles.first(where: { $0.id == profileID }) else { return }
            let trakt = traktClient(for: p), simkl = simklClient(for: p)
            var reached = true
            for c in due {
                let r: SyncWriteResult
                if s == "trakt", let trakt { r = await trakt.apply(c, token: t) }
                else if s == "simkl", let simkl { r = await simkl.apply(c, token: t) }
                else { continue }
                guard profile.id == profileID else { return }   // everything confirmed so far is saved already
                let name = "\(s == "trakt" ? "Trakt" : "Simkl") \(c.kind.logName) · \(c.item.name)"
                switch r {
                case .confirmed:
                    noteSimklAnswer(s, token: t, owner: profileID)
                    RemoteLog.info("sync", "\(name): bestätigt")
                    syncQueue.confirm(c.id, service: s, createdAt: c.createdAt)
                case .skipped(let why):
                    RemoteLog.info("sync", "\(name): übersprungen – \(why)")
                    syncQueue.confirm(c.id, service: s, createdAt: c.createdAt)
                case .unconfirmed(let why):
                    RemoteLog.info("sync", "\(why) · \(c.item.name): bleibt lokal bis zu 30 Tage gemerkt")
                    syncQueue.confirm(c.id, service: s, createdAt: c.createdAt, held: true)
                case .rejected(let status):
                    RemoteLog.error("sync", "\(name): vom Dienst abgelehnt (HTTP \(status)), wird nicht erneut gesendet")
                    syncQueue.failChange(c.id, service: s, createdAt: c.createdAt, result: r)
                case .offline:
                    RemoteLog.info("sync", "\(name): kein Netz, später erneut (zählt nicht als Versuch)")
                case .unauthorized:
                    noteQueueUnauthorized(s, sentWith: t, owner: profileID)
                    RemoteLog.info("sync", "\(name): Anmeldung nicht angenommen, bleibt gemerkt (zählt nicht als Versuch)")
                case .retry:
                    // Build 2 (2.5): after 8 attempts the change is given up, so it blocks the service no longer.
                    let count = SyncQueueHolder.shared.pacer.counts("\(profileID)|\(c.id)|\(c.createdAt.timeIntervalSince1970)", now: Date())
                    if syncQueue.failChange(c.id, service: s, createdAt: c.createdAt, result: r, countAttempt: count) {
                        RemoteLog.error("sync", "\(name): nach \(SyncQueue.maxAttempts) Versuchen aufgegeben")
                    } else {
                        RemoteLog.info("sync", "\(name): nicht erreicht, später erneut")
                    }
                }
                saveSyncQueue()
                if r == .retry || r == .offline || r == .unauthorized { reached = false; break }
            }
            // The service just failed: its queued actions wait for the next pass.
            guard reached else { continue }
            await processActions(service: s, profileID: profileID)
            guard profile.id == profileID else { return }
        }
        saveSyncQueue()
    }

    /// 401 for a queued entry. Trakt: a refused renewal was noted by `refreshTrakt`; still 401 with a login renewed
    /// just now means the new one is refused too. A renewal that did not get through says nothing.
    private func noteQueueUnauthorized(_ s: String, sentWith t: SyncToken, owner: UUID) {
        guard let now = stored.profiles.first(where: { $0.id == owner })?.syncTokens[s] else { return }
        if s == "simkl" ? now == t : now != t { noteLoginRefused(s, token: now, owner: owner) }
    }

    /// Build 2 (2.5): queued actions besides tile changes (failed watched stops, marked episodes), oldest first.
    private func processActions(service s: String, profileID: UUID) async {
        let due = syncQueue.dueActions(for: s).filter {
            switch $0.action {
            case .scrobbleStop, .episodesWatched, .episodeUnwatched: true
            case .resolveThen, .change: false
            }
        }
        guard !due.isEmpty, let t = await token(s, owner: profileID) else { return }
        // Wave 2, task 4 (BUG-02): token and clients of `profileID`, checked right after the await.
        guard profile.id == profileID, let p = stored.profiles.first(where: { $0.id == profileID }) else { return }
        let trakt = traktClient(for: p), simkl = simklClient(for: p)
        for e in due {
            let r: SyncWriteResult
            if s == "trakt", let trakt { r = await trakt.apply(e, token: t) }
            else if s == "simkl", let simkl { r = await simkl.apply(e, token: t) }
            else { return }
            guard profile.id == profileID else { return }
            let name = "\(s == "trakt" ? "Trakt" : "Simkl") Verlauf nachgetragen"
            switch r {
            case .confirmed, .skipped, .unconfirmed:
                noteSimklAnswer(s, token: t, owner: profileID)
                RemoteLog.info("sync", "\(name): bestätigt")
                syncQueue.finish(e.id, service: s)
            case .offline:
                RemoteLog.info("sync", "\(name): kein Netz, später erneut (zählt nicht als Versuch)")
            case .unauthorized:
                noteQueueUnauthorized(s, sentWith: t, owner: profileID)
                RemoteLog.info("sync", "\(name): Anmeldung nicht angenommen, bleibt gemerkt (zählt nicht als Versuch)")
            case .rejected, .retry:
                let count = SyncQueueHolder.shared.pacer.counts("\(profileID)|\(e.id)", now: Date())
                if syncQueue.fail(e.id, service: s, result: r, countAttempt: count) {
                    RemoteLog.error("sync", "\(name): aufgegeben (\(r == .retry ? "\(SyncQueue.maxAttempts) Versuche" : "\(r)"))")
                } else {
                    RemoteLog.info("sync", "\(name): nicht erreicht, später erneut")
                }
            }
            saveSyncQueue()
            if r == .retry || r == .offline || r == .unauthorized { return }
        }
    }

    /// Build 2 (2.5): tile actions on TMDB tiles that waited for the IMDb lookup go out once it works.
    private func resolveWaitingTiles() async {
        let profileID = profile.id
        let waiting = syncQueue.actions.compactMap { e -> (entry: SyncQueue.Entry, tmdb: String, type: String)? in
            if case .resolveThen(let tmdb, let type, _) = e.action { return (e, tmdb, type) }
            return nil
        }
        guard !waiting.isEmpty else { return }
        let services = Set(Self.syncServices.filter(isConnected))
        for w in waiting {
            let imdb = await imdbID(for: MetaPreview(id: w.tmdb, type: w.type, name: w.tmdb))
            guard profile.id == profileID else { return }
            if let imdb {
                syncQueue.resolve(tmdbID: w.tmdb, imdb: imdb, services: services)
                RemoteLog.info("sync", "\(w.tmdb) → \(imdb): wartende Kachel-Aktion geht an die Dienste")
            }
            // Not resolved yet: it keeps waiting without burning attempts (it expires after 30 days).
        }
        saveSyncQueue()
    }

    /// Build 2 (2.5): a watched stop did not get through; it is sent later as a history entry.
    /// Wave 2, task 4 (N-8 A): it goes into the queue of `owner`, also when another profile is active by now.
    func queueScrobbleStop(id: String, progress: Double, service: String, owner: UUID) {
        let stop = SyncAction.scrobbleStop(id: id, progress: progress, at: Date())
        guard owner != profile.id else {
            var q = syncQueue
            q.enqueue(stop, services: [service])
            syncQueue = q
            saveSyncQueue()
            RemoteLog.info("sync", "\(service): Gesehen-Meldung \(id) in die Warteschlange gelegt")
            return
        }
        guard stored.profiles.contains(where: { $0.id == owner }) else {
            RemoteLog.info("sync", "\(service): Gesehen-Meldung \(id) verworfen, Profil gelöscht")
            return
        }
        let h = SyncQueueHolder.shared
        if h.store == nil { h.store = SyncQueueStore(storage: progressStore.storage) }
        guard let store = h.store else { return }
        var q = store.load(profile: owner) { RemoteLog.error("sync", "Warteschlange nicht lesbar, leer neu begonnen") }
        q.enqueue(stop, services: [service])
        do { try store.save(q, profile: owner) }
        catch { RemoteLog.error("sync", "Warteschlange nicht gespeichert: \(error)"); return }
        // A holder not yet reloaded since the switch stays in step with the file.
        if h.profileID == owner { h.queue = q }
        RemoteLog.info("sync", "\(service): Gesehen-Meldung \(id) in die Warteschlange des vorigen Profils gelegt")
    }

    /// A watchlist pull that started at `startedAt` is in the catalog cache: confirmed entries older than it can go.
    func noteWatchlistPull(startedAt: Date) {
        var q = syncQueue
        guard q.notePull(watchlistStartedAt: startedAt) > 0 else { return }
        syncQueue = q
        saveSyncQueue()
    }

    /// Profile deleted: its queue file goes too.
    func removeSyncQueue(profile id: UUID) {
        let h = SyncQueueHolder.shared
        if h.store == nil { h.store = SyncQueueStore(storage: progressStore.storage) }
        h.store?.remove(profile: id)
        if h.profileID == id { h.profileID = nil; h.queue = SyncQueue() }
    }
}

extension Route {
    /// Wave L: the title a tile stands for (nil for folders, collections, people).
    /// What pressing a card of „Weiterschauen“ starts, else nil.
    var resumeRequest: PlayRequest? {
        if case .streams(let r) = self, r.resumeLastSource { r } else { nil }
    }

    var tileItem: MetaPreview? {
        switch self {
        case .detail(let m): m
        case .streams(let r): r.item
        case .folder, .collection, .person: nil
        }
    }
}
