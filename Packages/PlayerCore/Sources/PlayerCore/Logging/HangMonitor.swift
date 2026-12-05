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
    /// When `lastNote` was written (same clock as the steps).
    private var noteAt: TimeInterval?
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

    /// Breadcrumb: the latest short note, written at `now` (same clock as the steps) before a possibly blocking
    /// call. Mostly fixed text; the focus note may carry an item ID. The logged line passes `LogRedact`.
    public mutating func note(_ s: String, at now: TimeInterval) {
        lastNote = s
        noteAt = now
    }

    /// Background check at `now` (same clock as the steps); `wallClock` is the current time in epoch seconds,
    /// used for the report's start. Returns a report while the main thread hangs, nil otherwise.
    public mutating func check(at now: TimeInterval, wallClock: Double) -> HangReport? {
        guard !asleep, let last = lastStep else { return nil }
        let gap = now - last
        guard gap >= Self.threshold else { return nil }
        reported = true
        let noteAgo = lastNote == nil ? nil : noteAt.map { last - $0 }
        return HangReport(seconds: Int(gap.rounded(.down)), note: lastNote, startedAt: wallClock - gap, noteAgo: noteAgo)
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
    /// Last run loop step minus the time of `note`, in seconds. Positive: the note was written that long before
    /// the hung step began; zero or negative: it was written inside the hung step (strongest hint). Nil without a
    /// note and in files from before this field.
    public var noteAgo: Double?

    public init(seconds: Int, note: String?, startedAt: Double, noteAgo: Double? = nil) {
        self.seconds = seconds; self.note = note; self.startedAt = startedAt; self.noteAgo = noteAgo
    }

    /// Log text for the next launch.
    public static func text(_ r: HangReport) -> String {
        var s = "Hauptthread hing beim letzten Lauf mindestens \(r.seconds) s"
        if let start = utcClock(r.startedAt) { s += " · Beginn \(start)" }
        if let note = r.note, !note.isEmpty {
            s += " · zuletzt: \(note)"
            if let ago = r.noteAgo, ago.isFinite {
                if ago <= 0 {
                    s += " (im hängenden Schritt)"
                } else {
                    let tenths = Int((ago * 10).rounded())
                    s += " (\(tenths / 10),\(tenths % 10) s vor Hängerbeginn)"
                }
            }
        }
        return s
    }

    /// `HH:mm:ss` in UTC (as the remote log timestamps) from epoch seconds, by integer arithmetic so the result
    /// does not depend on the locale or time zone; nil for a missing (0, negative, not finite) time.
    static func utcClock(_ epoch: Double) -> String? {
        guard epoch.isFinite, epoch > 0, epoch < 1e15 else { return nil }
        let daySeconds = Int(epoch.rounded(.down)) % 86_400
        func two(_ v: Int) -> String { v < 10 ? "0\(v)" : "\(v)" }
        return "\(two(daySeconds / 3_600)):\(two(daySeconds / 60 % 60)):\(two(daySeconds % 60))"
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
