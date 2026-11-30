import Foundation

/// Owner decision 30 Nov 2026 ("Ja, alle Folgen senden"): a whole series marked watched from its tile goes to the
/// account as one `.watched` entry per aired episode, position = duration, through the same push as every other entry
/// (`sync_push_watch_progress`). The episodes come from one metadata request for the series (the single-flight lookup of
/// addendum A8); a series with nothing plausible to send queues nothing, counted in the log.
///
/// Episode rule: season ≥ 1 and episode ≥ 1 (specials and episode 0 are left out), one entry per (season, episode),
/// and aired: a readable `released` date at or before now, or no readable date while a later episode in
/// (season, episode) order has a readable date at or before now (a gap in the dates is filled; an undated tail,
/// usually announced episodes, is not). Length: the episode's own runtime, else the series' typical runtime.
///
/// Already watched episodes are sent again: the push is an upsert where the newest `last_watched` wins, and the book
/// cannot tell which finished episodes the account already has (a local one may never have gone out).
public enum NuvioSeriesWatched {
    /// One aired episode and its runtime in minutes (nil: none plausible in the meta).
    public struct Episode: Equatable, Sendable {
        public var season: Int
        public var episode: Int
        public var minutes: Int?
    }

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

    /// The aired episodes of the meta by the rule above, in (season, episode) order.
    public static func episodes(meta: MetaDetail?, now: Date) -> [Episode] {
        guard let meta, let videos = meta.videos else { return [] }
        let series = NuvioWatchedLength.minutes(meta.runtime)
        let parse = DateParser()
        var seen = Set<[Int]>()
        var all: [(episode: Episode, aired: Bool?)] = []
        for v in videos {
            guard let s = v.season, let e = v.episode, s >= 1, e >= 1, seen.insert([s, e]).inserted else { continue }
            let date = v.released.flatMap { parse($0.trimmingCharacters(in: .whitespaces)) }
            all.append((Episode(season: s, episode: e, minutes: NuvioWatchedLength.minutes(v.runtime) ?? series),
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
        return out.reversed()
    }

    /// Log line of a series lookup: counts only.
    public static func logLine(_ r: NuvioSeriesWatchedResult) -> String {
        switch r.outcome {
        case .queued:
            var parts = ["nuvio: gesehen ganze Serie", "\(r.queued) Folgen vorgemerkt"]
            if r.noLength > 0 { parts.append("\(r.noLength) ohne Laufzeit") }
            if r.evicted > 0 { parts.append("\(r.evicted) ältere Serienfolgen verdrängt") }
            return parts.joined(separator: " · ")
        case .noLength: return "nuvio: gesehen ganze Serie ohne Laufzeit · \(r.noLength) Folgen · 1 übersprungen"
        case .noEpisodes: return "nuvio: gesehen ganze Serie ohne Folgenliste · 1 übersprungen"
        case .tooMany:
            return "nuvio: gesehen ganze Serie · \(r.episodes) Folgen, mehr als \(NuvioOutbox.maxBulk) · 1 übersprungen"
        case .dropped: return "nuvio: gesehen ganze Serie inzwischen geändert · 1 verworfen"
        }
    }

    /// Log line for `Start.notAddressable`.
    public static let notAddressableLine = "nuvio: gesehen ganze Serie ohne Kontokennung · 1 übersprungen"

    /// `ISODate.parse` with formatters of its own: the shared ones of `ISODate` are not safe to use from two threads
    /// at once (seen as a crash on Linux), and a series list can be thousands of dates.
    private struct DateParser {
        let fractional = ISO8601DateFormatter()
        let internet = ISO8601DateFormatter()
        let fullDate = ISO8601DateFormatter()

        init() {
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            internet.formatOptions = [.withInternetDateTime]
            fullDate.formatOptions = [.withFullDate]
        }

        func callAsFunction(_ s: String) -> Date? {
            fractional.date(from: s) ?? internet.date(from: s) ?? fullDate.date(from: String(s.prefix(10)))
        }
    }
}

/// What became of a looked-up whole series (counts for the log).
public struct NuvioSeriesWatchedResult: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable {
        /// Episodes are in the outbox (`queued`); `noLength` aired ones had no plausible runtime.
        case queued
        /// Aired episodes, none with a plausible runtime: nothing queued.
        case noLength
        /// No meta, or no aired episode in it: nothing queued.
        case noEpisodes
        /// More aired episodes (`episodes`) than `NuvioOutbox.maxBulk`: nothing queued.
        case tooMany
        /// The mark is gone, the profile choice changed or the series cannot go out: nothing queued.
        case dropped
    }

    public var outcome: Outcome
    public var queued: Int
    public var noLength: Int
    /// Older series episodes the outbox gave up for these (`NuvioOutbox.maxBulk`).
    public var evicted: Int
    public var episodes: Int

    public init(outcome: Outcome, queued: Int = 0, noLength: Int = 0, evicted: Int = 0, episodes: Int = 0) {
        self.outcome = outcome; self.queued = queued; self.noLength = noLength; self.evicted = evicted
        self.episodes = episodes
    }
}

extension NuvioState {
    /// After the series lookup for `marked` (taken from the book when the user marked it): queues every aired
    /// episode as `.watched` with its length, under the account's id of the series, when the profile choice is the
    /// one of the mark (`generation`), the book still holds the same marker (`current`) and no removal came after it.
    @discardableResult
    public mutating func noteLookedUpSeries(_ marked: WatchProgress, current: WatchProgress?, meta: MetaDetail?,
                                            generation: Int, now: Date) -> NuvioSeriesWatchedResult {
        guard generation == self.generation, NuvioSeriesWatched.isSeriesMarker(marked), noteLocalAllowed(marked),
              NuvioWatchedLength.stillMarked(marked, current: current),
              !blocks(itemID: marked.item.id, updated: marked.updated, finished: true),
              !blocks(itemID: marked.id, updated: marked.updated, finished: true) else { return .init(outcome: .dropped) }
        let episodes = NuvioSeriesWatched.episodes(meta: meta, now: now)
        guard !episodes.isEmpty else { return .init(outcome: .noEpisodes) }
        guard episodes.count <= NuvioOutbox.maxBulk else { return .init(outcome: .tooMany, episodes: episodes.count) }
        let contentID = remoteID(local: marked.item.id, series: true)
        var pushes: [NuvioProgressPush] = []
        var noLength = 0
        for ep in episodes {
            guard let m = ep.minutes else { noLength += 1; continue }
            let seconds = Double(m * 60)
            let e = WatchProgress(id: NuvioMapping.localProgressID(itemID: marked.item.id, season: ep.season,
                                                                   episode: ep.episode),
                                  item: marked.item, season: ep.season, episode: ep.episode, position: seconds,
                                  duration: seconds, updated: marked.updated, finished: true)
            if let p = NuvioMapping.push(e, contentID: contentID) { pushes.append(p) } else { noLength += 1 }
        }
        guard !pushes.isEmpty else { return .init(outcome: .noLength, noLength: noLength) }
        let r = outbox.noteBulk(pushes, now: now)
        return .init(outcome: .queued, queued: r.queued, noLength: noLength, evicted: r.evicted)
    }
}

/// Series episodes beyond one push request: the app runs one more push pass, from the live state, so an un-mark in
/// between holds for everything not sent yet.
public enum NuvioPushChain {
    /// True after a pass that sent a full request without a refusal, when entries still wait and the stored outbox
    /// shrank (so a pass whose result was not stored cannot repeat itself).
    public static func another(outcome: NuvioSyncOutcome, summary: NuvioSyncSummary, waitingBefore: Int,
                               waitingAfter: Int) -> Bool {
        guard outcome == .ok || outcome == .partial, summary.pushError == nil,
              summary.pushed >= NuvioOutbox.maxEntries else { return false }
        return waitingAfter > 0 && waitingAfter < waitingBefore
    }
}
