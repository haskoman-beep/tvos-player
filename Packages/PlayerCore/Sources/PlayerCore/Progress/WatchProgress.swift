import Foundation

/// Lokaler Fortschritt eines Titels (Film oder Folge). Spec §6 Weiterschauen, P4 ergänzt Trakt/Simkl.
public struct WatchProgress: Codable, Sendable, Hashable, Identifiable {
    /// "tt123" (Film) oder "tt123:1:2" (Folge).
    public var id: String
    /// Eintrag, der in der Weiterschauen-Reihe gezeigt wird (bei Folgen die Serie).
    public var item: MetaPreview
    public var season: Int?
    public var episode: Int?
    public var position: Double
    public var duration: Double
    public var updated: Date
    public var finished: Bool
    /// Nächste Folge nach einer gesehenen: erscheint in Weiterschauen, obwohl noch nicht gestartet.
    public var nextUp: Bool?
    /// Stand aus Trakt/Simkl (0…1), solange die Laufzeit lokal noch unbekannt ist.
    public var remoteFraction: Double?
    /// Finished here with no next episode in the list at that time (end of the series, or not aired yet).
    public var lastEpisode: Bool? = nil
    /// Finished on another device: the next episode is still to be looked up (`pendingNextEpisodes`).
    public var needsNext: Bool? = nil

    public init(id: String, item: MetaPreview, season: Int? = nil, episode: Int? = nil,
                position: Double, duration: Double, updated: Date = Date(), finished: Bool = false, nextUp: Bool? = nil,
                remoteFraction: Double? = nil) {
        self.id = id; self.item = item; self.season = season; self.episode = episode
        self.position = position; self.duration = duration; self.updated = updated; self.finished = finished
        self.nextUp = nextUp; self.remoteFraction = remoteFraction
    }

    /// Phase 0a.1: always in 0…1, also for an entry with bad numbers (see `ProgressNumbers`).
    public var fraction: Double {
        let d = ProgressNumbers.storedDuration(duration)
        if d > 0 { return ProgressNumbers.unit(ProgressNumbers.storedPosition(position, duration: d) / d) }
        return ProgressNumbers.storedFraction(remoteFraction) ?? 0
    }

    /// This entry came in finished from a service in place of `old`: notes of an entry finished before stay, a newly
    /// finished episode waits for its next one.
    mutating func carryFinished(from old: WatchProgress?) {
        if let old, old.finished { lastEpisode = old.lastEpisode; needsNext = old.needsNext }
        else { needsNext = (season ?? 0) > 0 && episode != nil ? true : nil }
    }

    /// Phase 0a.1: the entry with every number repaired by the stored rules of `ProgressNumbers` (negative or
    /// non-finite position → 0, negative or non-finite length → 0 = unknown, position beyond the length → the length,
    /// `remoteFraction` clamped to 0…1 or nil when non-finite, date into `.distantPast`…`.distantFuture`). All other
    /// fields stay. A good entry comes back unchanged.
    func normalized() -> WatchProgress {
        var e = self
        e.duration = ProgressNumbers.storedDuration(duration)
        e.position = ProgressNumbers.storedPosition(position, duration: e.duration)
        e.remoteFraction = ProgressNumbers.storedFraction(remoteFraction)
        e.updated = ProgressNumbers.date(updated)
        return e
    }
}

/// Phase 0a.1: same keys as the synthesized form (optional fields left out when nil). Decoding repairs bad numbers
/// field by field instead of failing; encoding writes the repaired entry, so a bad number put into `entries`
/// directly can never make JSONEncoder fail.
extension WatchProgress {
    private enum Keys: String, CodingKey {
        case id, item, season, episode, position, duration, updated, finished, nextUp, remoteFraction, lastEpisode, needsNext
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        self.init(id: try c.decode(String.self, forKey: .id),
                  item: try c.decode(MetaPreview.self, forKey: .item),
                  season: try c.decodeIfPresent(Int.self, forKey: .season),
                  episode: try c.decodeIfPresent(Int.self, forKey: .episode),
                  position: try c.decode(Double.self, forKey: .position),
                  duration: try c.decode(Double.self, forKey: .duration),
                  updated: try c.decode(Date.self, forKey: .updated),
                  finished: try c.decode(Bool.self, forKey: .finished),
                  nextUp: try c.decodeIfPresent(Bool.self, forKey: .nextUp),
                  remoteFraction: try c.decodeIfPresent(Double.self, forKey: .remoteFraction))
        lastEpisode = (try? c.decodeIfPresent(Bool.self, forKey: .lastEpisode)) ?? nil
        needsNext = (try? c.decodeIfPresent(Bool.self, forKey: .needsNext)) ?? nil
        self = normalized()
    }

