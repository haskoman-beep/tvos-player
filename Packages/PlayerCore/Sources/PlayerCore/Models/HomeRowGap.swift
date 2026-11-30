import Foundation

// Phase 0a.2 (device log 28.11., 10:32:03.745 → 10:32:04.151 UTC): the focus went from Trending to Weiterschauen
// without a "Reihe fokussiert" line for For You in between, yet neither diagnosis line of Phase 0a.1 ("Fokus sprang
// über Reihen (UIKit)", "… hatte den Fokus (UIKit), meldete ihn nicht") came. Both need UIKit's focused items mapped to
// rows (`HomeTopEdgeWatch.noteListMove`), and every path on which that mapping failed returned without a word:
//
// - the list's scroll view unknown or off screen,
// - the focus item missing, not a `UIView` (SwiftUI may hand out plain focus items), not in a window, or not inside
//   the list,
// - its centre in no usable row frame (no frames at all, above or below all of them, or between frames: a row's frame
//   missing or ignored as unconfirmed after a reorder),
// - the origin unknown as well (the remembered row of the last update is nil after such a miss), so the next update
//   into a row is not judged either,
// - both items in the same row frame although UIKit moved up or down,
// - a row change without an up/down heading (programmatic or restored focus).
//
// `HomeRowLookup` names the step that failed, `HomeRowGap.of` picks the focus updates that leave a row change unjudged
// (moving between the rows and the hero buttons, the tab bar or the button below the rows is no gap),
// `HomeRowGapProbe` limits the lines and counts every vertical step for a summary when the page goes away.

/// Why a UIKit focus item of the home list maps to no row.
public enum HomeRowMiss: Hashable, Sendable {
    /// The list's scroll view is unknown or not in a window.
    case noList
    case noItem
    /// The focus item is no `UIView`; `type` is its type name (cut to 60 characters).
    case notView(type: String)
    case offWindow
    case outsideList
    /// No usable row frame at all.
    case noFrames
    /// Centre (`y`, list content) above / below every usable frame, or between two of them.
    case aboveRows(y: Double)
    case belowRows(y: Double)
    case betweenRows(y: Double)

    /// Counting key (without position or type name).
    public var kind: String {
        switch self {
        case .noList: "Liste unbekannt"
        case .noItem: "kein Fokus-Element"
        case .notView: "kein UIView"
        case .offWindow: "nicht im Fenster"
        case .outsideList: "außerhalb der Liste"
        case .noFrames: "keine Reihenrahmen"
        case .aboveRows: "über allen Rahmen"
        case .belowRows: "unter allen Rahmen"
        case .betweenRows: "zwischen Rahmen"
        }
    }

    public var text: String {
        switch self {
        case .notView(let type): "kein UIView (\(type))"
        case .aboveRows(let y), .belowRows(let y): "\(kind) (y \(Int(y.rounded())))"
        case .betweenRows(let y): "zwischen Rahmen, Reihenrahmen fehlt (y \(Int(y.rounded())))"
        default: kind
        }
    }
}

/// A focus item of the home list: the row under it, or why there is none.
public enum HomeRowLookup: Hashable, Sendable {
    case row(UUID)
    case miss(HomeRowMiss)

    public var row: UUID? {
        if case .row(let id) = self { return id }
        return nil
    }

    /// The row whose frame holds `y` (the same rule as `HomeMoveRescue.row`), otherwise where `y` lies.
    public static func locate(y: Double, spans: [UUID: HomeRowSpan]) -> HomeRowLookup {
        if let id = HomeMoveRescue.row(atContentY: y, spans: spans.map { ($0.key, $0.value) }) { return .row(id) }
        guard let top = spans.values.map(\.minY).min(), let bottom = spans.values.map(\.maxY).max() else {
            return .miss(.noFrames)
        }
        if y < top { return .miss(.aboveRows(y: y)) }
        if y > bottom { return .miss(.belowRows(y: y)) }
        return .miss(.betweenRows(y: y))
    }
}

/// A UIKit focus update of the home list that the row jump diagnosis could not judge.
public enum HomeRowGap: Hashable, Sendable {
    /// Up or down, and the new item lies in no row.
    case target(HomeRowMiss, from: UUID?)
    /// Up or down into a row, and neither the old item nor the last update gave a row.
    case origin(HomeRowMiss, to: UUID)
    /// Up or down, and both items lie in the same row frame.
    case sameRow(UUID)
    /// The row changed without an up/down heading.
    case noHeading(from: UUID, to: UUID)

    /// Counting key: the case plus the failed step.
    public var kind: String {
        switch self {
        case .target(let m, _): "Ziel \(m.kind)"
        case .origin(let m, _): "Herkunft \(m.kind)"
        case .sameRow: "gleiche Reihe"
        case .noHeading: "ohne Richtung"
        }
    }

