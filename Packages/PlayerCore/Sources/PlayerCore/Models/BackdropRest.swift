import Foundation

/// Build 5 (b5r): how long the home backdrop waits after a focus move before it follows the card. Device test 2
/// (build b4-nacharbeit-2): with the 350 ms rest the backdrop swapped every 1–1.5 s while the user kept pressing right
/// (each swap a 0.6 s full-screen crossfade plus a hero info reload); the missed frames sat mostly at "Hintergrund".
/// Now the rest is at least `baseMilliseconds`, and while the user presses in a rhythm (moves less than
/// `burstGapMilliseconds` apart) it is longer than the longest of the last `historyCount` gaps, so no swap lands
/// between two presses. Capped at `maxMilliseconds` (a 1.6–2.0 s rhythm swaps once at 1.5 s). Pure value, the caller
/// passes a monotonic clock in seconds.
public struct BackdropRest: Sendable, Equatable {
    public static let baseMilliseconds = 800
    public static let maxMilliseconds = 1500
    /// Moves further apart than this are no burst: the user looked at the card. b5r review M2: 2 s, device test 2
    /// had 6 of 22 swap gaps at 1.56–1.82 s, which a 1.5 s limit still counted as single stops.
    public static let burstGapMilliseconds = 2000
    /// The rest is this much longer than the burst's longest recent gap.
    public static let marginMilliseconds = 300
    public static let historyCount = 3
    /// The backdrop crossfade (`HeroMetrics.backdropFade`, today's 0.6 s).
    public static let fadeMilliseconds = 600
    /// b5r review M1: how long the home focus must be quiet before the badge pass (`BadgeBatch`) and the visible-tile
    /// prefetch (`VisiblePrefetchPlan`) may run: the longest rest plus the crossfade (2.1 s), so neither lands in a
    /// backdrop swap. Replaces P3's 1 s (350 ms rest + 0.6 s fade) on the home page.
    public static let homeFocusQuiet: TimeInterval = Double(maxMilliseconds + fadeMilliseconds) / 1000
    /// W4 task 2 (4.1): the backdrop preload waits at least this long after a focus stop.
    public static let preloadMinMilliseconds = 250
    /// Preload fix: the preload starts this long before the swap (a backdrop decode took at most 54–65 ms in the
    /// device test, mostly from disk).
    public static let preloadLeadMilliseconds = 250

    /// W4 task 3 (4.3): the shortest rest, `baseMilliseconds` unless the diagnosis switch picked a test variant
    /// (`BackdropRestTest`). Only the floor changes; the rhythm rule and the cap stay.
    public private(set) var base: Int
    private var lastMove: TimeInterval?
    private var gaps: [Int] = []
    private var movesSinceSwap = 0

    /// `base` outside `BackdropRestTest.options` means the standard 800 ms.
    public init(base: Int = baseMilliseconds) {
        self.base = BackdropRestTest.base(stored: base)
    }

    /// The focus moved at `now`; returns the rest in ms before the backdrop may follow this card. `wantsSwap` false
    /// (card shown already, backdrop follow off): the move still shapes the rhythm, but is not counted as skipped.
    public mutating func moved(at now: TimeInterval, wantsSwap: Bool = true) -> Int {
        defer { lastMove = now }
        if wantsSwap { movesSinceSwap += 1 }
        guard let last = lastMove else { gaps = []; return base }
        let gap = Int(((now - last) * 1000).rounded())
        guard gap >= 0, gap <= Self.burstGapMilliseconds else { gaps = []; return base }
        gaps.append(gap)
        if gaps.count > Self.historyCount { gaps.removeFirst(gaps.count - Self.historyCount) }
        let longest = gaps.max() ?? 0
        return min(Self.maxMilliseconds, max(base, longest + Self.marginMilliseconds))
    }

    /// W4 task 2 (4.1): ms after the stop before the focused card's backdrop is preloaded. Preload fix (device test
    /// w4: 34 of 59 preloads were for cards the user left before the swap, each ~7.9 MB in the memory cache): a fixed
    /// `preloadLeadMilliseconds` before the swap, at least `preloadMinMilliseconds` after the stop, never later than
    /// the swap itself (`rest`). Replaces "latest gap + 100 ms", which opened a window of 550 ms on a single stop.
    public func preloadWait(rest: Int) -> Int {
        min(rest, max(Self.preloadMinMilliseconds, rest - Self.preloadLeadMilliseconds))
    }

    /// The backdrop followed the latest card: how many earlier moves since the last swap got none (log line).
    public mutating func swapped() -> Int {
        defer { movesSinceSwap = 0 }
        return max(0, movesSinceSwap - 1)
    }

