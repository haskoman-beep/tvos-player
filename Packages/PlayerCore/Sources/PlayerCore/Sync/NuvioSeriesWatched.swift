import Foundation

/// Owner decision 30 Nov 2026 ("Ja, alle Folgen senden"): a whole series marked watched from its tile goes to the
/// account as one `.watched` entry per aired episode, position = duration, through the same push as every other entry
/// (`sync_push_watch_progress`). The episodes come from one metadata request for the series (the single-flight lookup of
/// addendum A8); a series with nothing plausible to send queues nothing, counted in the log.
///
/// Episode rule: season ≥ 1 and episode ≥ 1 (specials and episode 0 are left out), one entry per (season, episode),
/// and aired: a plausible `released` date at or before now, or no plausible date while a later episode in
/// (season, episode) order has a plausible date at or before now (a gap in the dates is filled; an undated tail,
/// usually announced episodes, is not). A date before `earliestAired` (a placeholder such as 0001-01-01, or the epoch
/// itself) counts as no date. Length: the episode's own runtime, else the series' typical runtime.
///
/// Already watched episodes are sent again: the push is an upsert where the newest `last_watched` wins, and the book
/// cannot tell which finished episodes the account already has (a local one may never have gone out).
///
/// Owner decision 30 Nov 2026 ("Ausstrahlungsdatum"): each episode goes out with its air instant as `last_watched`,
/// not the time of the mark. The account's progress snapshot holds only the newest 200 rows; a long series stamped
/// with the mark time would push every older in-progress title out of it for other devices and fresh sign-ins. An
/// episode without a plausible date of its own takes the one of the nearest earlier dated episode, else of the nearest
/// later one; the time is never later than the mark, and an episode that aired after the mark is not sent at all. Accepted: a newer row the account already holds for an episode
/// (a progress row) stays the newer one there. Everything local (the book's marker, the latest-wins decisions in the
/// outbox, tombstones) keeps deciding with the mark time; the air instant is only what is sent.
public enum NuvioSeriesWatched {
    /// One aired episode, its runtime in minutes (nil: none plausible in the meta) and the instant it aired (its own
    /// plausible `released`, else a neighbour's; nil: no plausible date in the list at all). Not yet clamped to the
    /// time of the mark (`noteLookedUpSeries` does that).
    public struct Episode: Equatable, Sendable {
        public var season: Int
        public var episode: Int
        public var minutes: Int?
        public var aired: Date?
    }

    /// The first plausible air instant, 1970-01-02T00:00:00Z (review of A8, round 6, item 2). A date before it is
    /// taken as no date at all (placeholders such as 0001-01-01, 1900-01-01 or 1970-01-01T00:00:00Z): it neither
    /// counts as aired nor pulls undated episodes before it in, the gap rule decides, and its time comes from a
    /// neighbour. Every instant sent is at or after it, so `last_watched` is always a positive epoch ms. Accepted: a
    /// series that aired entirely before 1970 has no plausible date and is not sent (counted "ohne
    /// Ausstrahlungsdatum").
    public static let earliestAired = Date(timeIntervalSince1970: 86_400)

    /// What to do with a marked entry.
    public enum Start: Equatable, Sendable {
        /// Look up the series' episodes (`noteLookedUpSeries` afterwards).
        case lookup
        /// The account cannot address the series id: nothing queued, counted in the log.
        case notAddressable
        /// No account profile chosen: nothing at all (as for every other entry).
        case notChosen
    }

    /// A whole-series marker: finished, no episode, an episodic type.
    public static func isSeriesMarker(_ e: WatchProgress) -> Bool {
        e.finished && e.season == nil && e.episode == nil && ContentKind.isEpisodic(type: e.item.type)
    }

    /// nil when the other paths decide: `wholeSeries` false, or `e` not a whole-series marker. Only the tile action
    /// that marks a whole series passes `wholeSeries`; the shape of the entry alone cannot tell it apart from a stop
    /// from 80 % of a quick play that ran as a film while the tile's type is episodic ("anime", "*.series"), and that
    /// must never queue every episode of a series (review of A8, item 1).
    public static func start(_ e: WatchProgress, wholeSeries: Bool, state: NuvioState) -> Start? {
        guard wholeSeries, isSeriesMarker(e) else { return nil }
        guard state.profileIndex != nil else { return .notChosen }
        return state.noteLocalAllowed(e) ? .lookup : .notAddressable
    }

