import Foundation

/// Wave 0 (PERF-01): one memory line of the remote log in the category `speicher`, e.g.
/// `RAM 312 MB · frei 1780 MB · Spitze 340 MB (Speicherwarnung)`. The app logs it every minute, at a memory warning
/// and on the way into the background.
public enum MemoryLine {
    /// Log category of the memory lines.
    public static let category = "speicher"
    /// Seconds between two regular lines.
    public static let interval: TimeInterval = 60

    private static let bytesPerMB: UInt64 = 1_048_576

    /// `footprintBytes`: the process footprint, nil = unknown (`RAM ?`). `availableBytes`: free memory for the
    /// process, 0 = unknown (`frei unbekannt`). `peakBytes`: highest footprint so far, nil = no `Spitze` part.
    /// `reason` is appended in parentheses. MB are whole MB (1 048 576 bytes), rounded down.
    public static func text(footprintBytes: UInt64?, availableBytes: UInt64, peakBytes: UInt64?,
                            reason: String? = nil) -> String {
        var parts = [footprintBytes.map { "RAM \(mb($0))" } ?? "RAM ?"]
        parts.append(availableBytes > 0 ? "frei \(mb(availableBytes))" : "frei unbekannt")
        if let peakBytes { parts.append("Spitze \(mb(peakBytes))") }
        let tail = reason.map { " (\($0))" } ?? ""
        return parts.joined(separator: " · ") + tail
    }

    private static func mb(_ bytes: UInt64) -> String { "\(bytes / bytesPerMB) MB" }
}
