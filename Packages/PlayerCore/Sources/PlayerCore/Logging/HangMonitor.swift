import Foundation

/// Wave 0 T7: detects a main-thread hang that may never end. The run loop observer (main thread) feeds
/// `step` / `willSleep` / `didWake` and breadcrumbs (`note`); a background timer calls `check` every second.
/// While the main thread is awake and its last step is older than `threshold`, every check returns a report with
/// the current duration (the caller keeps it in a file, so a killed app leaves the latest state behind).
/// After the hang ends (a step, or the run loop going to sleep), `takeHangEnded()` is true once, so the caller can
/// remove the file. `HitchDetector` still logs finished hangs; this only covers the ones that never finish.
public struct HangMonitor: Sendable {
    /// A hang is reported once the main thread was awake this long without a run loop step.
    public static let threshold: TimeInterval = 2.0

    private var lastStep: TimeInterval?
    private var asleep = false
    private var lastNote: String?
    private var reported = false
    private var ended = false

    public init() {}

    /// The main run loop took a step at `now` (monotonic seconds).
    public mutating func step(at now: TimeInterval) {
        lastStep = now
        asleep = false
        endIfReported()
    }

    /// The main run loop goes to sleep: waiting for events is not a hang.
    public mutating func willSleep(at now: TimeInterval) {
        lastStep = now
        asleep = true
        endIfReported()
    }

    /// The main run loop woke up at `now`; a hang can start from here.
    public mutating func didWake(at now: TimeInterval) {
        lastStep = now
        asleep = false
        endIfReported()
    }

    /// Breadcrumb: the latest short note (fixed text, no user data), written before a possibly blocking call.
    public mutating func note(_ s: String) { lastNote = s }

    /// Background check at `now` (same clock as the steps); `wallClock` is the current time in epoch seconds,
    /// used for the report's start. Returns a report while the main thread hangs, nil otherwise.
    public mutating func check(at now: TimeInterval, wallClock: Double) -> HangReport? {
        guard !asleep, let last = lastStep else { return nil }
        let gap = now - last
        guard gap >= Self.threshold else { return nil }
        reported = true
        return HangReport(seconds: Int(gap.rounded(.down)), note: lastNote, startedAt: wallClock - gap)
    }

    /// True once after a reported hang has ended (the caller removes its file).
    public mutating func takeHangEnded() -> Bool {
        defer { ended = false }
        return ended
    }

    private mutating func endIfReported() {
        guard reported else { return }
        reported = false
        ended = true
    }
}

/// An ongoing (or, after a restart, the last) main-thread hang, as stored in the one-line hang file.
public struct HangReport: Codable, Equatable, Sendable {
    /// Duration so far in whole seconds (rounded down).
    public var seconds: Int
    /// Last breadcrumb before the hang; nil without one.
    public var note: String?
    /// Start of the hang in epoch seconds (supplied by the caller's wall clock).
    public var startedAt: Double

    public init(seconds: Int, note: String?, startedAt: Double) {
        self.seconds = seconds; self.note = note; self.startedAt = startedAt
    }

    /// Log text for the next launch.
    public static func text(_ r: HangReport) -> String {
        var s = "Hauptthread hing beim letzten Lauf mindestens \(r.seconds) s"
        if let note = r.note, !note.isEmpty { s += " · zuletzt: \(note)" }
        return s
    }

    /// One-line JSON for the hang file.
    public static func encode(_ r: HangReport) -> Data? {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        return try? e.encode(r)
    }

    /// Content of the hang file; nil for anything unreadable.
    public static func decode(_ data: Data) -> HangReport? {
        try? JSONDecoder().decode(HangReport.self, from: data)
    }
}
