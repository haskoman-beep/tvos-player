import Foundation

/// Decides which lines of the playback engine reach the remote log.
///
/// Normal rule: lifecycle, audio bridge and muxer lines pass; from session and demux only failures and restarts.
/// After a seek begins (`seek#N … began`), the filter opens for `seekWindow` seconds: every session and demux line
/// passes, and so do `accesslog` and `march-rate` lines of the engine category. That shows byte positions and read
/// speed of a slow seek. At most `windowLineLimit` extra lines pass per window.
///
/// The engine calls its log handler on any thread, so the state is guarded by a lock. Categories are the raw
/// values of the engine's log categories (`engine`, `session`, `demux`, `audio.bridge`, `muxer`, …).
public final class EngineLogFilter: @unchecked Sendable {
    public enum Verdict: Equatable, Sendable {
        case drop
        case pass
        /// Passes, and it was the last extra line of this window: the caller logs `limitNote` after it.
        case passAtLimit
    }

    /// Seconds the filter stays open after a seek began.
    public static let seekWindow: TimeInterval = 20
    /// Extra lines (those the normal rule would drop) per window.
    public static let windowLineLimit = 1000
    /// Line for the log when the limit of a window is reached.
    public static let limitNote = "Sprung-Fenster: Zeilengrenze \(windowLineLimit) erreicht, Rest nach Normalregel"

    private let lock = NSLock()
    private var windowEnd: TimeInterval = -.infinity
    private var extraLines = 0

    public init() {}

    /// `now`: a monotonic clock in seconds (system uptime).
    public func verdict(line: String, category: String, now: TimeInterval) -> Verdict {
        let l = line.lowercased()
        if category == "engine", Self.isSeekBegin(l) {
            lock.lock()
            windowEnd = now + Self.seekWindow
            extraLines = 0
            lock.unlock()
        }
        if Self.passesNormally(l, category: category) { return .pass }
        guard Self.passesInWindow(l, category: category) else { return .drop }
        lock.lock()
        defer { lock.unlock() }
        guard now < windowEnd, extraLines < Self.windowLineLimit else { return .drop }
        extraLines += 1
        return extraLines == Self.windowLineLimit ? .passAtLimit : .pass
    }

    /// `seek#3 programmatic began target=920.13 from=263.44` (lowercased line).
    static func isSeekBegin(_ l: String) -> Bool {
        l.contains("seek#") && l.contains(" began")
    }

    /// The rule outside a seek window (lowercased line).
    static func passesNormally(_ l: String, category: String) -> Bool {
        // Dolby Vision profile 7 (conversion to 8.1, FEL message, FEL curves/source) always passes.
        if ["dv p7", "[felcurves]", "fel source"].contains(where: { l.contains($0) }) { return true }
        let important = ["fail", "error", "revive", "restart", "cannot", "unrecoverable", "budget", "timeout"]
            .contains { l.contains($0) }
        switch category {
        case "audio.bridge", "muxer":
            return true
        case "engine":
            let noisy = ["accesslog", "audioroute", "memprobe", "cpuprobe", "ledger", "march-rate"]
                .contains { l.contains($0) }
            return !noisy || important
        case "session", "demux":
            return important && !l.contains("restarted=false")
        default:
            return false
        }
    }

    /// What a seek window lets through on top of the normal rule (lowercased line).
    static func passesInWindow(_ l: String, category: String) -> Bool {
        switch category {
        case "session", "demux": return true
        case "engine": return l.contains("accesslog") || l.contains("march-rate")
        default: return false
        }
    }
}