    public func encode(to encoder: Encoder) throws {
        let e = normalized()
        var c = encoder.container(keyedBy: Keys.self)
        try c.encode(e.id, forKey: .id)
        try c.encode(e.item, forKey: .item)
        try c.encodeIfPresent(e.season, forKey: .season)
        try c.encodeIfPresent(e.episode, forKey: .episode)
        try c.encode(e.position, forKey: .position)
        try c.encode(e.duration, forKey: .duration)
        try c.encode(e.updated, forKey: .updated)
        try c.encode(e.finished, forKey: .finished)
        try c.encodeIfPresent(e.nextUp, forKey: .nextUp)
        try c.encodeIfPresent(e.remoteFraction, forKey: .remoteFraction)
        try c.encodeIfPresent(e.lastEpisode, forKey: .lastEpisode)
        try c.encodeIfPresent(e.needsNext, forKey: .needsNext)
    }
}

public struct ProgressBook: Codable, Sendable, Equatable {
    public static let finishedAt = 0.92
    public static let minimumSeconds = 60.0
    public var schemaVersion = 1
    public var entries: [String: WatchProgress] = [:] {
        // Build 4 follow-up S4: every change of the entries (also direct writes from outside) drops the
        // `latest(forItem:)` index; the next lookup builds it once. `oldValue` is not used, so subscript writes stay
        // in place (SE-0268). A box shared with a copy is never touched: that copy keeps its own, still valid index.
        didSet {
            if isKnownUniquelyReferenced(&latestIndex) { latestIndex.reset() } else { latestIndex = LatestIndex() }
        }
    }
    /// Zuletzt gespielte Quelle je Film bzw. Serie (Schlüssel: IMDb-ID ohne Staffel/Folge). Optional für alte Dateien.
    public var sources: [String: LastSource]?
    /// When the user took a title out of "continue watching" or marked it unwatched (title or episode id). The Trakt
    /// history reaches further back than the sync queue remembers its changes. Optional, older builds ignore it.
    public var dismissals: [String: Dismissal]?

    public struct Dismissal: Codable, Sendable, Equatable {
        public var removed: Date?
        public var unwatched: Date?
        var latest: Date { max(removed ?? .distantPast, unwatched ?? .distantPast) }
    }
    static let maxDismissals = 500

    mutating func dismiss(_ id: String, removed: Date? = nil, unwatched: Date? = nil) {
        var all = dismissals ?? [:]
        var d = all[id] ?? Dismissal()
        if let removed { d.removed = max(removed, d.removed ?? removed) }
        if let unwatched { d.unwatched = max(unwatched, d.unwatched ?? unwatched) }
        all[id] = d
        if all.count > Self.maxDismissals, let oldest = all.min(by: { ($0.value.latest, $0.key) < ($1.value.latest, $1.key) }) { all[oldest.key] = nil }
        dismissals = all
    }

    /// Was the title (or this episode) taken back after `at`, give or take the clocks?
    func dismissed(_ path: KeyPath<Dismissal, Date?>, id: String, itemID: String, at: Date) -> Bool {
        [id, itemID].contains { k in
            dismissals?[k]?[keyPath: path].map { at <= $0.addingTimeInterval(SyncQueue.clockTolerance) } ?? false
        }
    }
    /// Build 4 follow-up S4: item id → newest entry, built lazily from `entries`. Not stored (see `CodingKeys`) and
    /// not part of `==`.
    private var latestIndex = LatestIndex()

    /// The stored format of Build 3 plus the optional `dismissals`; the index stays out.
    private enum CodingKeys: String, CodingKey { case schemaVersion, entries, sources, dismissals }

    public init() {}

    public static func == (a: ProgressBook, b: ProgressBook) -> Bool {
        a.schemaVersion == b.schemaVersion && a.entries == b.entries && a.sources == b.sources
            && a.dismissals == b.dismissals
    }

    /// Tests: how often this book's index was built (a lookup without a change in between builds nothing).
    var latestIndexBuilds: Int { latestIndex.builds }

    /// Schlüssel für `sources`: "tt123:1:2" → "tt123".
    public static func sourceKey(_ id: String) -> String { String(id.split(separator: ":").first ?? Substring(id)) }

    public mutating func rememberSource(_ stream: StreamItem, addon: String, for id: String, now: Date = Date()) {
        var all = sources ?? [:]
        all[Self.sourceKey(id)] = LastSource(stream: stream, addon: addon, contentID: id, savedAt: ProgressNumbers.date(now))
        sources = all
    }

    public func lastSource(for id: String) -> LastSource? { sources?[Self.sourceKey(id)] }

    /// Task 2.6 (S-10): entries younger than this many months are never pruned.
    public static let pruneMonths = 18

