import Foundation

/// How far a season is watched, for its chip.
public enum SeasonProgress: Equatable, Sendable {
    case untouched
    /// 0 < share < 1.
    case started(Double)
    case complete

    /// One value per episode: 1 = watched, 0…1 = begun, 0 = not begun.
    public init(_ episodes: [Double]) {
        guard !episodes.isEmpty else { self = .untouched; return }
        if episodes.allSatisfy({ $0 >= 1 }) { self = .complete; return }
        let share = episodes.reduce(0) { $0 + min(1, max(0, $1.isFinite ? $1 : 0)) } / Double(episodes.count)
        self = share > 0 ? .started(min(share, 0.99)) : .untouched
    }

    /// For VoiceOver and the season menu; nil = untouched.
    public func text(seen: Int, of total: Int) -> String? {
        switch self {
        case .untouched: nil
        case .started: seen > 0 ? "\(seen) von \(total) gesehen" : "angefangen"
        case .complete: "gesehen"
        }
    }
}
