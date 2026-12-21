import Foundation

/// Placeholder clips ("not cached") while the source still loads, so that the TV need not switch its picture mode for
/// them. Deliberately stricter than `isPlaceholderVideo`, which decides after loading as before.
public enum PlaceholderCheck {
    /// Bits per second over the expected running time below which no real video plays.
    static let minBitrate: Double = 100_000
    /// Placeholder clips are small; above this a wrong expected running time is more likely.
    static let maxSize: Int64 = 60_000_000
    /// Below this it is a playlist or an error page, not the video.
    public static let minSize: Int64 = 1_000_000
    /// Shorter titles are meant to be short.
    static let minRuntimeMinutes: Double = 10

    /// File size from the engine's line about the first data of a source; nil for any other line or an unknown size.
    /// The engine offers it nowhere else before it sets the picture mode. If the line changes, only this early check
    /// is lost.
    public static func openedSize(engineLine line: String) -> Int64? {
        guard line.hasPrefix("[SourceOpen]"), line.contains("result=data"),
              let r = line.range(of: " size=") else { return nil }
        let size = Int64(line[r.upperBound...].prefix { $0.isNumber || $0 == "-" })
        return size.flatMap { $0 > 0 ? $0 : nil }
    }

    /// The file is too small to be the title.
    public static func tooSmall(size: Int64, expectedRuntimeMinutes: Double?) -> Bool {
        guard let minutes = expectedRuntimeMinutes, minutes >= minRuntimeMinutes,
              size >= minSize, size <= maxSize else { return false }
        return Double(size) * 8 / (minutes * 60) < minBitrate
    }

    /// The running time is known while the source loads. Without a known size it can still be growing.
    public static func tooShort(duration: Double, size: Int64?, expectedRuntimeMinutes: Double?) -> Bool {
        guard let size, size >= minSize else { return false }
        return isPlaceholderVideo(duration: duration, expectedRuntimeMinutes: expectedRuntimeMinutes)
    }
}