    /// Fixed UTC calendar for the cutoff (built once, not on every save).
    static let pruneCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC") ?? cal.timeZone
        return cal
    }()

    /// Series marker ("whole series watched"): `id == item.id`, no season, not a film. Never pruned, because
    /// `merge(remote:)` relies on it to keep old paused episodes out of Weiterschauen.
    static func isSeriesMarker(_ e: WatchProgress) -> Bool {
        e.season == nil && e.id == e.item.id && e.item.type != "movie"
    }

    /// Task 2.6 (S-10): keeps the book small. Only finished entries are pruned (plan: "nur fertige, älter als
    /// 18 Monate"): of them the newest `keepFinished` stay, and one beyond that quota is dropped only when it is
    /// older than `pruneMonths`. Open entries and series markers are never pruned; sources and schema stay.
    /// The stored format does not change.
    /// Task 3 (N-9): the result is also `slimmed()`, also when nothing was pruned.
    public func pruned(now: Date = Date(), keepFinished: Int = 1500) -> ProgressBook {
        prunedEntries(now: now, keepFinished: keepFinished).slimmed()
    }

    /// Task 3 (N-9, DATA-02): finished entries are stored without `description`, `background` and `logo`; the
    /// `poster` stays only on the newest finished entry per title (`item.id`; equal `updated`: the larger entry id).
    /// `name`, `releaseInfo`, open entries and `sources` stay. Only optional fields become nil, so the stored format
    /// does not change and older builds read the book as before.
    public func slimmed() -> ProgressBook {
        var newest: [String: WatchProgress] = [:]
        for e in entries.values where e.finished {
            if let have = newest[e.item.id], !(have.updated < e.updated || (have.updated == e.updated && have.id < e.id)) { continue }
            newest[e.item.id] = e
        }
        var out = self
        for (id, e) in entries where e.finished {
            var item = e.item
            if item.description == nil && item.background == nil && item.logo == nil
                && (item.poster == nil || newest[item.id]?.id == id) { continue }
            item.description = nil; item.background = nil; item.logo = nil
            if newest[item.id]?.id != id { item.poster = nil }
            out.entries[id]?.item = item
        }
        return out
    }

    private func prunedEntries(now: Date, keepFinished: Int) -> ProgressBook {
        guard entries.count > keepFinished else { return self }
        let finished = entries.values.filter { $0.finished && !Self.isSeriesMarker($0) }
        guard finished.count > keepFinished else { return self }
        let cutoff = Self.pruneCalendar.date(byAdding: .month, value: -Self.pruneMonths, to: now) ?? now
        let gone = finished.sorted { $0.updated != $1.updated ? $0.updated > $1.updated : $0.id < $1.id }
            .dropFirst(max(0, keepFinished)).filter { $0.updated < cutoff }.map(\.id)
        guard !gone.isEmpty else { return self }
        var out = self
        for id in gone { out.entries[id] = nil }
        return out
    }

    /// Task 2.1 (W-B-1): a watched entry loses its checkmark only after the new session ran past both limits.
    public static let unfinishFraction = 0.05
    /// Task 2.1 (W-B-1): seconds a session must run before it clears "watched" or the next-episode hint.
    public static let markerSeconds = 120.0

    /// Speichert eine Position. Ab 92 % gilt der Titel als gesehen.
    /// `finishedAt`: watched threshold (80 % while a sync service is connected, as there; else 92 %).
    /// Returns false when the report was not taken (see `record(_:now:finishedAt:)`).
    @discardableResult
    public mutating func record(id: String, item: MetaPreview, season: Int? = nil, episode: Int? = nil,
                                position: Double, duration: Double, now: Date = Date(), finishedAt: Double = ProgressBook.finishedAt) -> Bool {
        record(WatchProgress(id: id, item: item, season: season, episode: episode,
                             position: position, duration: duration, updated: now), now: now, finishedAt: finishedAt)
    }

    /// Merges a new position into the existing entry instead of replacing it (Task 2.1, W-B-1):
    /// - a watched entry stays watched unless the new session ran more than 5 % and more than 120 s;
    /// - the next-episode hint stays until the episode itself ran more than 120 s;
    /// - `remoteFraction`, title and artwork of the old entry stay when the new one does not bring them.
    /// Returns false when the report was ignored and the entry stayed as it was (review 3, finding 9c: then the
    /// entry may be one pulled from Nuvio, which must not be queued as a local play).
    @discardableResult
    public mutating func record(_ new: WatchProgress, now: Date = Date(), finishedAt: Double = ProgressBook.finishedAt) -> Bool {
        // Phase 0a (finding 7): a stream without a known length reports an infinite duration; JSON cannot encode it,
        // so every later save of the book would fail.
        // Phase 0a.1: NaN/±infinity, a length ≤ 0 or a negative position → the report is ignored, the existing entry
        // stays as it was (no clamp to 0, that would erase real progress on a player glitch).
        guard ProgressNumbers.isUsableReport(position: new.position, duration: new.duration) else { return false }
        var new = new
        new.position = min(new.position, new.duration)   // beyond the end (player overshoot): the end, then the 92 % rule
        new.remoteFraction = ProgressNumbers.storedFraction(new.remoteFraction)
        let stamp = ProgressNumbers.date(now)
        let old = entries[new.id]
        let done = new.position / new.duration >= finishedAt
        let ranLong = new.position > Self.markerSeconds
        if let old, old.finished, !done, !(ranLong && new.position > Self.unfinishFraction * new.duration) { return false }
        clearSeriesMarker(itemID: new.item.id, episodeID: new.id, updated: stamp)
        var e = new
        e.item = Self.filled(new.item, from: old?.item)
        e.position = done ? 0 : new.position
        e.updated = stamp
        e.finished = done
        e.nextUp = !done && (new.nextUp == true || (old?.nextUp == true && !ranLong)) ? true : nil
        e.remoteFraction = new.remoteFraction ?? ProgressNumbers.storedFraction(old?.remoteFraction)
        entries[new.id] = e
        return true
    }

    /// Fills empty title and missing artwork/text of `item` from `fallback` (same id only).
    static func filled(_ item: MetaPreview, from fallback: MetaPreview?) -> MetaPreview {
        guard let f = fallback, f.id == item.id else { return item }
        func pick(_ a: String?, _ b: String?) -> String? {
            if let a, !a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return a }
            return b
        }
        var r = item
        r.name = pick(item.name, f.name) ?? item.name
        r.poster = pick(item.poster, f.poster)
        r.background = pick(item.background, f.background)
        r.logo = pick(item.logo, f.logo)
        r.description = pick(item.description, f.description)
        r.releaseInfo = pick(item.releaseInfo, f.releaseInfo)
        r.imdbRating = pick(item.imdbRating, f.imdbRating)
        return r
    }

    /// The finished episode `id` has no next one: older open episodes leave "continue watching".
    public mutating func markLastEpisode(id: String) {
        guard let e = entries[id], e.finished, e.episode != nil, e.lastEpisode != true else { return }
        entries[id]?.lastEpisode = true
    }

    /// Merkt die nächste Folge vor (überschreibt keinen echten Fortschritt).
    public mutating func recordNextUp(id: String, item: MetaPreview, season: Int, episode: Int, now: Date = Date()) {
        if let e = entries[id], e.finished || e.position >= Self.minimumSeconds { return }
        entries[id] = WatchProgress(id: id, item: item, season: season, episode: episode,
                                    position: 0, duration: 0, updated: ProgressNumbers.date(now), finished: false, nextUp: true)
    }

    /// Wo weitermachen? nil = von vorn (nie gestartet, < 1 min oder gesehen).
    /// Phase 0a.1: from the repaired entry, so always finite and inside 0…duration (when the length is known).
    public func resumePosition(for id: String) -> Double? {
        guard let e = entries[id]?.normalized(), !e.finished, e.position >= Self.minimumSeconds else { return nil }
        return e.position
    }

    /// „Von vorn“ pressed at `restartedAt`: progress saved until then does not count, what played afterwards does.
    public func resumePosition(for id: String, restartedAt: Date?) -> Double? {
        isBefore(restartedAt, id) ? nil : resumePosition(for: id)
    }

    public func resumeFraction(for id: String, restartedAt: Date?) -> Double? {
        isBefore(restartedAt, id) ? nil : resumeFraction(for: id)
    }

    private func isBefore(_ press: Date?, _ id: String) -> Bool {
        guard let press, let e = entries[id] else { return false }
        return e.updated <= press
    }

    /// Weiterschauen: angefangene Titel, neueste zuerst, eine Kachel pro Serie.
    /// Phase 0a.1: the entries come out repaired (`WatchProgress.normalized`).
    /// An episode left open stays out once the last one of the series was finished after it (else it would come back
    /// then); opened again later it shows. A later episode that was not the last (finished on another device, no next
    /// one known here) hides nothing, the series would be gone from the row. Specials (season 0) are no part of that order. Same time: later episode.
    public func continueWatching(limit: Int = 30) -> [WatchProgress] {
        var seen = Set<String>()
        // Split into typed steps: as one chain the compiler gave up type-checking it (CI run 46083510692).
        let repaired: [WatchProgress] = entries.values.map { (e: WatchProgress) -> WatchProgress in e.normalized() }
        let open: [WatchProgress] = repaired.filter { (e: WatchProgress) -> Bool in
            if e.finished { return false }
            return Self.showsInRow(e)
        }
        var finished: [String: [WatchProgress]] = [:]
        for e in repaired where e.finished && e.lastEpisode == true && (e.season ?? 0) > 0 && e.episode != nil { finished[e.item.id, default: []].append(e) }
        let current: [WatchProgress] = open.filter { (e: WatchProgress) -> Bool in
            guard (e.season ?? 0) > 0, e.episode != nil, let done = finished[e.item.id] else { return true }
            return !done.contains { (d: WatchProgress) -> Bool in d.updated > e.updated && Self.episodeOrder(d) > Self.episodeOrder(e) }
        }
        let newestFirst: [WatchProgress] = current.sorted { (a: WatchProgress, b: WatchProgress) -> Bool in
            if a.updated != b.updated { return a.updated > b.updated }
            if Self.episodeOrder(a) != Self.episodeOrder(b) { return Self.episodeOrder(a) > Self.episodeOrder(b) }
            return a.id < b.id
        }
        let onePerItem: [WatchProgress] = newestFirst.filter { (e: WatchProgress) -> Bool in seen.insert(e.item.id).inserted }
        return Array(onePerItem.prefix(limit))
    }

    /// An open entry far enough for "continue watching".
    static func showsInRow(_ e: WatchProgress) -> Bool {
        e.position >= minimumSeconds || e.nextUp == true || (e.remoteFraction ?? 0) > 0
    }

    static func episodeOrder(_ e: WatchProgress) -> (Int, Int) { (e.season ?? 0, e.episode ?? 0) }

    /// Task 3.8 ([04 §6.5]): play targets of the continue row in one pass: item id → its entry in
    /// `continueWatching()`, only entries with a remembered source (those start right away, the rest opens the
    /// detail page). The row builds this once, not once per card on every focus step.
    public func resumeTargets(limit: Int = 30) -> [String: WatchProgress] {
        var out: [String: WatchProgress] = [:]
        for e in continueWatching(limit: limit) where lastSource(for: e.id) != nil { out[e.item.id] = e }
        return out
    }

    /// Neuester Eintrag einer Serie (für die Staffelauswahl auf der Detailseite).
    /// Build 4 follow-up S4: answered from the per-item index (three calls per new card on the home page used to
    /// filter all entries each). Same result as the former scan, ties aside (see `LatestIndex.build`).
    public func latest(forItem itemID: String) -> WatchProgress? {
        latestIndex.latest(forItem: itemID, in: entries)?.normalized()   // Phase 0a.1: repaired, like every way out
    }

    public func isWatched(_ id: String) -> Bool { entries[id]?.finished == true }

    /// Zustand für eine Kachel: Fortschritt, Restzeit, gesehen, Folge.
    public func cardState(itemID: String) -> CardState? {
        // Phase 0a.1: from the repaired entry: fraction in 0…1, remaining time ≥ 0 and finite.
        if let e = entries[itemID]?.normalized(), e.season == nil {
            if e.finished { return CardState(watched: true) }
            guard e.position >= Self.minimumSeconds || (e.remoteFraction ?? 0) > 0 else { return nil }
            return CardState(fraction: e.fraction, remainingSeconds: e.duration > 0 ? max(0, e.duration - e.position) : nil)
        }
        guard let e = latest(forItem: itemID), let s = e.season, let ep = e.episode else { return nil }
        let label = "S\(s) F\(ep)"
        if e.finished { return CardState(episode: label) }
        let started = e.position >= Self.minimumSeconds || (e.remoteFraction ?? 0) > 0
        return CardState(fraction: started ? e.fraction : nil,
                         remainingSeconds: started && e.duration > 0 ? max(0, e.duration - e.position) : nil, episode: label)
    }

    /// Nur Anteil bekannt (aus Trakt/Simkl): Player springt nach dem Laden dorthin.
    public func resumeFraction(for id: String) -> Double? {
        guard let e = entries[id]?.normalized(), !e.finished, e.duration == 0, let f = e.remoteFraction, f > 0.01, f < Self.finishedAt else { return nil }
        return f
    }

    /// Angefangenes aus dem Sync-Dienst übernehmen; neuerer lokaler Stand gewinnt.
    /// Phase 0a.1: a remote fraction that is non-finite or negative is ignored (the local entry stays); above 1 it
    /// counts as 1 (watched). A non-finite or absurd remote date is repaired like a stored one (`ProgressNumbers.date`).
    public mutating func merge(remote: [RemoteProgress]) {
        for var r in remote {
            guard ProgressNumbers.isUsableRemoteFraction(r.fraction) else { continue }
            r.fraction = min(1, r.fraction)
            r.updated = ProgressNumbers.date(r.updated)
            if let l = entries[r.id], ProgressNumbers.date(l.updated) >= r.updated { continue }
            // Wave L: an episode paused before the series was marked as watched stays out.
            if r.id != r.item.id, let m = entries[r.item.id], m.season == nil, m.finished, ProgressNumbers.date(m.updated) >= r.updated { continue }
            // An episode marked unwatched: its old playback position on the service does not bring it back.
            if r.id != r.item.id, entries[r.id] == nil, let back = dismissals?[r.id]?.unwatched,
               r.updated <= back.addingTimeInterval(SyncQueue.clockTolerance) { continue }
            let dur = ProgressNumbers.storedDuration(entries[r.id]?.duration ?? 0)
            let done = r.fraction >= Self.finishedAt
            // Task 2.1 fix round 1 (W-B-1 via sync): the same rules as `record`. A short remote session
            // (the service echoes our own scrobble) neither reopens a watched entry nor drops the next-episode hint.
            let seconds: Double? = dur > 0 ? r.fraction * dur : nil
            if let l = entries[r.id], l.finished, !done,
               !(r.fraction > Self.unfinishFraction && (seconds ?? .infinity) > Self.markerSeconds) { continue }
            let keepNextUp = !done && entries[r.id]?.nextUp == true && (seconds ?? 0) <= Self.markerSeconds
            clearSeriesMarker(itemID: r.item.id, episodeID: r.id, updated: r.updated)
            // Task 2.1 (S-13): take position and time from the service, keep the local title and artwork;
            // the service only fills what is missing locally.
            let old = entries[r.id]
            let item = old.map { Self.filled($0.item, from: r.item) } ?? r.item
            entries[r.id] = WatchProgress(id: r.id, item: item, season: r.season, episode: r.episode,
                                          position: dur > 0 ? r.fraction * dur : 0, duration: dur, updated: r.updated,
                                          finished: done, nextUp: keepNextUp ? true : nil,
                                          remoteFraction: dur > 0 ? nil : r.fraction)
            if done { entries[r.id]?.carryFinished(from: old) }
        }
    }
}

