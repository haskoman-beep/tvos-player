import Foundation

/// Visible box of a picture from its alpha values (row by row from the top): what is left without the transparent border.
public struct AlphaBounds: Sendable, Hashable {
    public var minX: Int, minY: Int, maxX: Int, maxY: Int

    /// nil when no pixel is above `threshold`.
    public static func of(_ alpha: [UInt8], width: Int, height: Int, threshold: UInt8) -> AlphaBounds? {
        guard width > 0, height > 0, alpha.count >= width * height else { return nil }
        var box: AlphaBounds?
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] > threshold {
                guard let b = box else { box = AlphaBounds(minX: x, minY: y, maxX: x, maxY: y); continue }
                box = AlphaBounds(minX: min(b.minX, x), minY: b.minY, maxX: max(b.maxX, x), maxY: y)
            }
        }
        return box
    }
}

/// Texts and slides of „Stille Bühne“.
public enum StagePage {
    /// Label of the main button from the title's progress: „Weiter · S1 F8“, „Weiter“ or „Abspielen“.
    public static func playLabel(_ state: CardState?) -> String {
        guard let state, !state.watched else { return "Abspielen" }
        if let e = state.episode { return state.fraction == nil ? "Weiter" : "Weiter · \(e)" }
        return (state.fraction ?? 0) > 0 ? "Weiter" : "Abspielen"
    }

    /// Main button of a series: „Weiter · S1 F8“, „Abspielen · S1 F1“, or „Von vorn · S1 F1“ once all is watched.
    public static func seriesLabel(season: Int, episode: Int, started: Bool, watched: Bool) -> String {
        "\(watched ? "Von vorn" : started ? "Weiter" : "Abspielen") · S\(season) F\(episode)"
    }

    /// Six seasons and the counter fit into one line; more become a menu.
    public static func seasonsAsMenu(_ count: Int) -> Bool { count > 6 }

    /// „noch 23 Min.“, „noch 1 Std. 52 Min.“; nil without a known rest.
    public static func remaining(_ seconds: Double?) -> String? {
        guard let seconds, seconds.isFinite, seconds > 0 else { return nil }
        let m = max(1, Int(seconds / 60))
        guard m >= 60 else { return "noch \(m) Min." }
        return m % 60 == 0 ? "noch \(m / 60) Std." : "noch \(m / 60) Std. \(m % 60) Min."
    }

    /// Second line of a card in „Weiterschauen“: „S1 F8 · noch 23 Min.“.
    public static func cardLine(_ state: CardState?) -> String {
        [state?.episode, remaining(state?.remainingSeconds)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Slides of the stage: the title started last comes first (only with its own scene picture), then the hero
    /// source; at most `limit`.
    public static func slides(last: MetaPreview?, source: [MetaPreview], limit: Int = 8) -> [MetaPreview] {
        guard let last, last.background != nil else { return Array(source.prefix(limit)) }
        return Array(([last] + source.filter { $0.id != last.id }).prefix(limit))
    }
}
