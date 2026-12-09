import Foundation

/// Sliding-window budget for the background renewal of stale poster addresses: at most `limit` renewals per `window`
/// (own budget, separate from the warm-up prefetch). Time is a parameter; nothing here reads the clock.
public struct PosterRenewalBudget: Sendable, Equatable {
    public static let defaultLimit = 6
    public static let defaultWindow: TimeInterval = 60

    public let limit: Int
    public let window: TimeInterval
    private var taken: [Date] = []

    public init(limit: Int = defaultLimit, window: TimeInterval = defaultWindow) {
        self.limit = max(1, limit)
        self.window = window
    }

    /// Seconds until a renewal may start (0 = now). Does not take a slot.
    public func wait(now: Date) -> TimeInterval {
        let live = taken.filter { now.timeIntervalSince($0) < window && now >= $0 }
        guard live.count >= limit, let oldest = live.min() else { return 0 }
        return max(0, oldest.addingTimeInterval(window).timeIntervalSince(now))
    }

    /// Takes a slot when one is free.
    public mutating func take(now: Date) -> Bool {
        taken.removeAll { now.timeIntervalSince($0) >= window || now < $0 }
        guard taken.count < limit else { return false }
        taken.append(now)
        return true
    }
}