extension ProgressBook {
    /// Phase 0a.1: the stored format of Build 3 (`schemaVersion`, `entries`, optional `sources`), read entry by
    /// entry: an entry that cannot be read at all (a number JSONDecoder refuses such as `1e400`, a wrong type) is
    /// dropped and noted in the `DecodeReport`, the other entries stay. Bad but readable numbers are repaired by
    /// `WatchProgress.init(from:)`. A missing `schemaVersion` or `entries` key still fails, as before.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init()
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        entries = try c.decode([String: FailableDecodable<WatchProgress>].self, forKey: .entries).compactMapValues(\.value)
        sources = try c.decodeIfPresent([String: FailableDecodable<LastSource>].self, forKey: .sources)?
            .compactMapValues(\.value)
        dismissals = (try? c.decodeIfPresent([String: Dismissal].self, forKey: .dismissals)) ?? nil
    }
}

/// Build 4 follow-up S4: the `latest(forItem:)` index of one `ProgressBook` value. Built on the first lookup after
/// a change, from the entries handed in; the book resets or replaces it on every change of its entries, so a built
/// index always belongs to the entries of the values that share it. Locked, because a book is `Sendable` and
/// copies may be read from several threads.
final class LatestIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var byItem: [String: WatchProgress]?
    private var buildCount = 0

    var builds: Int {
        lock.lock(); defer { lock.unlock() }
        return buildCount
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        byItem = nil
    }

    func latest(forItem itemID: String, in entries: [String: WatchProgress]) -> WatchProgress? {
        lock.lock(); defer { lock.unlock() }
        if let byItem { return byItem[itemID] }
        let built = Self.build(entries)
        byItem = built; buildCount += 1
        return built[itemID]
    }

    /// In one pass: per item, the entry with the latest `updated`; on equal dates the later episode (a finished episode
    /// and the next one noted with it share their date; the dictionary's order used to decide), like `continueWatching`.
    static func build(_ entries: [String: WatchProgress]) -> [String: WatchProgress] {
        var out: [String: WatchProgress] = [:]
        out.reserveCapacity(entries.count)
        for e in entries.values {
            if let have = out[e.item.id] {
                if have.updated > e.updated { continue }
                if have.updated == e.updated, ProgressBook.episodeOrder(have) >= ProgressBook.episodeOrder(e) { continue }
            }
            out[e.item.id] = e
        }
        return out
    }
}

