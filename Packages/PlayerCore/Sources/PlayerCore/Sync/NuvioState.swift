import Foundation

// Nuvio account sync, T6: per-profile, non-secret state (plan section 1.3), blob `nuvio-<profile uuid>.json`.
// `ProfileBlocks.belongs` matches the name, so the blob goes with its local profile; it is not part of `Backup`.
// No token, no e-mail address and no PIN or addon flag of the account in here: the profile list is read fresh on every
// pass (addendum A3).

/// A local "remove from continue watching" or "mark unwatched" (addendum A4). Pulled rows of the title that are not
/// newer than `at` are dropped, so a pull cannot bring back what the user removed. Nothing is deleted on the account.
public struct NuvioTombstone: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable {
        /// Blocks unfinished rows only; watched history still comes in (the local removal keeps history too).
        case removedFromContinue
        /// Blocks every row of the title.
        case markedUnwatched
    }

    /// Local item id of the title (`tt…` or `tmdb:N`; the series for episodes).
    public var itemID: String
    public var kind: Kind
    public var at: Date

    public init(itemID: String, kind: Kind, at: Date) {
        self.itemID = itemID; self.kind = kind; self.at = at
    }
}

/// A pulled row that waits for its title before it is merged (plan section 1.9): no tile without a title.
public struct NuvioStaged: Codable, Equatable, Sendable {
    /// Local item id the row was resolved to.
    public var itemID: String
    public var row: NuvioProgressRow?
    public var watched: NuvioWatchedItem?
    public var stagedAt: Date

    public init(itemID: String, row: NuvioProgressRow? = nil, watched: NuvioWatchedItem? = nil, stagedAt: Date) {
        self.itemID = itemID; self.row = row; self.watched = watched; self.stagedAt = stagedAt
    }

    /// Progress key of the row (a progress row and a watched item of one key are separate entries, see `id`).
    public var key: String {
        if let row { return row.progressKey }
        guard let w = watched else { return itemID }
        return NuvioMapping.progressKey(contentID: w.contentID, season: w.season, episode: w.episode)
    }

    public var id: String { (row != nil ? "p:" : "w:") + key }

    /// Epoch ms of the remote change (newest first when resolving and bounding).
    public var lastWatched: Int { row?.lastWatched ?? watched?.watchedAt ?? 0 }

    /// The row belongs to a series (an episode).
    public var isSeries: Bool {
        if let r = row { return NuvioSync.isSeries(type: r.contentType, season: r.season, episode: r.episode) }
        if let w = watched { return NuvioSync.isSeries(type: w.contentType, season: w.season, episode: w.episode) }
        return false
    }
}

/// How the account names a title the app keeps under another local id (review 2, finding 1): TMDB numbers films and
/// series separately, so the kind is part of the link.
public struct NuvioIDLink: Codable, Hashable, Sendable {
    /// Local item id (`tt…`).
    public var local: String
    /// `content_id` as the account has it (`tmdb:N`).
    public var remote: String
    public var series: Bool

    public init(local: String, remote: String, series: Bool) {
        self.local = local; self.remote = remote; self.series = series
    }
}

/// A `tmdb:N` title merged under its provisional local id `tmdb:N` that waits for its IMDb id (review 2, finding 2).
public struct NuvioPendingID: Codable, Hashable, Sendable {
    public var number: Int
    public var series: Bool
    /// Newest `last_watched` (epoch ms) seen for the title: newest titles are resolved first.
    public var lastWatched: Int
    /// Lookups that answered "no IMDb id"; at `NuvioState.maxIDAttempts` the title keeps `tmdb:N`.
    public var attempts: Int

    public init(number: Int, series: Bool, lastWatched: Int, attempts: Int = 0) {
        self.number = number; self.series = series; self.lastWatched = lastWatched; self.attempts = attempts
    }

    public var provisionalID: String { "tmdb:\(number)" }
}

/// Where a bootstrap that needs more than one pass goes on (review 2, finding 6): the cursors captured before its
/// first snapshot and the next history page.
public struct NuvioBootstrapResume: Codable, Equatable, Sendable {
    public var progressCursor: Int
    public var watchedCursor: Int
    public var nextWatchedPage: Int

