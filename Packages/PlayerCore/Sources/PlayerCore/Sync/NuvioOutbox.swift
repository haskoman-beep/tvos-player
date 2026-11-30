import Foundation

// Nuvio account sync, T6: latest-wins push buffer (plan section 1.8). Progress is state, not history: only the
// newest value per progress key matters, so one entry per key and a newer one replaces the older. The buffer lives
// in the per-profile state blob, survives offline time and goes out at the next trigger; there is no timer.

public struct NuvioOutbox: Codable, Equatable, Sendable {
    /// While playing, at most one push per this many seconds (`force` skips it: pause, stop, before a pull).
    public static let interval: TimeInterval = 60
    /// Playback entries kept (beyond it the oldest go), and the most entries one push request carries. The API
    /// reference names 500 items per request for large writes; 200 stays well below.
    public static let maxEntries = 200
    /// Episodes of whole series marked watched (`bulk` entries), kept apart from `maxEntries`, so a long series never
    /// evicts a playback entry and playback never evicts an episode. A series with more aired episodes is not queued.
    public static let maxBulk = 3000
    public static let maxAge: TimeInterval = 30 * 86400
    /// Refusals of one entry sent alone before it is dropped (finding 11).
    public static let maxAttempts = 3

    /// Why the entry is queued. `watched`: the app marked the title watched (80 % rule of Trakt/Simkl, or by hand);
    /// it is sent as position = duration so the account records it as complete (addendum A8).
    public enum Kind: String, Codable, Sendable { case progress, watched }

    public struct Entry: Codable, Equatable, Sendable {
        public var push: NuvioProgressPush
        public var kind: Kind
        /// When the app queued it (for `maxAge` and the overflow order).
        public var notedAt: Date
        /// How often the account refused this entry on its own (4xx, finding 11); at `maxAttempts` it is dropped.
        public var attempts: Int
        /// An episode of a whole series marked watched (counted against `maxBulk`, sent after playback entries).
        public var bulk: Bool

        public init(push: NuvioProgressPush, kind: Kind, notedAt: Date, attempts: Int = 0, bulk: Bool = false) {
            self.push = push; self.kind = kind; self.notedAt = notedAt; self.attempts = attempts; self.bulk = bulk
        }

        enum CodingKeys: String, CodingKey { case push, kind, notedAt, attempts, bulk }

        /// An unknown kind (newer build) reads as `progress`; a missing or broken date reads as the reference date
        /// (2001), so the next `prune` drops the entry.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            push = try c.decode(NuvioProgressPush.self, forKey: .push)
            kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .progress
            notedAt = (try? c.decodeIfPresent(Date.self, forKey: .notedAt)) ?? Date(timeIntervalSinceReferenceDate: 0)
            attempts = ((try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? nil) ?? 0
            bulk = ((try? c.decodeIfPresent(Bool.self, forKey: .bulk)) ?? nil) ?? false
        }
    }

    /// Progress key → newest entry.
    public private(set) var entries: [String: Entry] = [:]
    /// Last send attempt, successful or not (throttle).
    public private(set) var lastAttemptAt: Date?

    public init() {}

    enum CodingKeys: String, CodingKey { case entries, lastAttemptAt }