    /// The aired episodes of the meta by the rule above, in (season, episode) order, each with its air instant: its
    /// own plausible date (not before `earliestAired`), else the one of the nearest earlier such episode in the list,
    /// else of the nearest later one.
    public static func episodes(meta: MetaDetail?, now: Date) -> [Episode] {
        guard let meta, let videos = meta.videos else { return [] }
        let series = NuvioWatchedLength.minutes(meta.runtime)
        let parse = DateParser()
        var seen = Set<[Int]>()
        var all: [(episode: Episode, aired: Bool?)] = []
        for v in videos {
            guard let s = v.season, let e = v.episode, s >= 1, e >= 1, seen.insert([s, e]).inserted else { continue }
            let date = v.released.flatMap { parse($0.trimmingCharacters(in: .whitespaces)) }
                .flatMap { $0 >= earliestAired ? $0 : nil }
            let own = date.flatMap { $0 <= now ? $0 : nil }
            all.append((Episode(season: s, episode: e, minutes: NuvioWatchedLength.minutes(v.runtime) ?? series,
                                aired: own),
                        date.map { $0 <= now }))
        }
        all.sort { ($0.episode.season, $0.episode.episode) < ($1.episode.season, $1.episode.episode) }
        var out: [Episode] = []
        var airedLater = false
        for x in all.reversed() {
            switch x.aired {
            case true?: out.append(x.episode); airedLater = true
            case false?: break
            case nil: if airedLater { out.append(x.episode) }
            }
        }
        out.reverse()
        // Neighbours: the nearest earlier own date first (carried forward), then the nearest later one for a head of
        // the list without one (carried backward).
        var earlier: Date?
        for i in out.indices {
            if let d = out[i].aired { earlier = d } else { out[i].aired = earlier }
        }
        var later: Date?
        for i in out.indices.reversed() {
            if let d = out[i].aired { later = d } else { out[i].aired = later }
        }
        return out
    }

    /// Episodes of the meta (season ≥ 1, episode ≥ 1, once each) with a readable date before `earliestAired`: what
    /// a lookup without any aired episode counts as "ohne Ausstrahlungsdatum" (a series from before 1970).
    public static func implausiblyDated(meta: MetaDetail?) -> Int {
        guard let meta, let videos = meta.videos else { return 0 }
        let parse = DateParser()
        var seen = Set<[Int]>()
        var n = 0
        for v in videos {
            guard let s = v.season, let e = v.episode, s >= 1, e >= 1, seen.insert([s, e]).inserted,
                  let d = v.released.flatMap({ parse($0.trimmingCharacters(in: .whitespaces)) }),
                  d < earliestAired else { continue }
            n += 1
        }
        return n
    }

    /// Log line of a series lookup: counts only.
    public static func logLine(_ r: NuvioSeriesWatchedResult) -> String {
        switch r.outcome {
        case .queued:
            var parts = ["nuvio: gesehen ganze Serie", "\(r.queued) Folgen vorgemerkt"]
            if r.noLength > 0 { parts.append("\(r.noLength) ohne Laufzeit") }
            if r.noDate > 0 { parts.append("\(r.noDate) ohne Ausstrahlungsdatum") }
            if r.evicted > 0 { parts.append("\(r.evicted) ältere Serienfolgen verdrängt") }
            return parts.joined(separator: " · ")
        case .noLength:
            let noDate = r.noDate > 0 ? " · \(r.noDate) ohne Ausstrahlungsdatum" : ""
            return "nuvio: gesehen ganze Serie ohne Laufzeit · \(r.noLength) Folgen\(noDate) · 1 übersprungen"
        case .noDate:
            return "nuvio: gesehen ganze Serie ohne Ausstrahlungsdatum · \(r.noDate) Folgen · 1 übersprungen"
        case .noEpisodes: return "nuvio: gesehen ganze Serie ohne Folgenliste · 1 übersprungen"
        case .unreachable: return "nuvio: gesehen ganze Serie, Folgenliste nicht erreichbar · 1 später erneut"
        case .tooMany:
            return "nuvio: gesehen ganze Serie · \(r.episodes) Folgen, mehr als \(NuvioOutbox.maxBulk) · 1 übersprungen"
        case .dropped: return "nuvio: gesehen ganze Serie inzwischen geändert · 1 verworfen"
        }
    }