    public init(progressCursor: Int, watchedCursor: Int, nextWatchedPage: Int) {
        self.progressCursor = progressCursor; self.watchedCursor = watchedCursor; self.nextWatchedPage = nextWatchedPage
    }
}

/// Result of checking the stored profile choice against a fresh `sync_pull_profiles` list (addendum A3, D3).
public enum NuvioProfileCheck: Equatable, Sendable {
    /// Sync may run. The fresh profile (nil: an account without profile rows, index 1, plan section 7.10); read
    /// `usesPrimaryAddons` from it, never from the state.
    case ok(NuvioProfile?)
    /// No Nuvio profile chosen yet.
    case notChosen
    /// No profile at the stored index any more → stop sync, "Nuvio-Profil wählen".
    case missing
    /// The index now holds another profile (other id) → stop sync, "Nuvio-Profil wählen".
    case replaced
    /// The profile is PIN-protected now (D3) → stop sync, "Profil ist PIN-geschützt".
    case pinProtected
}

/// `description`, `debugDescription` and the mirror show counts and the profile index only: no account user id,
/// no profile id, no content ids (review 2, finding 17).
public struct NuvioState: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable {
    /// Staged rows kept; beyond it the oldest go and are counted in `skipped` (never silently, finding 6). One lookup
    /// names every row of a title, so this is rows, not titles.
    public static let maxStaged = 3000
    /// "No IMDb id" answers before a `tmdb:N` title stops being looked up.
    public static let maxIDAttempts = 3
    public static let maxTombstones = 200
    public static let tombstoneMaxAge: TimeInterval = 30 * 86400

    /// Account the state belongs to (compared at sign-in; another account resets it).
    public var userID: String?
    /// Chosen account profile (1…6) and its remote `id` (addendum A3; nil for an account without profile rows).
    public var profileIndex: Int?
    public var profileID: String?
    public var progressCursor: Int?
    public var watchedCursor: Int?
    public var bootstrapDone = false
    public var lastPullAt: Date?
    /// Local item id ↔ `content_id` as the account has it (per kind), so a push uses the same key as the pulled row.
    public var remoteIDs: [NuvioIDLink] = []
    /// `tmdb:N` titles waiting for their IMDb id.
    public var pendingIDs: [NuvioPendingID] = []
    /// A bootstrap that goes on in the next pass (history beyond one pass, finding 6).
    public var bootstrapResume: NuvioBootstrapResume?
    /// Bumped by every reset and profile change; `NuvioSyncChanges.apply` replays nothing onto another generation
    /// (finding 10).
    public var generation = 0
    public var outbox = NuvioOutbox()
    public var staged: [NuvioStaged] = []
    /// Pulled rows the app could not address (other id schemes, whole-series rows), shown as a number.
    public var skipped = 0
    public var tombstones: [NuvioTombstone] = []
    /// Whole series marked watched whose episode lookup has not got through yet (review of A8, item 4).
    public var pendingSeries: [NuvioPendingSeries] = []

    public init() {}

    enum CodingKeys: String, CodingKey {
        case userID, profileIndex, profileID, progressCursor, watchedCursor, bootstrapDone, lastPullAt, remoteIDs
        case pendingIDs, bootstrapResume, generation, outbox, staged, skipped, tombstones, pendingSeries
    }

