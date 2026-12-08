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
}

extension MergedMetaCache: Sendable {}