/// Eine Datei pro Profil: progress-<id>.json (atomar).
public struct ProgressStore: Sendable {
    public let storage: BlobStorage
    /// Task 2.6: called with the number of entries dropped by `ProgressBook.pruned` before a save (only when > 0).
    let onPruned: (@Sendable (Int) -> Void)?
    public init(storage: BlobStorage, onPruned: (@Sendable (Int) -> Void)? = nil) {
        self.storage = storage; self.onPruned = onPruned
    }
    public init(directory: URL) { self.init(storage: FileBlobStorage(directory: directory)) }
    func name(_ profile: UUID) -> String { "progress-\(profile.uuidString).json" }

    /// Missing file: empty book. Task 1.3 (S-11): an unreadable file gives nil and is kept as
    /// `progress-<Profil>.json.bak`; the caller starts with an empty book and saves only after the next progress.
    /// Review F2: on a storage with several copies (`BlobCandidates`), an unreadable best copy is kept as .bak and the
    /// next copy that decodes is used instead (the next save then replaces the damaged one).
    public func load(profile: UUID) -> ProgressBook? {
        guard let d = storage.read(name(profile)) else { return ProgressBook() }
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let r = try? dec.decodeReporting(ProgressBook.self, from: d) {
            // Phase 0a.1: an entry that could not be read is left out of the book; the file as it was stays as .bak.
            // Review F7: unless the .bak holds an earlier file that did not decode at all (worth more).
            if !r.report.isEmpty {
                let old = storage.read(name(profile) + ".bak")
                let keepOld = old.map { $0 != d && (try? dec.decodeReporting(ProgressBook.self, from: $0)) == nil } ?? false
                if !keepOld { try? storage.write(name(profile) + ".bak", d) }
            }
            return r.value
        }
        try? storage.write(name(profile) + ".bak", d)
        let others = (storage as? BlobCandidates)?.rankedPayloads(name(profile)).filter { $0 != d } ?? []
        for c in others {
            if let r = try? dec.decodeReporting(ProgressBook.self, from: c) { return r.value }
        }
        return nil
    }