    /// Field by field: an unknown field is ignored, a missing or unreadable one takes its default, one unreadable
    /// staged row or tombstone is dropped alone.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func field<T: Decodable>(_ k: CodingKeys, _ t: T.Type) -> T? { (try? c.decodeIfPresent(T.self, forKey: k)) ?? nil }
        userID = field(.userID, String.self)
        profileIndex = field(.profileIndex, Int.self)
        profileID = field(.profileID, String.self)
        progressCursor = field(.progressCursor, Int.self)
        watchedCursor = field(.watchedCursor, Int.self)
        bootstrapDone = field(.bootstrapDone, Bool.self) ?? false
        lastPullAt = field(.lastPullAt, Date.self)
        remoteIDs = (field(.remoteIDs, [Lossy<NuvioIDLink>].self) ?? []).compactMap(\.value)
        pendingIDs = (field(.pendingIDs, [Lossy<NuvioPendingID>].self) ?? []).compactMap(\.value)
        bootstrapResume = field(.bootstrapResume, NuvioBootstrapResume.self)
        generation = field(.generation, Int.self) ?? 0
        outbox = field(.outbox, NuvioOutbox.self) ?? NuvioOutbox()
        staged = (field(.staged, [Lossy<NuvioStaged>].self) ?? []).compactMap(\.value)
        skipped = field(.skipped, Int.self) ?? 0
        tombstones = (field(.tombstones, [Lossy<NuvioTombstone>].self) ?? []).compactMap(\.value)
        pendingSeries = (field(.pendingSeries, [Lossy<NuvioPendingSeries>].self) ?? []).compactMap(\.value)
    }

    // MARK: Resets

    /// Another account signed in: nothing of the old account stays (profile choice, cursors, ids, outbox, staged
    /// rows, counter, tombstones). Review 4, item 2: removals made under the old account must not block the rows of
    /// another one. Choosing another profile of the same account (`choose`) keeps the tombstones.
    public mutating func resetForAccount(_ userID: String) {
        let next = generation + 1
        self = NuvioState()
        self.userID = userID
        generation = next
    }

    /// The book was replaced (restore): pull from scratch, keep the profile choice and the outbox.
    public mutating func resetCursors() {
        progressCursor = nil
        watchedCursor = nil
        bootstrapDone = false
        lastPullAt = nil
        bootstrapResume = nil
        generation += 1
    }

    /// The local book is gone (file missing or unreadable) while the cursors still say what was pulled: only changes
    /// would come from now on, never the history. Pull from scratch. False when there is nothing to restart.
    public mutating func restartAfterBookLoss() -> Bool {
        guard bootstrapDone || bootstrapResume != nil || progressCursor != nil || watchedCursor != nil else { return false }
        resetCursors()
        return true
    }

    /// The user picked an account profile. The same profile (index and id) changes nothing; another one starts
    /// over, so nothing meant for the old profile is pushed into the new one.
    public mutating func choose(_ profile: NuvioProfile) {
        let id = profile.id.isEmpty ? nil : profile.id
        if profileIndex == profile.profileIndex, profileID == id { return }
        let keep = (userID, tombstones, generation + 1)
        self = NuvioState()
        (userID, tombstones, generation) = keep
        profileIndex = profile.profileIndex
        profileID = id
    }

    /// Back to "Nuvio-Profil wählen" (mismatch or PIN, A3/D3). The rest stays until another profile is chosen.
    public mutating func clearProfile() {
        profileIndex = nil
        profileID = nil
    }

    /// "Abmelden": everything not sent yet goes, so a later sign-in never sends what was queued before it: the outbox
    /// (playback entries and series episodes) and the whole-series marks whose lookup is still to retry (review of
    /// A8, round 6, item 1). Profile choice, cursors, ids and tombstones stay. True when something went (the state
    /// then needs a write). A refused renewal ("Sitzung abgelaufen") keeps both, as it keeps the outbox.
    @discardableResult
    public mutating func clearForSignOut() -> Bool {
        guard !outbox.isEmpty || !pendingSeries.isEmpty else { return false }
        outbox.removeAll()
        pendingSeries.removeAll()
        return true
    }

    // MARK: Profile check (A3, D3)

    /// Checks the stored choice against a fresh profile list.
    public func matches(_ remote: [NuvioProfile]) -> NuvioProfileCheck {
        guard let index = profileIndex else { return .notChosen }
        guard let p = remote.first(where: { $0.profileIndex == index }) else {
            // An account without profile rows: only the guessed index 1 without an id works (plan section 7.10).
            return remote.isEmpty && index == 1 && profileID == nil ? .ok(nil) : .missing
        }
        if let id = profileID, !p.id.isEmpty, p.id != id { return .replaced }
        if p.pinEnabled { return .pinProtected }
        return .ok(p)
    }

    // MARK: Staged rows

    /// Keeps a row until its title is known. Same row again: the newer stays. Beyond `maxStaged` the oldest
    /// (`lastWatched`) go; they are added to `skipped` and their number is returned (finding 6).
    @discardableResult
    public mutating func stage(_ s: NuvioStaged) -> Int { stage(contentsOf: [s]) }

    /// `stage(_:)` for each row in order, with the same result (rows, order, `skipped`, return value) as the
    /// row-by-row way, in about linear time (review 4, item 3): a pass can stage thousands of rows, and a per-row
    /// search or a table rebuilt after every replaced or dropped row made that quadratic.
    @discardableResult
    public mutating func stage(contentsOf rows: [NuvioStaged]) -> Int {
        var work = 0
        return stage(contentsOf: rows, limit: Self.maxStaged, work: &work)
    }

    /// How the row-by-row way behaves, and how this follows it without its cost:
    /// - A row whose id is staged replaces it unless the staged one is newer; the replacement goes to the end.
    ///   Here every row gets a new slot (slots only grow, so slot order is list order) and the old slot is emptied.
    /// - Beyond `limit` the whole list is sorted newest first (`lastWatched` descending, then `id` ascending; ids are
    ///   unique, so the order is total) and the tail goes. Here a heap of the live slots, built at the first overflow,
    ///   yields the rows that sort last; the sort itself happens once, at the end: rows in slots up to the last overflow
    ///   are in key order, the rows added after it follow in slot order.
    /// `work` counts the basic steps (tests bound it).
    mutating func stage(contentsOf rows: [NuvioStaged], limit: Int, work: inout Int) -> Int {
        guard !rows.isEmpty else { return 0 }
        var slotOf: [String: Int] = [:]
        slotOf.reserveCapacity(staged.count + rows.count)
        for (i, s) in staged.enumerated() {
            work += 1
            // Two stored rows with one id (only an edited file): the row-by-row way, which takes the first one.
            guard slotOf.updateValue(i, forKey: s.id) == nil else { return stageOneByOne(rows, limit: limit, work: &work) }
        }
        var slots: [NuvioStaged?] = staged
        var live = staged.count
        var heap: StagedHeap?
        var sortedThrough = -1
        var dropped = 0
        for s in rows {
            work += 1
            let id = s.id
            if let i = slotOf[id], let old = slots[i] {
                if old.lastWatched > s.lastWatched { continue }
                slots[i] = nil
                live -= 1
            }
            slots.append(s)
            live += 1
            slotOf[id] = slots.count - 1
            heap?.push(StagedHeap.Item(last: s.lastWatched, id: id, slot: slots.count - 1), work: &work)
            guard live > limit else { continue }
            if heap == nil {
                heap = StagedHeap(slots.indices.compactMap { i in
                    slots[i].map { StagedHeap.Item(last: $0.lastWatched, id: $0.id, slot: i) }
                }, work: &work)
            }
            while live > limit, let out = heap?.pop(work: &work) {
                guard slots[out.slot] != nil else { continue }
                slots[out.slot] = nil
                slotOf[out.id] = nil
                live -= 1
                dropped += 1
            }
            sortedThrough = slots.count - 1
        }
        work += slots.count
        if sortedThrough < 0 {
            staged = slots.compactMap { $0 }
        } else {
            let head = slots[...sortedThrough].compactMap { $0 }.map { (last: $0.lastWatched, id: $0.id, row: $0) }
                .sorted { a, b in
                    work += 1
                    return a.last != b.last ? a.last > b.last : a.id < b.id
                }
                .map(\.row)
            staged = head + slots[(sortedThrough + 1)...].compactMap { $0 }
        }
        skipped += dropped
        return dropped
    }

    /// The row-by-row way (first index of an id, full sort at every overflow).
    private mutating func stageOneByOne(_ rows: [NuvioStaged], limit: Int, work: inout Int) -> Int {
        var dropped = 0
        for s in rows {
            work += staged.count
            if let i = staged.firstIndex(where: { $0.id == s.id }) {
                if staged[i].lastWatched > s.lastWatched { continue }
                staged.remove(at: i)
            }
            staged.append(s)
            guard staged.count > limit else { continue }
            staged.sort { $0.lastWatched != $1.lastWatched ? $0.lastWatched > $1.lastWatched : $0.id < $1.id }
            let n = staged.count - limit
            staged.removeLast(n)
            skipped += n
            dropped += n
        }
        return dropped
    }

    /// The row was merged (or given up).
    public mutating func unstage(_ s: NuvioStaged) { staged.removeAll { $0.id == s.id } }

    // MARK: Ids (findings 1, 2)

    /// `content_id` of a local item id for a push (the local id itself when no link is known).
    public func remoteID(local: String, series: Bool) -> String {
        remoteIDs.first { $0.local == local && $0.series == series }?.remote ?? local
    }

    /// Local item id of a `content_id` of this kind, when a link is known. Several: the smallest (deterministic).
    public func localID(remote: String, series: Bool) -> String? {
        remoteIDs.filter { $0.remote == remote && $0.series == series }.map(\.local).min()
    }

    /// Adds or replaces the link of `(remote, series)`.
    public mutating func link(_ l: NuvioIDLink) {
        remoteIDs.removeAll { ($0.remote == l.remote && $0.series == l.series) || ($0.local == l.local && $0.series == l.series) }
        remoteIDs.append(l)
    }

    /// Notes a provisional `tmdb:N` title (newest `lastWatched` kept, attempts kept).
    public mutating func notePending(_ p: NuvioPendingID) {
        if let i = pendingIDs.firstIndex(where: { $0.number == p.number && $0.series == p.series }) {
            pendingIDs[i].lastWatched = max(pendingIDs[i].lastWatched, p.lastWatched)
        } else {
            pendingIDs.append(NuvioPendingID(number: p.number, series: p.series, lastWatched: p.lastWatched))
        }
    }

    // MARK: Tombstones (A4)

    /// Records a local removal; it replaces an older tombstone of the title. Pending pushes of the title go too
    /// (they would put back what the user just removed), and a series lookup still to retry. Beyond `maxTombstones`
    /// the oldest go.
    public mutating func tombstone(itemID: String, kind: NuvioTombstone.Kind, at: Date) {
        tombstones.removeAll { $0.itemID == itemID }
        tombstones.append(NuvioTombstone(itemID: itemID, kind: kind, at: at))
        let remote = remoteIDs.filter { $0.local == itemID }.map(\.remote)
        outbox.remove(contentIDs: Set([itemID] + remote))
        let linked = Set([itemID] + remote + remoteIDs.filter { $0.remote == itemID }.map(\.local))
        pendingSeries.removeAll { linked.contains($0.itemID) }
        guard tombstones.count > Self.maxTombstones else { return }
        tombstones.sort { $0.at != $1.at ? $0.at < $1.at : $0.itemID < $1.itemID }
        tombstones.removeFirst(tombstones.count - Self.maxTombstones)
    }

    /// Filters pulled entries with the tombstones (call before `ProgressBook.merge(nuvio:)`). A row not newer than
    /// its title's tombstone is dropped (a `removedFromContinue` one lets finished rows pass); a strictly newer row
    /// passes and clears the tombstone. All rows are judged against the tombstones as they were before the call.
    public mutating func filterPulled(_ pulled: [NuvioProgressEntry]) -> [NuvioProgressEntry] {
        guard !tombstones.isEmpty else { return pulled }
        let byItem = Dictionary(tombstones.map { ($0.itemID, $0) }) { a, b in a.at >= b.at ? a : b }
        var cleared = Set<String>()
        let out = pulled.filter { e in
            // Both ids of a title (finding 2): a row under `tmdb:N` meets a tombstone under its linked `tt…`.
            let series = e.season != nil || ContentKind.isEpisodic(type: e.item.type)
            let other = localID(remote: e.item.id, series: series)
            let episode = other.flatMap { o in e.season.flatMap { s in e.episode.map { "\(o):\(s):\($0)" } } }
            // The title and one of its episodes can both be marked: each has its say.
            let marks = [byItem[e.item.id] ?? other.flatMap { byItem[$0] }, byItem[e.id] ?? episode.flatMap { byItem[$0] }]
            return marks.compactMap { $0 }.allSatisfy { t in
                if e.updated > t.at { cleared.insert(t.itemID); return true }
                return t.kind == .removedFromContinue && Self.isFinished(e)
            }
        }
        if !cleared.isEmpty { tombstones.removeAll { cleared.contains($0.itemID) } }
        return out
    }

    /// True when the tombstone of `itemID` blocks a local entry with this time and state (used when entries move to
    /// another id, finding 2).
    func blocks(itemID: String, updated: Date, finished: Bool) -> Bool {
        guard let t = tombstones.filter({ $0.itemID == itemID }).max(by: { $0.at < $1.at }) else { return false }
        if updated > t.at { return false }
        return !(t.kind == .removedFromContinue && finished)
    }

    /// Drops tombstones older than `tombstoneMaxAge` and prunes the outbox.
    public mutating func prune(now: Date) {
        tombstones.removeAll { now.timeIntervalSince($0.at) > Self.tombstoneMaxAge }
        outbox.prune(now: now)
    }

    static func isFinished(_ e: NuvioProgressEntry) -> Bool {
        e.watched || ProgressBook.nuvioFinished(position: e.position, duration: e.duration)
    }
}