    /// The update the diagnosis cannot judge, nil when it can (or there is no row change to judge).
    /// `previous` / `next`: lookups of the old and the new focus item; `remembered`: the row the last update ended in
    /// (the diagnosis falls back to it for the origin); `order`: the shown rows in page order.
    public static func of(vertical: Bool, up: Bool, previous: HomeRowLookup, remembered: UUID?, next: HomeRowLookup,
                          order: [UUID]) -> HomeRowGap? {
        let from = previous.row ?? remembered
        switch next {
        case .row(let to):
            guard let from else {
                guard vertical, case .miss(let m) = previous,
                      !edge(m, up: up, row: to, order: order, entering: true) else { return nil }
                return .origin(m, to: to)
            }
            if from == to { return vertical && previous.row == to ? .sameRow(to) : nil }
            return vertical ? nil : .noHeading(from: from, to: to)
        case .miss(let m):
            guard vertical, !edge(m, up: up, row: from, order: order, entering: false) else { return nil }
            // Outside the rows without a row on either side (hero buttons, tab bar): nothing to judge.
            if from == nil, outside(m) { return nil }
            return .target(m, from: from)
        }
    }

    /// Between the first row and what lies above it (hero buttons, tab bar), or the last row and the button below.
    private static func edge(_ m: HomeRowMiss, up: Bool, row: UUID?, order: [UUID], entering: Bool) -> Bool {
        guard let row else { return false }
        switch m {
        case .aboveRows, .outsideList: return up != entering && row == order.first
        case .belowRows: return up == entering && row == order.last
        default: return false
        }
    }

    private static func outside(_ m: HomeRowMiss) -> Bool {
        switch m {
        case .aboveRows, .belowRows, .outsideList, .noItem: true
        default: false
        }
    }

    /// Frames the lookup worked with (`HomeTopEdgeWatch`).
    public struct Frames: Hashable, Sendable {
        /// Stored frames, usable ones (`HomeRowJump.usableSpans`), unconfirmed ones, shown rows.
        public var stored: Int
        public var usable: Int
        public var unconfirmed: Int
        public var rows: Int
        /// Titles of shown rows without a usable frame (page order).
        public var missing: [String]

        public init(stored: Int, usable: Int, unconfirmed: Int, rows: Int, missing: [String]) {
            self.stored = stored; self.usable = usable; self.unconfirmed = unconfirmed; self.rows = rows
            self.missing = missing
        }
    }

    /// "Reihenwechsel ungeprüft (UIKit): Ziel in keiner Reihe: kein UIView (FocusItem) · von Trending · runter ·
    /// Rahmen 9 nutzbar von 12 Reihen (gespeichert 10, unbestätigt 1) · ohne Rahmen 3: Preise, Studios, … · Fall 1".
    public func line(title: (UUID) -> String, up: Bool, vertical: Bool, frames: Frames, order: [UUID], count: Int) -> String {
        var parts: [String]
        switch self {
        case .target(let m, let from):
            parts = ["Reihenwechsel ungeprüft (UIKit): Ziel in keiner Reihe: \(m.text)"]
            if let from { parts.append("von \(title(from))") }
        case .origin(let m, let to):
            parts = ["Reihenwechsel ungeprüft (UIKit): Herkunft in keiner Reihe: \(m.text)", "nach \(title(to))"]
        case .sameRow(let id):
            parts = ["Reihenwechsel ungeprüft (UIKit): hoch/runter, aber beide in \(title(id))"]
        case .noHeading(let from, let to):
            let skipped = HomeRowJump.skipped(from: from, to: to, order: order).count
            parts = ["Reihenwechsel ungeprüft (UIKit): ohne hoch/runter: \(title(from)) → \(title(to))"]
            if skipped > 0 { parts.append("übersprungen \(skipped)") }
        }
        if vertical { parts.append(up ? "hoch" : "runter") }
        parts.append("Rahmen \(frames.usable) nutzbar von \(frames.rows) Reihen (gespeichert \(frames.stored), unbestätigt \(frames.unconfirmed))")
        if !frames.missing.isEmpty {
            let names = frames.missing.prefix(3).joined(separator: ", ") + (frames.missing.count > 3 ? ", …" : "")
            parts.append("ohne Rahmen \(frames.missing.count): \(names)")
        }
        parts.append("Fall \(count)")
        return parts.joined(separator: " · ")
    }
}

/// Rate limit and tally of the gap lines: the first `linesPerKind` of each kind, then one per `interval` seconds;
/// every vertical step counts for the summary line.
public struct HomeRowGapProbe: Sendable {
    public static let linesPerKind = 3
    public static let interval: Double = 30

    public private(set) var steps = 0
    private var counts: [String: Int] = [:]
    private var lastLine: [String: Double] = [:]

    public init() {}

    /// A vertical focus update of the home page.
    public mutating func noteStep() { steps += 1 }

    /// Counts `gap`; true when its line goes out now.
    public mutating func note(_ gap: HomeRowGap, now: Double) -> Bool {
        let key = gap.kind
        let n = counts[key, default: 0] + 1
        counts[key] = n
        if n > Self.linesPerKind, let last = lastLine[key], now - last < Self.interval { return false }
        lastLine[key] = now
        return true
    }

    public func count(_ gap: HomeRowGap) -> Int { counts[gap.kind] ?? 0 }

    /// "Reihen-Zuordnung (UIKit): 29 senkrechte Schritte · ungeprüft 12: Ziel kein UIView 10, ohne Richtung 2";
    /// nil without steps and gaps. Kinds by count, then name.
    public func summaryLine() -> String? {
        let total = counts.values.reduce(0, +)
        guard steps > 0 || total > 0 else { return nil }
        var line = "Reihen-Zuordnung (UIKit): \(steps) senkrechte Schritte · ungeprüft \(total)"
        if total > 0 {
            let kinds = counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            line += ": " + kinds.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        }
        return line
    }
}