    /// No stored book for this profile (`load` gives an empty one then).
    public func isMissing(profile: UUID) -> Bool { storage.read(name(profile)) == nil }

    /// Is the `.bak` of the unreadable book (see `load`) really stored? An older `.bak` does not count.
    public func hasBackup(profile: UUID) -> Bool {
        guard let d = storage.read(name(profile)) else { return false }
        return storage.read(name(profile) + ".bak") == d
    }

    /// Task 2.6: the one pruning step (`ProgressBook.pruned`); reports the number dropped through `onPruned`.
    /// Callers keep the result as their book, so the same entries are never pruned or reported twice.
    public func prune(_ book: ProgressBook, now: Date = Date()) -> ProgressBook {
        let small = book.pruned(now: now)
        let dropped = book.entries.count - small.entries.count
        if dropped > 0 { onPruned?(dropped) }
        return small
    }

    /// Task 2.6: prunes the book before every save and returns what was written.
    @discardableResult
    public func save(_ book: ProgressBook, profile: UUID, now: Date = Date()) throws -> ProgressBook {
        let small = prune(book, now: now)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try storage.write(name(profile), try enc.encode(small))
        return small
    }
}

/// Merkmale der zuletzt gewählten Quelle, um sie in einer frischen Quellenliste wiederzufinden
/// (Debrid-Links laufen ab, darum wird nicht die alte URL gespielt).
public struct LastSource: Codable, Sendable, Hashable {
    public var addon: String
    public var name: String?
    /// Dateiname bzw. Beschreibung – erkennt genau dieselbe Datei.
    public var fingerprint: String
    public var bingeGroup: String?
    /// Inhalt, für den sie gewählt wurde ("tt123" oder "tt123:1:2").
    public var contentID: String
    public var savedAt: Date

