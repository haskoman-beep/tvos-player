import Foundation

/// DET-04: the merged metadata of a title (Cinemeta + metadata addon + TMDB texts), kept in memory so a second visit
/// to a detail page needs no network. Keyed by type, IMDb id, language and the "Addon-Bilder" setting (toggling that
/// setting clears no cache, so it must be part of the key). Built on `ScopedCache`: a profile switch, a language or
/// addon change starts empty, and a result that began in an older scope is not stored. Nothing goes to disk.
public struct MergedMetaCache {
    public struct Key: Hashable, Sendable {
        public let type: String
        public let imdb: String
        public let language: String
        public let addonImages: Bool

        public init(type: String, imdb: String, language: String, addonImages: Bool) {
            self.type = type; self.imdb = imdb; self.language = language; self.addonImages = addonImages
        }
    }

    /// Same lifetime as an addon answer in `AddonMetaCache`.
    public static let lifetime: TimeInterval = 6 * 3600
    public static let limit = 100

    private var entries = ScopedCache<Key, (MetaDetail, Date)>(limit: limit)

    public init() {}

    /// The stored meta, if it was stored in `scope` less than `lifetime` ago.
    public mutating func value(for key: Key, in scope: ProfileScope, now: Date = Date()) -> MetaDetail? {
        guard let (m, at) = entries.value(for: key, in: scope), now.timeIntervalSince(at) <= Self.lifetime else { return nil }
        return m
    }

    /// Stores `m` if the task that produced it (`origin`) is still `current`. false = discarded.
    @discardableResult
    public mutating func store(_ m: MetaDetail, for key: Key, from origin: ProfileScope, current: ProfileScope,
                               now: Date = Date()) -> Bool {
        entries.store((m, now), for: key, from: origin, current: current)
    }

    /// Only a complete result is kept: the base (Cinemeta) answered, the addon is not still pending and the TMDB
    /// texts are there (when a key is set). Anything else would pin a half page for six hours.
    public static func shouldStore(base: MetaDetail?, addonPending: Bool, textsMissing: Bool) -> Bool {
        base != nil && !addonPending && !textsMissing
    }

    public mutating func removeAll() { entries.removeAll() }

    /// The metadata addon's entry in its own cache when the merge ended.
    public enum AddonEntry: Sendable, Equatable {
        /// No fresh entry (not asked yet, cancelled, or still running).
        case none
        /// The addon failed recently ("no answer" is remembered for a short while).
        case failed
        case answer(MetaDetail)
    }

    /// What to do with a finished merge.
    public enum Plan: Sendable, Equatable {
        case store
        /// The addon answered after the caller stopped waiting but before the merge ended: merge with this answer and
        /// store that (the open page keeps what it got).
        case mergeAgain(MetaDetail)
        /// The addon request still runs: store nothing now; a real late answer is merged and stored (W3-2).
        case waitForLateAnswer
        case skip
    }

    /// Fix round 1: a page is complete only with the base, the TMDB texts and, when a metadata addon is configured,
    /// that addon's real answer. A failed or cancelled addon request is not complete either (its failure is
    /// remembered for 10 min only, the page would be kept for 6 h). `addonUsed` = a non-nil answer went into the merge.
    public static func plan(addonExpected: Bool, addonUsed: Bool, fresh: AddonEntry, flightPending: Bool,
                            baseComplete: Bool, textsMissing: Bool) -> Plan {
        guard baseComplete, !textsMissing else { return .skip }
        if !addonExpected || addonUsed { return .store }
        if case .answer(let a) = fresh { return .mergeAgain(a) }
        return flightPending ? .waitForLateAnswer : .skip
    }
}

extension MergedMetaCache: Sendable {}