extension NuvioState {
    public var description: String {
        "NuvioState(profileIndex: \(profileIndex.map(String.init) ?? "nil"), bootstrapDone: \(bootstrapDone), "
            + "outbox: \(outbox.count), staged: \(staged.count), skipped: \(skipped), "
            + "tombstones: \(tombstones.count), pendingIDs: \(pendingIDs.count))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror {
        Mirror(self, children: ["profileIndex": profileIndex as Any, "bootstrapDone": bootstrapDone,
                                "outbox": outbox.count, "staged": staged.count, "skipped": skipped,
                                "tombstones": tombstones.count], displayStyle: .struct)
    }
}

/// The staged rows by the order they leave in at an overflow: the one that sorts last (oldest `lastWatched`, then the
/// largest id) on top (review 4, item 3).
private struct StagedHeap {
    struct Item {
        var last: Int
        var id: String
        var slot: Int
    }

    private var items: [Item]

    init(_ items: [Item], work: inout Int) {
        self.items = items
        var i = items.count / 2 - 1
        while i >= 0 {
            siftDown(i, work: &work)
            i -= 1
        }
    }

    static func before(_ a: Item, _ b: Item) -> Bool { a.last != b.last ? a.last < b.last : a.id > b.id }

    mutating func push(_ x: Item, work: inout Int) {
        items.append(x)
        var i = items.count - 1
        while i > 0 {
            work += 1
            let parent = (i - 1) / 2
            guard Self.before(items[i], items[parent]) else { return }
            items.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop(work: inout Int) -> Item? {
        guard !items.isEmpty else { return nil }
        items.swapAt(0, items.count - 1)
        let top = items.removeLast()
        if !items.isEmpty { siftDown(0, work: &work) }
        return top
    }

    private mutating func siftDown(_ start: Int, work: inout Int) {
        var i = start
        while true {
            work += 1
            let l = 2 * i + 1, r = l + 1
            var m = i
            if l < items.count, Self.before(items[l], items[m]) { m = l }
            if r < items.count, Self.before(items[r], items[m]) { m = r }
            if m == i { return }
            items.swapAt(i, m)
            i = m
        }
    }
}

/// Reads and writes `nuvio-<profile uuid>.json`.
public struct NuvioStateStore: Sendable {
    public let storage: BlobStorage
    public init(storage: BlobStorage) { self.storage = storage }

    public static func name(_ profile: UUID) -> String { "nuvio-\(profile.uuidString).json" }

    /// Missing file: empty state. An unreadable file is kept as `<name>.unreadable.bak` (file only, `.bak`) before the
    /// empty state goes back, and `failed` is called (the next pass starts over).
    public func load(_ profile: UUID, failed: (() -> Void)? = nil) -> NuvioState {
        guard let d = storage.read(Self.name(profile)) else { return NuvioState() }
        if let s = try? JSONDecoder().decode(NuvioState.self, from: d) { return s }
        try? storage.write(Self.name(profile) + ".unreadable.bak", d)
        failed?()
        return NuvioState()
    }

    /// Default date coding keeps sub-seconds, so an outbox entry compares equal after a reload.
    public func save(_ s: NuvioState, profile: UUID) throws {
        try storage.write(Self.name(profile), try JSONEncoder().encode(s))
    }

    public func remove(_ profile: UUID) { storage.remove(Self.name(profile)) }
}
