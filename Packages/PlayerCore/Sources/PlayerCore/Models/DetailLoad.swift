import Foundation

/// Wave F-p: how long a resting tile waits before its sources are fetched (home hero: `HomeFocus`; pages without
/// hero: `StreamPrefetcher.requestAfterRest`). Fast scrolling through a row starts nothing.
public enum FocusRest {
    /// Build 4 follow-up 2 (P3): rest before a source prefetch starts (home focus, pages without hero). Longer than
    /// the short stops while browsing (device log 25.11.: backdrop swaps 0.5–0.8 s apart, each of them started a
    /// search). On the home page it also never starts before the backdrop crossfade is over (b5r: `BackdropRest`,
    /// `stop(alreadyShown:backdropRest:fadeMilliseconds:)`). A detail page opened within the first second runs its own
    /// search as before.
    public static let prefetchMilliseconds = 1000

    /// The same rest in seconds: the default quiet time after the last focus move of the visible-tile prefetch and the
    /// badge pass (the home page uses the longer `BackdropRest.homeFocusQuiet`).
    public static let prefetchQuiet: TimeInterval = Double(prefetchMilliseconds) / 1000

    /// One focus stop on the home page, counted from the focus landing; a new focus move cancels both steps.
    public struct Stop: Sendable, Equatable {
        /// Wait before the backdrop swap; nil when the backdrop already shows this tile.
        public let backdropWait: Int?
        /// Wait after the backdrop step (or the landing) before the source prefetch.
        public let prefetchWait: Int

        public init(backdropWait: Int?, prefetchWait: Int) {
            self.backdropWait = backdropWait; self.prefetchWait = prefetchWait
        }
    }
}

extension ContentKind {
    /// Wave F-p: the catalogue type alone says movie or series (the meta's episode list cannot change it), so the
    /// detail page may ask TMDB in parallel to the meta instead of after it.
    public static func typeDecides(_ type: String) -> Bool {
        isEpisodic(type: type, hasVideos: false) == isEpisodic(type: type, hasVideos: true)
    }
}

/// Wave F-p R2: outcome of a lookup that several callers share (one TMDB request for the detail page and the meta).
public enum SharedLookup<T: Sendable>: Sendable {
    case found(T)
    /// Answered, but nothing to use (no match, no key, unreadable answer): asking again gives the same.
    case none
    /// Thrown error (timeout, network): may work on a second try.
    case failed

    public var value: T? {
        if case .found(let v) = self { return v }
        return nil
    }

    /// A caller that joined the shared request asks once more itself only after a real error.
    public var retriesOnJoin: Bool {
        if case .failed = self { return true }
        return false
    }
}

/// Wave F-p: when the parts of a detail page arrived, in ms since the page appeared; one log line per page
/// („detail: Ladezeiten …“). Device log build 214: the badges and the poster came late again, the old lines showed
/// only the first badge.
public struct DetailLoadTimeline: Sendable, Equatable {
    public enum Part: String, Sendable, CaseIterable {
        /// IMDb ID known (TMDB lookup for `tmdb:` entries).
        case id = "ID"
        /// TMDB in the profile language (age rating, cast, similar titles).
        case tmdb = "TMDB"
        /// W3: Cinemeta / TMDB base data applied to the page.
        case base = "Basis"
        /// Merged meta (addon, Cinemeta, TMDB): the final meta (logo, description, episodes).
        case meta = "Meta"
        /// Poster left of the info block shown.
        case poster = "Poster"
        /// Tech badges known (movies only).
        case tech = "Technik"
        /// Wave 0: ratings answered (optional, like the poster).
        case ratings = "Bewertung"
        /// Wave 0: loading ended, „Abspielen“ can be pressed.
        case usable = "Bedienbar"
        /// W3-1: IMDb ID, TMDB texts, Cinemeta and ratings are there (addon images and tech badges are only measured).
        case complete = "Vollständig"
    }

    /// After this the line is logged with whatever arrived (a part that never comes shows „–“).
    public static let giveUpMilliseconds = 10_000

    public let title: String
    public let expectsTech: Bool
    public private(set) var times: [Part: Int] = [:]
    /// Where the tech badges came from („Cache“, „vorgeladen“, „neu, 154 Quellen“).
    public private(set) var techSource: String?
    public private(set) var logged = false

    public init(title: String, expectsTech: Bool) {
        self.title = title
        self.expectsTech = expectsTech
    }

    /// Records the first arrival of `part`; later ones are ignored.
    public mutating func mark(_ part: Part, ms: Int, source: String? = nil) {
        guard times[part] == nil else { return }
        times[part] = max(0, ms)
        if part == .tech { techSource = source }
    }

    /// Parts that must arrive before the line is logged (the poster and the ratings are optional: a short block
    /// shows no poster, an entry without IMDb ID asks for no ratings).
    public var required: [Part] {
        expectsTech ? [.id, .tmdb, .base, .meta, .tech, .usable, .complete] : [.id, .tmdb, .base, .meta, .usable, .complete]
    }

    public var isComplete: Bool { required.allSatisfy { times[$0] != nil } }

    /// The line once all required parts arrived, or with `force` (give-up time, page left); nil afterwards.
    public mutating func takeLine(force: Bool = false) -> String? {
        guard !logged, isComplete || force else { return nil }
        logged = true
        return line
    }

    public var line: String {
        let parts: [Part] = expectsTech ? Part.allCases : Part.allCases.filter { $0 != .tech }
        let fields = parts.map { p -> String in
            guard let ms = times[p] else { return "\(p.rawValue) –" }
            if p == .tech, let s = techSource { return "\(p.rawValue) \(ms) ms (\(s))" }
            return "\(p.rawValue) \(ms) ms"
        }
        return "Ladezeiten \(title) · " + fields.joined(separator: " · ")
    }
}

/// W3: head time of the detail page, from the press (`nav: → detail`) to the first `onAppear`.
public enum DetailHeadTiming {
    /// A push stamp older than this (seconds) belongs to another visit.
    public static let maxAge: TimeInterval = 5

    /// Milliseconds from the push to the appearance; nil when the stamp is for another item, missing, older than
    /// `maxAge` or later than the appearance.
    public static func ms(pushedID: String?, pushedUptime: TimeInterval?, itemID: String, appearedUptime: TimeInterval) -> Int? {
        guard let pushedID, let pushedUptime, pushedID == itemID else { return nil }
        let d = appearedUptime - pushedUptime
        guard d >= 0, d <= maxAge else { return nil }
        return Int((d * 1000).rounded())
    }
}
