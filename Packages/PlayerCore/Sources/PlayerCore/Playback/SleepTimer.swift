import Foundation

/// Sleep timer of the player: pauses after some minutes, or stops after the running title. Lives for the session
/// only (never stored); minutes run on over several episodes.
public struct SleepTimer: Equatable, Sendable {
    public enum Choice: Hashable, Sendable {
        case off, minutes(Int), endOfTitle
    }

    /// What the player does now.
    public enum Step: Equatable, Sendable {
        case none
        /// Time is up: pause and clear the timer.
        case pause
        /// Time is up while the user had paused anyway: only clear it, so the next Play is not undone.
        case drop
    }

    public static let choices: [Choice] = [.off, .minutes(15), .minutes(30), .minutes(45), .minutes(60), .minutes(90), .endOfTitle]
    /// Notice this long before the pause.
    public static let warning: Double = 60
    public static let extensionMinutes = 15
    /// „Ende der Folge“ is meant for this evening.
    public static let endOfTitleLifetime: Double = 6 * 3600

    public private(set) var choice: Choice = .off
    private var deadline: Date?
    /// Title that `endOfTitle` was chosen for.
    private var titleID: String?
    private var chosenAt: Date?

    public init() {}

    public mutating func set(_ c: Choice, titleID id: String?, now: Date = Date()) {
        self = SleepTimer()
        choice = c
        switch c {
        case .off: break
        case .minutes(let m): deadline = now.addingTimeInterval(Double(m) * 60)
        case .endOfTitle: titleID = id; chosenAt = now
        }
    }

    /// A title starts (nil = trailer). A timer that ran out with no player open is over, else it would pause the new
    /// title at once. „Ende der Folge“ is over with another title or after some hours.
    public mutating func titleStarted(_ id: String?, now: Date = Date()) {
        switch choice {
        case .off: break
        case .minutes: if let r = remaining(now: now), r <= 0 { self = SleepTimer() }
        case .endOfTitle:
            let old = chosenAt.map { now.timeIntervalSince($0) > Self.endOfTitleLifetime } ?? true
            if old || (id != nil && titleID != id) { self = SleepTimer() }
        }
    }

    public mutating func extend(now: Date = Date()) {
        guard let d = deadline else { return }
        deadline = max(d, now).addingTimeInterval(Double(Self.extensionMinutes) * 60)
    }

    /// Seconds left (negative once it is due); nil without a time.
    public func remaining(now: Date = Date()) -> Double? { deadline?.timeIntervalSince(now) }

    /// Whole seconds for the notice in the last minute, else nil.
    public func warningSeconds(now: Date = Date()) -> Int? {
        guard let r = remaining(now: now), r > 0, r <= Self.warning else { return nil }
        return Int(r.rounded(.up))
    }

    public func step(isPlaying: Bool, isLoading: Bool, now: Date = Date()) -> Step {
        guard let r = remaining(now: now), r <= 0 else { return .none }
        if isPlaying { return .pause }
        return isLoading ? .none : .drop
    }

    /// No next episode by itself: chosen for this title, or the pause is due within the last minute.
    public func stopsNext(titleID id: String?, now: Date = Date()) -> Bool {
        if choice == .endOfTitle { return id != nil && id == titleID }
        return remaining(now: now).map { $0 <= Self.warning } ?? false
    }

    public static func name(_ c: Choice, isSeries: Bool) -> String {
        switch c {
        case .off: "Aus"
        case .minutes(let m): "\(m) Minuten"
        case .endOfTitle: isSeries ? "Ende der Folge" : "Ende des Films"
        }
    }

    /// Current state for the side panel.
    public func detail(isSeries: Bool, now: Date = Date()) -> String {
        guard let r = remaining(now: now) else { return Self.name(choice, isSeries: isSeries) }
        return "noch \(max(1, Int((r / 60).rounded(.up)))) min"
    }
}
