import Foundation

/// W4-1: counts of the hero backdrop preload for one log window
/// („Hintergrund vorgeladen 5 · genutzt 3 · unterwegs 1 · schon da 2 · verworfen 1“).
/// `started`: a preload began, `alreadyThere`: the bitmap was in memory already, `shown(preloaded:)`: a swap used a
/// bitmap that a preload had put there, `joinedInFlight`: the preload of the swapped-to picture was still running at
/// the swap (the backdrop joins that load; final review F2), `discarded`: a preloaded bitmap left the memory cache
/// unused (preload fix P3). `take()` returns the line and clears the window; nil
/// without activity.
public struct BackdropPreloadTally: Sendable, Equatable {
    private var startedCount = 0
    private var there = 0
    private var used = 0
    private var inFlight = 0
    private var discardedCount = 0

    public init() {}

    public mutating func started() { startedCount += 1 }
    public mutating func alreadyThere() { there += 1 }
    public mutating func shown(preloaded: Bool) { if preloaded { used += 1 } }
    public mutating func joinedInFlight() { inFlight += 1 }
    /// Preload fix (P3): a preloaded backdrop left the memory cache unused (the focus left its card before the swap).
    public mutating func discarded() { discardedCount += 1 }

    public mutating func take() -> String? {
        defer { self = BackdropPreloadTally() }
        guard startedCount > 0 || there > 0 || used > 0 || inFlight > 0 || discardedCount > 0 else { return nil }
        return "Hintergrund vorgeladen \(startedCount) · genutzt \(used) · unterwegs \(inFlight) · schon da \(there)"
            + " · verworfen \(discardedCount)"
    }
}

/// Final review F3: the background renewals of stale addon poster addresses in one log window
/// („Erneuert 5 (neu 2, gleich 1, ohne Antwort 2)“). `neu`: the answer stored another address, `gleich`: the same
/// address, `ohne Antwort`: the request failed, was cancelled or the answer had no poster. `take()` clears the window;
/// nil without activity.
public struct PosterRenewalTally: Sendable, Equatable {
    private var new = 0
    private var same = 0
    private var none = 0

    public init() {}

    /// `previous`: the stale address before the request; `renewed`: the answer's poster (nil: no usable answer).
    public mutating func record(previous: String?, renewed: String?) {
        guard let renewed, !renewed.isEmpty else { none += 1; return }
        if renewed == previous { same += 1 } else { new += 1 }
    }

    public mutating func take() -> String? {
        defer { self = PosterRenewalTally() }
        let total = new + same + none
        guard total > 0 else { return nil }
        return "Erneuert \(total) (neu \(new), gleich \(same), ohne Antwort \(none))"
    }
}

/// W4-1: one home poster prefetch pass: tiles looked at, pictures started and the overlay warm-up result
/// („Vorladen Startseite 14 Kacheln · Bilder 9 · Overlays 5/6 (Cache 1, Netz 5)“). `take()` clears the window.
public struct HomePosterPrefetchTally: Sendable, Equatable {
    private var tileCount = 0
    private var pictureCount = 0
    private var overlays = OverlayWarmTally(total: 0)
    private var active = false

    public init() {}

    public mutating func tiles(_ n: Int, pictures: Int) {
        tileCount += n; pictureCount += pictures; active = true
    }

    /// Merges the result of one overlay warm-up.
    public mutating func add(_ t: OverlayWarmTally) {
        overlays.merge(t); active = true
    }

    public mutating func take() -> String? {
        defer { self = HomePosterPrefetchTally() }
        guard active else { return nil }
        return "Vorladen Startseite \(tileCount) Kacheln · Bilder \(pictureCount)"
            + " · Overlays \(overlays.found)/\(overlays.total) (Cache \(overlays.cache), Netz \(overlays.network))"
    }
}