    public init(stream: StreamItem, addon: String, contentID: String, savedAt: Date = Date()) {
        self.addon = addon; self.name = stream.name
        self.fingerprint = stream.behaviorHints?.filename ?? stream.label
        self.bingeGroup = stream.behaviorHints?.bingeGroup
        self.contentID = contentID; self.savedAt = savedAt
    }

    /// Passende Quelle in einer neuen Liste: gleiche Datei (gleicher Inhalt), sonst gleiche bingeGroup,
    /// sonst gleicher Addon + gleicher Quellenname mit gleicher Auflösung. Nicht gecachte nur als letzte Wahl.
    /// Task 3.8: the rules live in `match(in: [RankedStream])`; the same file is found without parsing anything.
    public func match(in streams: [(addon: String, stream: StreamItem)]) -> StreamItem? {
        let list = streams.filter { $0.stream.url != nil }
        if let e = list.first(where: { Self.fileKey($0.stream) == fingerprint }) { return e.stream }
        return match(in: RankedStream.rank(list))
    }
}

extension LastSource {
    /// The most similar source when the remembered one is gone (`match` found nothing): same group, pattern or
    /// resolution, every known language of the old one, not surely uncached. nil: the user chooses.
    public func similar(in streams: [(addon: String, stream: StreamItem)]) -> StreamItem? {
        var hints = StreamBehaviorHints()
        hints.filename = fingerprint
        let ref = ReleaseProfile(stream: StreamItem(name: name, behaviorHints: hints), addon: addon)
        var best: (score: Int, stream: StreamItem)?
        for e in streams where e.stream.url != nil {
            let t = StreamTraits.parse(e.stream)
            guard t.cached != false, ref.coversLanguages(t) else { continue }
            let m = ref.match(e.stream, addon: e.addon)
            if m.anchored, m.score > (best?.score ?? -1) { best = (m.score, e.stream) }
        }
        return best?.stream
    }

