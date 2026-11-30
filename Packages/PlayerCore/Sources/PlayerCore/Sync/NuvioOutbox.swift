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
    /// Refusals of one playback entry sent alone before it is dropped (finding 11).
    public static let maxAttempts = 3
    /// Refusals of one series episode (`bulk`) sent alone before it is dropped (review of A8, round 6, item 4): a
    /// series can queue thousands, and each refusal costs requests of a bounded pass, so one is enough.
    public static let maxBulkAttempts = 1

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
        /// Not written into the entry: the part of the outbox it is stored in says it (`bulkEntries`).
        public var bulk: Bool
        /// Epoch ms of the whole-series mark of a series episode (owner decision 30 Nov 2026, "Ausstrahlungsdatum"):
        /// its `push.lastWatched` is the episode's air instant, which is what the account gets, but every local
        /// latest-wins decision for its key uses the time of the mark (`decidingMS`). nil for every other entry.
        public var markedMS: Int?

        public init(push: NuvioProgressPush, kind: Kind, notedAt: Date, attempts: Int = 0, bulk: Bool = false,
                    markedMS: Int? = nil) {
            self.push = push; self.kind = kind; self.notedAt = notedAt; self.attempts = attempts; self.bulk = bulk
            self.markedMS = markedMS
        }

        /// The time that decides latest-wins against another entry of the key: the mark of a series episode, else
        /// its `lastWatched`.
        public var decidingMS: Int { markedMS ?? push.lastWatched }

        enum CodingKeys: String, CodingKey { case push, kind, notedAt, attempts, markedMS }

        /// An unknown kind (newer build) reads as `progress`; a missing or broken date reads as the reference date
        /// (2001), so the next `prune` drops the entry.
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            push = try c.decode(NuvioProgressPush.self, forKey: .push)
            kind = (try? c.decodeIfPresent(Kind.self, forKey: .kind)) ?? .progress
            notedAt = (try? c.decodeIfPresent(Date.self, forKey: .notedAt)) ?? Date(timeIntervalSinceReferenceDate: 0)
            attempts = ((try? c.decodeIfPresent(Int.self, forKey: .attempts)) ?? nil) ?? 0
            bulk = false
            markedMS = (try? c.decodeIfPresent(Int.self, forKey: .markedMS)) ?? nil
        }
    }

    /// Playback entries: progress key → newest (at most `maxEntries`).
    public private(set) var playbackEntries: [String: Entry] = [:]
    /// Series episodes: progress key → newest (at most `maxBulk`); a key is in one part only. Stored under a coding
    /// key of their own, which builds before it never read (review of A8, item 3): an older build's decoder sees the
    /// playback entries only, so its `trim` (cap 200, oldest first) never evicts a playback entry for an episode.
    public private(set) var bulkEntries: [String: Entry] = [:]
    /// Last send attempt, successful or not (throttle).
    public private(set) var lastAttemptAt: Date?

    public init() {}

    enum CodingKeys: String, CodingKey { case entries, bulkEntries, lastAttemptAt }

    /// One unreadable entry is dropped, the rest stays; a missing or broken field gives its default. A key in both
    /// parts (only an edited file) stays a playback entry.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func part(_ k: CodingKeys, bulk: Bool) -> [String: Entry] {
            ((try? c.decodeIfPresent([String: Lossy<Entry>].self, forKey: k)) ?? [:]).compactMapValues { lossy in
                guard var e = lossy.value else { return nil }
                e.bulk = bulk
                return e
            }
        }
        playbackEntries = part(.entries, bulk: false)
        bulkEntries = part(.bulkEntries, bulk: true).filter { playbackEntries[$0.key] == nil }
        lastAttemptAt = (try? c.decodeIfPresent(Date.self, forKey: .lastAttemptAt)) ?? nil
    }

    /// `bulkEntries` only when there are some, so the file of a profile without a series marked watched stays as
    /// it was.
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(playbackEntries, forKey: .entries)
        if !bulkEntries.isEmpty { try c.encode(bulkEntries, forKey: .bulkEntries) }
        try c.encodeIfPresent(lastAttemptAt, forKey: .lastAttemptAt)
    }

    /// Every entry, both parts (built on each call: for counting use `count`).
    public var entries: [String: Entry] { playbackEntries.merging(bulkEntries) { playback, _ in playback } }
    public var count: Int { playbackEntries.count + bulkEntries.count }
    public var keys: Set<String> { Set(playbackEntries.keys).union(bulkEntries.keys) }
    public var isEmpty: Bool { playbackEntries.isEmpty && bulkEntries.isEmpty }

    /// The entry of a progress key, in either part.
    public func entry(_ key: String) -> Entry? { playbackEntries[key] ?? bulkEntries[key] }

    /// The progress key of a push (computed locally, never sent).
    public static func key(_ p: NuvioProgressPush) -> String {
        NuvioMapping.progressKey(contentID: p.contentID, season: p.season, episode: p.episode)
    }

    /// Queues a push under its progress key. A note with an older `lastWatched` than the queued one decides with
    /// (`Entry.decidingMS`: the mark of a queued series episode) is ignored; an equal or newer one replaces it (a
    /// queued series episode too). Beyond `maxEntries` the oldest playback notes go.
    public mutating func note(_ push: NuvioProgressPush, kind: Kind = .progress, now: Date) {
        _ = place(push, kind: kind, now: now, bulk: false, markedMS: nil)
        trim()
    }

    /// What `noteBulk` did: entries now queued from the call, and older series episodes evicted for them.
    public struct BulkResult: Equatable, Sendable {
        public var queued: Int
        public var evicted: Int
        public init(queued: Int, evicted: Int) { self.queued = queued; self.evicted = evicted }
    }

    /// The episodes of a whole series marked watched, as `.watched` entries (position = duration) with the same
    /// latest-wins rule as `note`, decided with `markedAt` (the time of the mark; the pushes carry their air instants)
    /// when given. They count against `maxBulk` only; beyond it the series episodes queued longest ago go (never a
    /// playback entry), and their number is returned.
    @discardableResult
    public mutating func noteBulk(_ pushes: [NuvioProgressPush], markedAt: Date? = nil, now: Date) -> BulkResult {
        let marked = markedAt.map(NuvioMapping.epochMS)
        var placed: [String] = []
        for p in pushes {
            if let k = place(p, kind: .watched, now: now, bulk: true, markedMS: marked) { placed.append(k) }
        }
        let evicted = trim()
        return BulkResult(queued: placed.filter { bulkEntries[$0] != nil }.count, evicted: evicted)
    }

    /// The key when the push was queued; nil when a newer one of the key is queued already.
    private mutating func place(_ push: NuvioProgressPush, kind: Kind, now: Date, bulk: Bool, markedMS: Int?) -> String? {
        var p = push
        if kind == .watched { p.position = p.duration }
        let k = Self.key(p)
        let e = Entry(push: p, kind: kind, notedAt: now, bulk: bulk, markedMS: markedMS)
        if let old = entry(k), old.decidingMS > e.decidingMS { return nil }
        if bulk { playbackEntries[k] = nil; bulkEntries[k] = e } else { bulkEntries[k] = nil; playbackEntries[k] = e }
        return k
    }

    /// Something to send, and either `force` or the last attempt is at least `interval` ago (or in the future: a clock
    /// that went back never blocks sending).
    public func isDue(now: Date, force: Bool) -> Bool {
        guard !isEmpty else { return false }
        guard !force, let last = lastAttemptAt else { return true }
        let gap = now.timeIntervalSince(last)
        return gap < 0 || gap >= Self.interval
    }

    /// One `p_entries` array of at most `maxEntries`: playback entries first, oldest `lastWatched` first; then series
    /// episodes in the order they were queued (`notedAt`, then the mark), each series by air instant (`lastWatched`),
    /// ties by key: a total order, so the same outbox always gives the same requests. What does not fit goes in a
    /// later request (`NuvioPushChain`).
    public func batch() -> [(key: String, entry: NuvioProgressPush)] {
        let first = playbackEntries.sorted { a, b in
            a.value.push.lastWatched != b.value.push.lastWatched
                ? a.value.push.lastWatched < b.value.push.lastWatched : a.key < b.key
        }.map { (key: $0.key, entry: $0.value.push) }
        guard first.count < Self.maxEntries, !bulkEntries.isEmpty else { return Array(first.prefix(Self.maxEntries)) }
        let episodes = bulkEntries.sorted { a, b in
            let x = a.value, y = b.value
            if x.notedAt != y.notedAt { return x.notedAt < y.notedAt }
            if x.decidingMS != y.decidingMS { return x.decidingMS < y.decidingMS }
            if x.push.lastWatched != y.push.lastWatched { return x.push.lastWatched < y.push.lastWatched }
            return a.key < b.key
        }.map { (key: $0.key, entry: $0.value.push) }
        return first + episodes.prefix(Self.maxEntries - first.count)
    }

    /// The account took `sent` (204). An entry replaced while the request was in flight stays.
    public mutating func confirm(_ sent: [(key: String, entry: NuvioProgressPush)], now: Date) {
        for s in sent {
            if playbackEntries[s.key]?.push == s.entry { playbackEntries[s.key] = nil }
            if bulkEntries[s.key]?.push == s.entry { bulkEntries[s.key] = nil }
        }
        lastAttemptAt = now
    }

    /// A send failed (offline, 429, 5xx …): everything stays, the throttle starts again.
    public mutating func failed(now: Date) { lastAttemptAt = now }

    /// Drops entries queued more than `maxAge` ago (series episodes too: by when they were queued, never by their
    /// air instant) and the oldest beyond the caps.
    public mutating func prune(now: Date) {
        playbackEntries = playbackEntries.filter { now.timeIntervalSince($0.value.notedAt) <= Self.maxAge }
        bulkEntries = bulkEntries.filter { now.timeIntervalSince($0.value.notedAt) <= Self.maxAge }
        trim()
    }

    /// Drops every entry of these content ids (all episodes of a series). Returns how many went.
    @discardableResult
    public mutating func remove(contentIDs: Set<String>) -> Int {
        let before = count
        playbackEntries = playbackEntries.filter { !contentIDs.contains($0.value.push.contentID) }
        bulkEntries = bulkEntries.filter { !contentIDs.contains($0.value.push.contentID) }
        return before - count
    }

    /// The account refused `sent` when sent alone. The entry (if not replaced meanwhile) counts the attempt and goes
    /// at `maxAttempts` (a series episode at `maxBulkAttempts`). Returns true when it was dropped.
    @discardableResult
    public mutating func refused(_ sent: (key: String, entry: NuvioProgressPush), now: Date) -> Bool {
        lastAttemptAt = now
        guard var e = entry(sent.key), e.push == sent.entry else { return false }
        e.attempts += 1
        let gone = e.attempts >= (e.bulk ? Self.maxBulkAttempts : Self.maxAttempts)
        if e.bulk { bulkEntries[sent.key] = gone ? nil : e } else { playbackEntries[sent.key] = gone ? nil : e }
        return gone
    }

    /// Drops the series episodes (`bulk`) of `contentID` queued at or before `notedBy` (the account refused several
    /// of them alone, review of A8, round 6, item 4); playback entries and episodes queued later stay. Returns how
    /// many went.
    @discardableResult
    public mutating func removeBulk(contentID: String, notedBy: Date) -> Int {
        let before = bulkEntries.count
        bulkEntries = bulkEntries.filter { $0.value.push.contentID != contentID || $0.value.notedAt > notedBy }
        return before - bulkEntries.count
    }

    /// Drops entries the account already has in a newer or equal state: `seen` maps a progress key to the
    /// `last_watched` (epoch ms) of a pulled row (finding 4). Compared with what is sent (`push.lastWatched`, the air
    /// instant of a series episode), as the account compares: a row it holds that is newer than the air instant wins
    /// there anyway (the accepted downside of "Ausstrahlungsdatum"). Returns how many went.
    @discardableResult
    public mutating func dropSeen(_ seen: [String: Int]) -> Int {
        let before = count
        playbackEntries = playbackEntries.filter { k, e in seen[k].map { $0 < e.push.lastWatched } ?? true }
        bulkEntries = bulkEntries.filter { k, e in seen[k].map { $0 < e.push.lastWatched } ?? true }
        return before - count
    }

    /// Entries queued under `from` (a local `tt…` id) go to `to` (the account's `content_id` of the title); on a key
    /// collision the newer one stays (`Entry.decidingMS`, finding 2). An entry keeps its part.
    public mutating func rewrite(contentID from: String, to: String, series: Bool) {
        let moving = entries.filter { $0.value.push.contentID == from && ($0.value.push.season != nil) == series }
        guard !moving.isEmpty, from != to else { return }
        for (k, var e) in moving {
            playbackEntries[k] = nil
            bulkEntries[k] = nil
            e.push.contentID = to
            e.push.videoID = NuvioMapping.videoID(contentID: to, season: e.push.season, episode: e.push.episode)
            let nk = Self.key(e.push)
            if let old = entry(nk), old.decidingMS > e.decidingMS { continue }
            playbackEntries[nk] = nil
            bulkEntries[nk] = nil
            if e.bulk { bulkEntries[nk] = e } else { playbackEntries[nk] = e }
        }
    }

    /// Sign-out or account change.
    public mutating func removeAll() {
        playbackEntries = [:]
        bulkEntries = [:]
    }

    /// The oldest notes (`notedAt`: when queued, not the air instant of a series episode) beyond `maxEntries`
    /// (playback) and beyond `maxBulk` (series episodes), each cap on its own part. Returns how many series episodes
    /// went.
    @discardableResult
    private mutating func trim() -> Int {
        func overflow(_ part: [String: Entry], cap: Int) -> [String] {
            guard part.count > cap else { return [] }
            return part.sorted { a, b in
                a.value.notedAt != b.value.notedAt ? a.value.notedAt < b.value.notedAt : a.key < b.key
            }.prefix(part.count - cap).map(\.key)
        }
        for k in overflow(playbackEntries, cap: Self.maxEntries) { playbackEntries[k] = nil }
        let gone = overflow(bulkEntries, cap: Self.maxBulk)
        for k in gone { bulkEntries[k] = nil }
        return gone.count
    }
}
