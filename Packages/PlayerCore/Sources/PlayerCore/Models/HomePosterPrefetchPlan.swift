import Foundation

/// W4 (4.2, IMG-02): which home cards get their poster warmed on disk ahead of the focus. On a focus step the next
/// `ahead` cards of the row (right of the focus) are asked at once; after `belowRestMilliseconds` without a new focus
/// the first `below` cards of the row underneath. Every card (`MetaPreview.rowKey`) is asked once (the memory keeps
/// the last `rememberLimit` keys). Addon requests of the prefetch share one budget of `addonPerMinute` in any 60 s
/// window (user decision W4-2): one /meta request (single attempt) plus its poster, and the download of an already
/// known addon poster address (`countsAsAddon`). TMDB pictures (`image.tmdb.org`) are not counted. A card whose
/// addon request was refused (budget used, addon pausing) is `forget`-ed, so a later step can ask it again.
public struct HomePosterPrefetchPlan: Sendable {
    /// The TMDB picture service; its downloads are outside the addon budget.
    public static let tmdbImageHost = "image.tmdb.org"
    public static let ahead = 6
    public static let below = 6
    public static let belowRestMilliseconds = 400
    public static let addonPerMinute = 30
    public static let rememberLimit = 600

    private var asked = Set<String>()
    private var askedOrder: [String] = []
    private var addonTimes: [Date] = []

    public init() {}

    /// Keys (MetaPreview.rowKey) right of `focus` within the row, not asked before.
    public mutating func ahead(_ keys: [String], focus: Int) -> [String] {
        guard focus >= 0, focus < keys.count else { return [] }
        let end = min(keys.count, focus + 1 + Self.ahead)
        return take(keys[(focus + 1)..<end])
    }

    /// First `below` keys of the row underneath, not asked before (empty input: nothing).
    public mutating func below(_ keys: [String]) -> [String] {
        take(keys.prefix(Self.below))
    }

    /// One addon request (/meta + poster) of the prefetch; false when the minute's 30 are used.
    public mutating func takeAddon(now: Date) -> Bool {
        addonTimes.removeAll { now.timeIntervalSince($0) >= 60 }
        guard addonTimes.count < Self.addonPerMinute else { return false }
        addonTimes.append(now)
        return true
    }

    public mutating func reset() { self = HomePosterPrefetchPlan() }

    /// Fix round 1: the card was not served (its addon request was refused); a later `ahead`/`below` may ask it again.
    public mutating func forget(_ key: String) {
        guard asked.remove(key) != nil else { return }
        askedOrder.removeAll { $0 == key }
    }

    /// Fix round 1 (W4-2): whether warming this known poster address is an addon request (anything but the TMDB
    /// picture service; an address without a readable host counts).
    public static func countsAsAddon(_ url: String) -> Bool {
        URL(string: url)?.host?.lowercased() != tmdbImageHost
    }

    private mutating func take(_ keys: ArraySlice<String>) -> [String] {
        var out: [String] = []
        for k in keys where asked.insert(k).inserted {
            askedOrder.append(k)
            out.append(k)
        }
        if askedOrder.count > Self.rememberLimit {
            let drop = askedOrder.count - Self.rememberLimit
            for k in askedOrder.prefix(drop) { asked.remove(k) }
            askedOrder.removeFirst(drop)
        }
        return out
    }
}

extension OverlayBackoff {
    /// W4 (4.2): notes a failure like `noteFailure`; returns the `poster` log line when this failure started a pause
    /// (none was running): „Addon-Poster pausiert 15 s (Fehler 1)“ (read by `tools/log_stats.py`, `RE_POSTER_PAUSE`).
    public mutating func noteFailurePauseLine(now: Date = Date()) -> String? {
        let running = wait(now: now) > 0
        noteFailure(now: now)
        guard !running else { return nil }
        return "Addon-Poster pausiert \(Int(wait(now: now).rounded())) s (Fehler \(failures))"
    }
}

/// Final review F4: how many `HomeView`s are on screen. A rebuilt tab view can run the new view's `onAppear` before
/// the old one's `onDisappear`, so a bool would end suspended while home is visible; the home poster prefetch is
/// suspended only while the count is 0 (never below 0).
public struct VisibleCount: Sendable, Equatable {
    private var count = 0

    public init() {}

    public var isVisible: Bool { count > 0 }
    public mutating func appeared() { count += 1 }
    public mutating func disappeared() { count = max(0, count - 1) }
}