    /// Log line for `Start.notAddressable`.
    public static let notAddressableLine = "nuvio: gesehen ganze Serie ohne Kontokennung · 1 übersprungen"

    /// Log line of the series looked up again in a full pass (`NuvioState.seriesRetries`).
    public static func retryLine(_ n: Int) -> String { "nuvio: ganze Serie erneut nachschlagen · \(n)" }

    /// Review of A8, item 4: pending whole-series marks kept per profile (the oldest go beyond it).
    public static let maxPending = 20
    /// A pending mark older than this goes.
    public static let pendingMaxAge: TimeInterval = 7 * 86400
    /// Lookups of pending marks in one full pass.
    public static let retriesPerPass = 2
    /// Lookups of one pending mark handed out again by full passes, after the lookup at the mark (a `tmdb:N` series
    /// without an IMDb id never resolves): at most 6, so at most 7 lookups in all. Then it stays without lookups
    /// until it ages out (`pendingMaxAge`), so a lookup still running that ends unreachable cannot note it again
    /// with a fresh count (review of A8, round 7, item 2).
    public static let maxRetries = 6
    /// A pending mark is looked up again at the earliest this long after it was noted or last tried (a lookup
    /// started at the mark may still run).
    public static let retryGap: TimeInterval = 5 * 60

    /// `ISODate.parse` with formatters of its own: the shared ones of `ISODate` are not safe to use from two threads
    /// at once (seen as a crash on Linux), and a series list can be thousands of dates. The usual forms
    /// (`yyyy-MM-dd`, `yyyy-MM-ddTHH:mm:ss[.fff]Z`) are read by hand (`fastDate`): the formatters took about 60 µs
    /// a date on Linux, 3000 episodes about 0.2 s on the main actor (review of A8, item 5). Anything else goes to the
    /// formatters, made on first use.
    private final class DateParser {
        private var formatters: (fractional: ISO8601DateFormatter, internet: ISO8601DateFormatter,
                                 fullDate: ISO8601DateFormatter)?

        func callAsFunction(_ s: String) -> Date? {
            if let d = NuvioSeriesWatched.fastDate(s) { return d }
            let f = formatters ?? Self.make()
            formatters = f
            return f.fractional.date(from: s) ?? f.internet.date(from: s) ?? f.fullDate.date(from: String(s.prefix(10)))
        }

        private static func make() -> (fractional: ISO8601DateFormatter, internet: ISO8601DateFormatter,
                                       fullDate: ISO8601DateFormatter) {
            let fractional = ISO8601DateFormatter(), internet = ISO8601DateFormatter(), fullDate = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            internet.formatOptions = [.withInternetDateTime]
            fullDate.formatOptions = [.withFullDate]
            return (fractional, internet, fullDate)
        }
    }

