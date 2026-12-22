import Foundation

/// Package C (A-5): lines waiting for the log receiver. Every line has a running number; a batch is removed by the
/// numbers it carried, so lines that arrive (or are pushed out) while it is on its way are never deleted unsent. When
/// the buffer was full, the next batch starts with a line saying how many were lost.
public struct LogOutbox: Sendable {
    public struct Batch: Sendable {
        public let lines: [LogLine]
        /// Number of the last real line in it.
        let last: Int
    }

    public static let defaultCapacity = 2000
    public static let defaultBatchLimit = 500

    let capacity: Int
    let batchLimit: Int
    private var lines: [LogLine] = []
    /// Number of `lines.first`.
    private var first = 0
    /// Number after the last confirmed or reported line: everything between it and `first` was lost.
    private var expected = 0

    public init(capacity: Int = LogOutbox.defaultCapacity, batchLimit: Int = LogOutbox.defaultBatchLimit) {
        self.capacity = max(1, capacity); self.batchLimit = max(1, batchLimit)
    }

    public var isEmpty: Bool { lines.isEmpty }

    public mutating func append(_ line: LogLine) {
        lines.append(line)
        guard lines.count > capacity else { return }
        let over = lines.count - capacity
        lines.removeFirst(over); first += over
    }

    /// The oldest lines (at most `batchLimit`, plus the note about lost ones); they stay until `confirm`.
    public func next() -> Batch? {
        guard let oldest = lines.first else { return nil }
        var out = Array(lines.prefix(batchLimit))
        let last = first + out.count - 1
        let lost = first - expected
        if lost > 0 {
            out.insert(LogLine(time: oldest.time, session: oldest.session, level: "error", category: "log",
                               message: "\(lost) \(lost == 1 ? "Zeile" : "Zeilen") verworfen (Puffer voll)"), at: 0)
        }
        return Batch(lines: out, last: last)
    }

    /// The receiver has the batch.
    public mutating func confirm(_ batch: Batch) {
        guard batch.last >= expected else { return }
        expected = batch.last + 1
        let sent = min(max(0, expected - first), lines.count)
        lines.removeFirst(sent); first += sent
    }
}