    /// One unreadable entry is dropped, the rest stays; a missing or broken field gives its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entries = ((try? c.decodeIfPresent([String: Lossy<Entry>].self, forKey: .entries)) ?? [:]).compactMapValues(\.value)
        lastAttemptAt = (try? c.decodeIfPresent(Date.self, forKey: .lastAttemptAt)) ?? nil
    }

    public var keys: Set<String> { Set(entries.keys) }
    public var isEmpty: Bool { entries.isEmpty }

    /// The progress key of a push (computed locally, never sent).
    public static func key(_ p: NuvioProgressPush) -> String {
        NuvioMapping.progressKey(contentID: p.contentID, season: p.season, episode: p.episode)
    }

    /// Queues a push under its progress key. A note with an older `lastWatched` than the queued one is ignored; an
    /// equal or newer one replaces it (a queued series episode too). Beyond `maxEntries` the oldest playback notes go.
    public mutating func note(_ push: NuvioProgressPush, kind: Kind = .progress, now: Date) {
        _ = place(push, kind: kind, now: now, bulk: false)
        trim()
    }

    /// What `noteBulk` did: entries now queued from the call, and older series episodes evicted for them.
    public struct BulkResult: Equatable, Sendable {
        public var queued: Int
        public var evicted: Int
        public init(queued: Int, evicted: Int) { self.queued = queued; self.evicted = evicted }
    }

    /// The episodes of a whole series marked watched, as `.watched` entries (position = duration) with the same
    /// latest-wins rule as `note`. They count against `maxBulk` only; beyond it the oldest series episodes go (never a
    /// playback entry), and their number is returned.
    @discardableResult
    public mutating func noteBulk(_ pushes: [NuvioProgressPush], now: Date) -> BulkResult {
        var placed: [String] = []
        for p in pushes { if let k = place(p, kind: .watched, now: now, bulk: true) { placed.append(k) } }
        let evicted = trim()
        return BulkResult(queued: placed.filter { entries[$0] != nil }.count, evicted: evicted)
    }

    /// The key when the push was queued; nil when a newer one of the key is queued already.
    private mutating func place(_ push: NuvioProgressPush, kind: Kind, now: Date, bulk: Bool) -> String? {
        var p = push
        if kind == .watched { p.position = p.duration }
        let k = Self.key(p)
        if let old = entries[k], old.push.lastWatched > p.lastWatched { return nil }
        entries[k] = Entry(push: p, kind: kind, notedAt: now, bulk: bulk)
        return k
    }

    /// Something to send, and either `force` or the last attempt is at least `interval` ago (or in the future: a clock
    /// that went back never blocks sending).
    public func isDue(now: Date, force: Bool) -> Bool {
        guard !entries.isEmpty else { return false }
        guard !force, let last = lastAttemptAt else { return true }
        let gap = now.timeIntervalSince(last)
        return gap < 0 || gap >= Self.interval
    }

    /// One `p_entries` array of at most `maxEntries`: playback entries first, then series episodes; each part oldest
    /// `lastWatched` first. What does not fit goes in a later request (`NuvioPushChain`).
    public func batch() -> [(key: String, entry: NuvioProgressPush)] {
        entries.sorted { a, b in
            if a.value.bulk != b.value.bulk { return !a.value.bulk }
            return a.value.push.lastWatched != b.value.push.lastWatched
                ? a.value.push.lastWatched < b.value.push.lastWatched : a.key < b.key
        }.prefix(Self.maxEntries).map { (key: $0.key, entry: $0.value.push) }
    }

    /// The account took `sent` (204). An entry replaced while the request was in flight stays.
    public mutating func confirm(_ sent: [(key: String, entry: NuvioProgressPush)], now: Date) {
        for s in sent where entries[s.key]?.push == s.entry { entries[s.key] = nil }
        lastAttemptAt = now
    }

    /// A send failed (offline, 429, 5xx …): everything stays, the throttle starts again.
    public mutating func failed(now: Date) { lastAttemptAt = now }

    /// Drops entries queued more than `maxAge` ago (series episodes too) and the oldest beyond the caps.
    public mutating func prune(now: Date) {
        entries = entries.filter { now.timeIntervalSince($0.value.notedAt) <= Self.maxAge }
        trim()
    }

    /// Drops every entry of these content ids (all episodes of a series). Returns how many went.
    @discardableResult
    public mutating func remove(contentIDs: Set<String>) -> Int {
        let before = entries.count
        entries = entries.filter { !contentIDs.contains($0.value.push.contentID) }
        return before - entries.count
    }

    /// The account refused `sent` when sent alone. The entry (if not replaced meanwhile) counts the attempt and goes
    /// at `maxAttempts`. Returns true when it was dropped.
    @discardableResult
    public mutating func refused(_ sent: (key: String, entry: NuvioProgressPush), now: Date) -> Bool {
        lastAttemptAt = now
        guard var e = entries[sent.key], e.push == sent.entry else { return false }
        e.attempts += 1
        if e.attempts >= Self.maxAttempts { entries[sent.key] = nil; return true }
        entries[sent.key] = e
        return false
    }

    /// Drops entries the account already has in a newer or equal state: `seen` maps a progress key to the
    /// `last_watched` (epoch ms) of a pulled row (finding 4). Returns how many went.
    @discardableResult
    public mutating func dropSeen(_ seen: [String: Int]) -> Int {
        let before = entries.count
        entries = entries.filter { k, e in seen[k].map { $0 < e.push.lastWatched } ?? true }
        return before - entries.count
    }

    /// Entries queued under `from` (a local `tt…` id) go to `to` (the account's `content_id` of the title); on a key
    /// collision the newer `lastWatched` stays (finding 2).
    public mutating func rewrite(contentID from: String, to: String, series: Bool) {
        let moving = entries.filter { $0.value.push.contentID == from && ($0.value.push.season != nil) == series }
        guard !moving.isEmpty, from != to else { return }
        for (k, var e) in moving {
            entries[k] = nil
            e.push.contentID = to
            e.push.videoID = NuvioMapping.videoID(contentID: to, season: e.push.season, episode: e.push.episode)
            let nk = Self.key(e.push)
            if let old = entries[nk], old.push.lastWatched > e.push.lastWatched { continue }
            entries[nk] = e
        }
    }

    /// Sign-out or account change.
    public mutating func removeAll() { entries = [:] }

    /// The oldest notes beyond `maxEntries` (playback) and beyond `maxBulk` (series episodes), each cap on its own
    /// part. Returns how many series episodes went.
    @discardableResult
    private mutating func trim() -> Int {
        var evicted = 0
        for (bulk, cap) in [(false, Self.maxEntries), (true, Self.maxBulk)] {
            let part = entries.filter { $0.value.bulk == bulk }
            guard part.count > cap else { continue }
            let gone = part.sorted { a, b in
                a.value.notedAt != b.value.notedAt ? a.value.notedAt < b.value.notedAt : a.key < b.key
            }.prefix(part.count - cap).map(\.key)
            for k in gone { entries[k] = nil }
            if bulk { evicted = gone.count }
        }
        return evicted
    }
}
