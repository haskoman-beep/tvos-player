import Foundation

/// W4-1: counts of the hero backdrop preload for one log window („Hintergrund vorgeladen 5 · genutzt 3 · schon da 2“).
/// `started`: a preload began, `alreadyThere`: the bitmap was in memory already, `shown(preloaded:)`: a swap used a
/// bitmap that a preload had put there. `take()` returns the line and clears the window; nil without activity.
public struct BackdropPreloadTally: Sendable, Equatable {
    private var startedCount = 0
    private var there = 0
    private var used = 0

    public init() {}

    public mutating func started() { startedCount += 1 }
    public mutating func alreadyThere() { there += 1 }
    public mutating func shown(preloaded: Bool) { if preloaded { used += 1 } }

    public mutating func take() -> String? {
        defer { self = BackdropPreloadTally() }
        guard startedCount > 0 || there > 0 || used > 0 else { return nil }
        return "Hintergrund vorgeladen \(startedCount) · genutzt \(used) · schon da \(there)"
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