    /// `yyyy-MM-dd` (midnight UTC) or `yyyy-MM-ddTHH:mm:ss` with an optional fraction and `Z`, as the formatters read
    /// them; nil for every other form (an offset, a missing part, an impossible date or time), which the formatters
    /// then decide.
    static func fastDate(_ s: String) -> Date? {
        let u = Array(s.utf8)
        func digits(_ at: Int, _ n: Int) -> Int? {
            guard at + n <= u.count else { return nil }
            var v = 0
            for b in u[at..<(at + n)] {
                guard b >= 48, b <= 57 else { return nil }
                v = v * 10 + Int(b - 48)
            }
            return v
        }
        guard u.count >= 10, let y = digits(0, 4), u[4] == 45, let mo = digits(5, 2), u[7] == 45, let d = digits(8, 2),
              (1...12).contains(mo), d >= 1 else { return nil }
        let leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
        let monthDays = [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
        guard d <= monthDays[mo - 1] else { return nil }
        var seconds = 0.0
        if u.count > 10 {
            guard u.count >= 20, u[10] == 84, let h = digits(11, 2), u[13] == 58, let mi = digits(14, 2), u[16] == 58,
                  let se = digits(17, 2), h < 24, mi < 60, se < 60 else { return nil }
            var i = 19
            var fraction = 0.0
            if u[i] == 46 {
                i += 1
                var scale = 0.1
                let first = i
                while i < u.count, u[i] >= 48, u[i] <= 57 {
                    fraction += Double(u[i] - 48) * scale
                    scale /= 10
                    i += 1
                }
                guard i > first else { return nil }
            }
            guard i == u.count - 1, u[i] == 90 else { return nil }
            seconds = Double(h * 3600 + mi * 60 + se) + fraction
        }
        // Days since 1970-01-01 of a proleptic Gregorian date (H. Hinnant's days_from_civil).
        let yy = mo <= 2 ? y - 1 : y
        let era = (yy >= 0 ? yy : yy - 399) / 400
        let yoe = yy - era * 400
        let doy = (153 * (mo + (mo > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        let days = era * 146_097 + doe - 719_468
        return Date(timeIntervalSince1970: Double(days) * 86400 + seconds)
    }
}

/// What became of a looked-up whole series (counts for the log).
public struct NuvioSeriesWatchedResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Episodes are in the outbox (`queued`); `noLength` aired ones had no plausible runtime, `noDate` no
        /// plausible air instant (own or a neighbour's).
        case queued
        /// Aired episodes, none sendable, at least one for want of a runtime (`noLength`, `noDate`): nothing queued.
        case noLength
        /// Aired episodes, all with a runtime, none with a plausible air instant (`noDate`), or no aired episode while
        /// `noDate` episodes carry a date before `NuvioSeriesWatched.earliestAired` (a series from before 1970):
        /// nothing queued.
        case noDate
        /// No aired episode in the meta: nothing queued.
        case noEpisodes
        /// No meta (offline, timeout, no IMDb id yet): nothing queued, retried in a later full pass
        /// (`NuvioState.pendingSeries`).
        case unreachable
        /// More aired episodes (`episodes`) than `NuvioOutbox.maxBulk`: nothing queued.
        case tooMany
        /// The mark is gone, the profile choice changed or the series cannot go out: nothing queued.
        case dropped
    }

    public var outcome: Outcome
    public var queued: Int
    public var noLength: Int
    /// Aired episodes with a runtime but no plausible air instant (`NuvioSeriesWatched.earliestAired`).
    public var noDate: Int
    /// Older series episodes the outbox gave up for these (`NuvioOutbox.maxBulk`).
    public var evicted: Int
    public var episodes: Int

    public init(outcome: Outcome, queued: Int = 0, noLength: Int = 0, noDate: Int = 0, evicted: Int = 0,
                episodes: Int = 0) {
        self.outcome = outcome; self.queued = queued; self.noLength = noLength; self.noDate = noDate
        self.evicted = evicted; self.episodes = episodes
    }
}

extension NuvioState {
    /// After the series lookup for `marked` (taken from the book when the user marked it): queues every aired
    /// episode as `.watched` with its length, under the account's id of the series, when the profile choice is the
    /// one of the mark (`generation`), the book still holds the same marker (`current`) and no removal came after it.
    /// "Aired" is judged at the time of the mark, not at the lookup (review of A8, round 6, item 3): a lookup retried
    /// days later sends no episode that aired after the mark. Each goes out with its air instant as `last_watched`
    /// (at most the time of the mark); the outbox keeps the time of the mark beside it for every local latest-wins
    /// decision. The marker in the book is not touched.
    ///
    /// Review of A8, item 4: no meta (`unreachable`), or no marker at the id any more while nothing removed it (a
    /// re-key to the IMDb id while the lookup ran), keeps the mark in `pendingSeries` for a later full pass; every
    /// other outcome settles it there.
    @discardableResult
    public mutating func noteLookedUpSeries(_ marked: WatchProgress, current: WatchProgress?, meta: MetaDetail?,
                                            generation: Int, now: Date) -> NuvioSeriesWatchedResult {
        guard generation == self.generation else { return .init(outcome: .dropped) }
        guard NuvioSeriesWatched.isSeriesMarker(marked), noteLocalAllowed(marked),
              !blocks(itemID: marked.item.id, updated: marked.updated, finished: true),
              !blocks(itemID: marked.id, updated: marked.updated, finished: true) else {
            forgetPendingSeries(marked.item.id)
            return .init(outcome: .dropped)
        }
        guard NuvioWatchedLength.stillMarked(marked, current: current) else {
            // Gone without a removal: a re-key, or the book of another profile not read; the retry looks again.
            // Changed (unfinished, marked again later): that state decides, the pending mark stays as it is.
            if current == nil { notePendingSeries(marked, now: now) }
            return .init(outcome: .dropped)
        }
        guard meta != nil else {
            notePendingSeries(marked, now: now)
            return .init(outcome: .unreachable)
        }
        forgetPendingSeries(marked.item.id)
        let episodes = NuvioSeriesWatched.episodes(meta: meta, now: min(now, marked.updated))
        guard !episodes.isEmpty else {
            // Nothing counts as aired: a list whose only dates are implausible (before 1970) says so in the log.
            let undated = NuvioSeriesWatched.implausiblyDated(meta: meta)
            return undated > 0 ? .init(outcome: .noDate, noDate: undated) : .init(outcome: .noEpisodes)
        }
        guard episodes.count <= NuvioOutbox.maxBulk else { return .init(outcome: .tooMany, episodes: episodes.count) }
        let contentID = remoteID(local: marked.item.id, series: true)
        var pushes: [NuvioProgressPush] = []
        var noLength = 0, noDate = 0
        for ep in episodes {
            guard let m = ep.minutes else { noLength += 1; continue }
            guard let aired = ep.aired.map({ min($0, marked.updated) }),
                  aired >= NuvioSeriesWatched.earliestAired else { noDate += 1; continue }
            let seconds = Double(m * 60)
            let e = WatchProgress(id: NuvioMapping.localProgressID(itemID: marked.item.id, season: ep.season,
                                                                   episode: ep.episode),
                                  item: marked.item, season: ep.season, episode: ep.episode, position: seconds,
                                  duration: seconds, updated: aired, finished: true)
            if let p = NuvioMapping.push(e, contentID: contentID) { pushes.append(p) } else { noLength += 1 }
        }
        guard !pushes.isEmpty else {
            return .init(outcome: noLength == 0 ? .noDate : .noLength, noLength: noLength, noDate: noDate)
        }
        let r = outbox.noteBulk(pushes, markedAt: marked.updated, now: now)
        return .init(outcome: .queued, queued: r.queued, noLength: noLength, noDate: noDate, evicted: r.evicted)
    }
}

/// Series episodes beyond one push request: the app runs one more push pass, from the live state, so an un-mark in
/// between holds for everything not sent yet.
public enum NuvioPushChain {
    /// Log reason of a chained pass (`NuvioPassRequest.reason` in the app).
    public static let reason = "folgen"
    /// Wait before a chained pass (review of A8, round 6, item 5), so 3000 episodes (15 passes of two requests) do
    /// not go out back to back. Cancellable; session and profile are checked after it as before every pass.
    public static let pause: Duration = .seconds(2)

    /// True for a pass that waits `pause` first: one requested by the chain (a merged full pass keeps its own reason
    /// and does not wait).
    public static func pausesBefore(reason r: String) -> Bool { r == reason }

    /// True after a pass that sent a full request without a refusal, when entries still wait beyond the held ones
    /// (`NuvioSyncSummary.pushHeld`: a series or episode under a strike waits for its hold, not for a chained pass)
    /// and the stored outbox shrank (so a pass whose result was not stored cannot repeat itself).
    public static func another(outcome: NuvioSyncOutcome, summary: NuvioSyncSummary, waitingBefore: Int,
                               waitingAfter: Int) -> Bool {
        guard outcome == .ok || outcome == .partial, summary.pushError == nil,
              summary.pushed >= NuvioOutbox.maxEntries else { return false }
        return waitingAfter > summary.pushHeld && waitingAfter < waitingBefore
    }
}

/// A whole series marked watched whose episode lookup has not got through (review of A8, item 4). Only in the
/// profile's state file; log lines carry counts only.
public struct NuvioPendingSeries: Codable, Equatable, Sendable {
    /// Local item id of the series (the marker's id).
    public var itemID: String
    /// When the mark was noted (for `NuvioSeriesWatched.pendingMaxAge`).
    public var notedAt: Date
    /// When it was noted or last handed out for a lookup (for `NuvioSeriesWatched.retryGap`).
    public var triedAt: Date
    /// Lookups handed out for it in full passes (not counting the one at the mark; at most
    /// `NuvioSeriesWatched.maxRetries`).
    public var retries: Int

    public init(itemID: String, notedAt: Date, triedAt: Date, retries: Int = 0) {
        self.itemID = itemID; self.notedAt = notedAt; self.triedAt = triedAt; self.retries = retries
    }
}

extension NuvioState {
    /// Notes a whole-series mark until its lookup settles (at the mark, and when a lookup did not get through). One
    /// per series: a known one keeps its dates and count, except a known one without lookups left
    /// (`maxRetries`) for a mark made after it was noted (the series marked again): that one starts over. Beyond
    /// `maxPending` those without lookups left go first, then the oldest.
    public mutating func notePendingSeries(_ marked: WatchProgress, now: Date) {
        if let i = pendingSeries.firstIndex(where: { $0.itemID == marked.item.id }) {
            let known = pendingSeries[i]
            guard known.retries >= NuvioSeriesWatched.maxRetries, marked.updated > known.notedAt else { return }
            pendingSeries.remove(at: i)
        }
        pendingSeries.append(NuvioPendingSeries(itemID: marked.item.id, notedAt: now, triedAt: now))
        guard pendingSeries.count > NuvioSeriesWatched.maxPending else { return }
        // Marks without lookups left go first, so they cannot push out one that still has some.
        let spent = { (p: NuvioPendingSeries) in p.retries >= NuvioSeriesWatched.maxRetries }
        pendingSeries.sort {
            if spent($0) != spent($1) { return spent($0) }
            return $0.notedAt != $1.notedAt ? $0.notedAt < $1.notedAt : $0.itemID < $1.itemID
        }
        pendingSeries.removeFirst(pendingSeries.count - NuvioSeriesWatched.maxPending)
    }

    /// The lookup of the series settled (queued, nothing to queue, or dropped for good).
    public mutating func forgetPendingSeries(_ itemID: String) {
        let linked = Set([itemID] + remoteIDs.filter { $0.local == itemID && $0.series }.map(\.remote))
        pendingSeries.removeAll { linked.contains($0.itemID) }
    }

    /// At a full pass: the markers to look up again, at most `retriesPerPass`, fewest lookups first, each counted.
    /// Pending marks go when they aged out (`pendingMaxAge`) or their marker is gone from the book (`entry` reads it
    /// by progress id; a re-keyed one is found under its linked local id and kept under that id) or blocked by a
    /// removal. One handed out `maxRetries` times stays without being handed out again until it ages out. Marks
    /// tried less than `retryGap` ago wait.
    public mutating func seriesRetries(now: Date, entry: (String) -> WatchProgress?) -> [WatchProgress] {
        var keep: [NuvioPendingSeries] = []
        var due: [WatchProgress] = []
        let order = pendingSeries.sorted {
            $0.retries != $1.retries ? $0.retries < $1.retries
                : $0.notedAt != $1.notedAt ? $0.notedAt < $1.notedAt : $0.itemID < $1.itemID
        }
        for var p in order {
            guard now.timeIntervalSince(p.notedAt) <= NuvioSeriesWatched.pendingMaxAge else { continue }
            let ids = [p.itemID] + (localID(remote: p.itemID, series: true).map { [$0] } ?? [])
            let marker = ids.compactMap { entry($0) }.first { m in
                NuvioSeriesWatched.isSeriesMarker(m) && !blocks(itemID: m.item.id, updated: m.updated, finished: true)
            }
            guard let marker, !keep.contains(where: { $0.itemID == marker.item.id }) else { continue }
            p.itemID = marker.item.id
            let gap = now.timeIntervalSince(p.triedAt)
            if p.retries < NuvioSeriesWatched.maxRetries, due.count < NuvioSeriesWatched.retriesPerPass,
               gap < 0 || gap >= NuvioSeriesWatched.retryGap {
                p.retries += 1
                p.triedAt = now
                due.append(marker)
            }
            keep.append(p)
        }
        pendingSeries = keep
        return due
    }
}