    /// Source to go on with for `title`. `usual`: the remembered file or release (nothing to tell the user).
    /// A series stays with its release: for another episode the same group beats the first row that only carries the same
    /// name, and a missing release gets the most similar one. A film gets no substitute.
    public func resume(in streams: [(addon: String, stream: StreamItem)], title: String, series: Bool) -> (stream: StreamItem, usual: Bool)? {
        let same = match(in: streams)
        guard series else { return same.map { ($0, true) } }
        if let same, Self.fileKey(same) == fingerprint || bingeGroup != nil && same.behaviorHints?.bingeGroup == bingeGroup { return (same, true) }
        guard let close = similar(in: streams) else { return same.map { ($0, true) } }
        let old = ReleaseName.group(fingerprint), oldPattern = ReleaseName.pattern(fingerprint)
        let name = ReleaseName.releaseName(close)
        let sameRelease = old != nil && name.flatMap(ReleaseName.group) == old
            || oldPattern != nil && name.flatMap(ReleaseName.pattern) == oldPattern
        if sameRelease { return (close, true) }
        return same.map { ($0, true) } ?? (close, false)
    }

    /// Same keys as the synthesized form (decoding stays synthesized).
    private enum EncodeKeys: String, CodingKey { case addon, name, fingerprint, bingeGroup, contentID, savedAt }

    /// Phase 0a.1: the date goes out repaired (`ProgressNumbers.date`), so a bad `savedAt` cannot make the default
    /// JSONEncoder of the backup fail on a NaN time or the ISO 8601 form of `ProgressStore` become unreadable.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: EncodeKeys.self)
        try c.encode(addon, forKey: .addon)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encode(fingerprint, forKey: .fingerprint)
        try c.encodeIfPresent(bingeGroup, forKey: .bingeGroup)
        try c.encode(contentID, forKey: .contentID)
        try c.encode(ProgressNumbers.date(savedAt), forKey: .savedAt)
    }
}

public struct CardState: Sendable, Equatable {
    public var fraction: Double?
    public var remainingSeconds: Double?
    public var watched = false
    public var episode: String?
    public init(fraction: Double? = nil, remainingSeconds: Double? = nil, watched: Bool = false, episode: String? = nil) {
        self.fraction = fraction; self.remainingSeconds = remainingSeconds; self.watched = watched; self.episode = episode
    }
}

extension ProgressBook {
    /// Verlauf (Spec §7a.5): gesehene Einträge, neueste zuerst, eine Kachel pro Titel.
    public func history(limit: Int = 50) -> [WatchProgress] {
        var seen = Set<String>()
        // Phase 0a.1: repaired, sorted by sane dates. Typed steps for the compiler, as in `continueWatching`.
        let repaired: [WatchProgress] = entries.values.map { (e: WatchProgress) -> WatchProgress in e.normalized() }
        let done: [WatchProgress] = repaired.filter { (e: WatchProgress) -> Bool in e.finished }
        // Same time (a season marked as seen at once): the entry that keeps the poster on disk, as when saving.
        let finished: [WatchProgress] = done.sorted { (a: WatchProgress, b: WatchProgress) -> Bool in
            a.updated == b.updated ? a.id > b.id : a.updated > b.updated
        }
        var posters: [String: String] = [:]
        for e in finished where posters[e.item.id] == nil { posters[e.item.id] = e.item.poster }
        let onePerItem: [WatchProgress] = finished.filter { (e: WatchProgress) -> Bool in seen.insert(e.item.id).inserted }
        return onePerItem.prefix(limit).map { (entry: WatchProgress) -> WatchProgress in
            var e = entry
            if e.item.poster == nil { e.item.poster = posters[e.item.id] }
            return e
        }
    }
}