    /// The focus left the rows: the next move starts fresh.
    public mutating func reset() {
        lastMove = nil
        gaps = []
        movesSinceSwap = 0
    }
}

/// W4 task 3 (4.3, W4-3): hidden diagnosis switch „Hintergrund-Ruhe (Test)“ for the on-device A/B of the backdrop
/// rest. Stored as a new `UserDefaults` key (older builds ignore it); the winner is fixed later, the default stays 800.
public enum BackdropRestTest {
    public static let key = "diagnose.hintergrundRuhe"
    public static let options = [800, 600, 400]

    /// The base rest for a stored value: 0 (never set) or anything not in `options` means 800.
    public static func base(stored: Int) -> Int {
        options.contains(stored) ? stored : BackdropRest.baseMilliseconds
    }

    /// Settings row text of a variant.
    public static func label(_ ms: Int) -> String {
        ms == BackdropRest.baseMilliseconds ? "Standard (\(ms) ms)" : "\(ms) ms"
    }
}

extension FocusRest {
    /// Build 5 (b5r): a home focus stop with the backdrop rest of `BackdropRest`. The source prefetch keeps its
    /// 1 s rest in all, but never starts before the crossfade (`fadeMilliseconds`) after the swap is over (with the
    /// 800 ms rest it starts 1.4 s after the stop). Shown already: no swap, the prefetch after its full rest.
    /// (Replaces the 350 ms `stop(alreadyShown:)` of P3.)
    public static func stop(alreadyShown: Bool, backdropRest: Int,
                            fadeMilliseconds: Int = BackdropRest.fadeMilliseconds) -> Stop {
        guard !alreadyShown else { return Stop(backdropWait: nil, prefetchWait: prefetchMilliseconds) }
        let rest = max(0, backdropRest)
        return Stop(backdropWait: rest, prefetchWait: max(prefetchMilliseconds - rest, max(0, fadeMilliseconds)))
    }
}

/// W4 task 2 (4.1, W4-6): one backdrop preload at a time. While one runs, only the newest request waits (an older
/// waiting one falls away); a request for the address running or waiting already is ignored.
public struct BackdropPreloadSlot: Sendable, Equatable {
    private var running: String?
    private var waiting: String?

    public init() {}

    /// The address to start now, or nil (the slot is busy: `url` waits as the newest request, or it is a repeat).
    public mutating func request(_ url: String) -> String? {
        guard url != running, url != waiting else { return nil }
        guard running == nil else { waiting = url; return nil }
        running = url
        return url
    }

    /// The running preload ended: the waiting address to start next, or nil (the slot is free).
    public mutating func finished() -> String? {
        running = waiting
        waiting = nil
        return running
    }

    /// The focus moved or left the rows: the waiting request is dropped, a running one ends on its own.
    public mutating func dropWaiting() { waiting = nil }

    /// Drops the waiting request only when it is `url` (the backdrop swapped to it and loads it itself).
    public mutating func dropWaiting(_ url: String) { if waiting == url { waiting = nil } }

    /// Final review F2: whether the preload of `url` is the one running now (a swap to it joins that load).
    public func isRunning(_ url: String) -> Bool { running == url }
}

/// Preload fix (P2): whether a preloaded backdrop the focus left before its swap leaves the memory cache again
/// (`ImagePipeline.discard`, log `verworfen`). Kept while something wants it (`wanted`: the pictures the hero views
/// show or have started to load, which may have joined the running preload, and the slideshow's next-slide prefetch)
/// or when it is the picture of the card focused now (`focused`, the user came back to it).
public enum BackdropPreloadDiscard {
    public static func shouldDiscard(preloaded: String, wanted: Set<String>, focused: String?) -> Bool {
        !wanted.contains(preloaded) && preloaded != focused
    }
}

/// W4-1: time from the home focus landing on a card to the start of its backdrop crossfade (`hero.backdrop`).
public enum BackdropSwapTiming {
    /// A landing stamp older than this (seconds) belongs to another focus stop.
    public static let maxAge: TimeInterval = 5

    /// Milliseconds from the landing to the crossfade; nil when the stamp is for another picture, missing, older than
    /// `maxAge` or later than the showing.
    public static func ms(stampedURL: String?, landedUptime: TimeInterval?, url: String, shownUptime: TimeInterval) -> Int? {
        guard let stampedURL, let landedUptime, stampedURL == url else { return nil }
        let d = shownUptime - landedUptime
        guard d >= 0, d <= maxAge else { return nil }
        return Int((d * 1000).rounded())
    }
}
