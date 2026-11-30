import Foundation

/// Addendum A8 gap: the account only takes watch progress (`sync_push_watch_progress`, position and duration in ms;
/// ≥ 90 % of a duration ≥ 60 s counts as watched). A title the app marks watched without a known length (tile action,
/// or a stop past 80 % on a stream without a length) gets the runtime from the title's metadata and goes out with
/// position = duration. Nothing known: nothing is invented, the title stays local (counted in the log).
public enum NuvioWatchedLength {
    /// Plausible runtimes in minutes. The floor keeps the account's 60 s minimum with room; the ceiling drops years
    /// ("2019") and episode counts in the wrong field.
    public static let minMinutes = 2
    public static let maxMinutes = 600

    private static let hourUnits: Set<String> = ["h", "hr", "hrs", "hour", "hours", "std", "stunde", "stunden"]
    private static let minuteUnits: Set<String> = ["m", "min", "mins", "minute", "minutes", "minuten"]

    /// Runtime text as addons send it → whole minutes: "112 min", "1h 52m", "1 h 52 min", "1 Std. 52 Min.", "45m",
    /// "1h 52" or plain minutes ("112"). Anything else (empty, words, fractions, "1:52", units twice or in the wrong
    /// order) and values outside `minMinutes...maxMinutes` → nil.
    public static func minutes(_ text: String?) -> Int? {
        guard let tokens = tokens(text), !tokens.isEmpty else { return nil }
        var total = 0, sawHours = false, sawMinutes = false, i = 0
        if tokens.count == 1 {
            guard case .number(let n) = tokens[0] else { return nil }
            total = n
        } else {
            while i < tokens.count {
                guard case .number(let n) = tokens[i] else { return nil }
                if i + 1 == tokens.count {
                    // "1h 52": a bare number after the hours counts as minutes.
                    guard sawHours, !sawMinutes else { return nil }
                    total += n
                    sawMinutes = true
                    i += 1
                    continue
                }
                guard case .word(let w) = tokens[i + 1] else { return nil }
                if hourUnits.contains(w), !sawHours, !sawMinutes {
                    sawHours = true
                    total += n * 60
                } else if minuteUnits.contains(w), !sawMinutes {
                    sawMinutes = true
                    total += n
                } else {
                    return nil
                }
                i += 2
            }
        }
        return (minMinutes...maxMinutes).contains(total) ? total : nil
    }

    private enum Token { case number(Int), word(String) }

    /// Digit runs and letter runs; blanks separate, a "." may only end a word ("Std."). nil for any other character
    /// or a number too long to be a runtime.
    private static func tokens(_ text: String?) -> [Token]? {
        guard let text else { return nil }
        var out: [Token] = []
        var digits = "", letters = ""
        func flush() -> Bool {
            if !digits.isEmpty {
                guard digits.count <= 6, let n = Int(digits) else { return false }
                out.append(.number(n))
                digits = ""
            }
            if !letters.isEmpty {
                out.append(.word(letters))
                letters = ""
            }
            return true
        }
        var afterLetter = false
        for c in text.lowercased() {
            if c.isASCII, c.isNumber {
                if !letters.isEmpty { guard flush() else { return nil } }
                digits.append(c)
                afterLetter = false
            } else if c.isLetter {
                if !digits.isEmpty { guard flush() else { return nil } }
                letters.append(c)
                afterLetter = true
            } else if c == "." {
                guard afterLetter else { return nil }
                guard flush() else { return nil }
                afterLetter = false
            } else if c.isWhitespace {
                guard flush() else { return nil }
                afterLetter = false
            } else {
                return nil
            }
        }
        guard flush() else { return nil }
        return out
    }

    /// The marked entry has no usable length and is something the account can take: a film, or an episode. A
    /// whole-series marker never goes out (no lookup for it either).
    public static func needsLookup(_ e: WatchProgress) -> Bool {
        guard e.finished, !(e.duration.isFinite && e.duration > 0) else { return false }
        return isEpisode(e) || (e.season == nil && e.episode == nil && !ContentKind.isEpisodic(type: e.item.type))
    }

    /// The type to ask the metadata for: the series of an episode or of a whole-series marker, else the film.
    public static func metaType(_ e: WatchProgress) -> String {
        isEpisode(e) || ContentKind.isEpisodic(type: e.item.type) ? "series" : "movie"
    }

    /// The length in seconds from the title's metadata: an episode its own runtime when the meta lists one, else the
    /// series' typical runtime; a film its runtime. nil when nothing plausible is known.
    public static func seconds(for e: WatchProgress, meta: MetaDetail?) -> Double? {
        guard let meta else { return nil }
        let m: Int?
        if isEpisode(e) {
            let video = meta.videos?.first { $0.season == e.season && $0.episode == e.episode }
            m = minutes(video?.runtime) ?? minutes(meta.runtime)
        } else if e.season == nil, e.episode == nil, !ContentKind.isEpisodic(type: e.item.type) {
            m = minutes(meta.runtime)
        } else {
            m = nil
        }
        return m.map { Double($0 * 60) }
    }

    /// The entry as it goes out: finished, position = duration = the looked-up length; nil when none is known.
    public static func filled(_ e: WatchProgress, meta: MetaDetail?) -> WatchProgress? {
        guard let s = seconds(for: e, meta: meta) else { return nil }
        var out = e
        out.duration = s
        out.position = s
        out.finished = true
        return out
    }

    /// The book still holds the mark the lookup was started for (not un-marked, removed, replaced or marked again).
    public static func stillMarked(_ marked: WatchProgress, current: WatchProgress?) -> Bool {
        guard let c = current else { return false }
        return c.finished && c.updated == marked.updated && c.item.id == marked.item.id && c.season == marked.season
            && c.episode == marked.episode
    }

    private static func isEpisode(_ e: WatchProgress) -> Bool { e.season != nil && e.episode != nil }
}

/// What became of a looked-up "watched".
public enum NuvioWatchedLookupOutcome: Equatable, Sendable {
    /// In the outbox as `.watched` with the looked-up length.
    case queued
    /// The lookup gave no plausible length (or failed): nothing queued, counted.
    case noLength
    /// The mark is gone, the profile choice changed or the title cannot go out: nothing queued.
    case dropped
}

extension NuvioState {
    /// After the runtime lookup for `marked` (taken from the book when the user marked it): queues it as `.watched`
    /// with position = duration when the profile choice is the one of the mark (`generation`), the book still holds
    /// the same mark (`current`), no removal of the title came after the mark, and the meta names a plausible length.
    @discardableResult
    public mutating func noteLookedUpWatched(_ marked: WatchProgress, current: WatchProgress?, meta: MetaDetail?,
                                             generation: Int, now: Date) -> NuvioWatchedLookupOutcome {
        guard generation == self.generation, noteLocalAllowed(marked),
              NuvioWatchedLength.stillMarked(marked, current: current),
              !blocks(itemID: marked.item.id, updated: marked.updated, finished: true),
              !blocks(itemID: marked.id, updated: marked.updated, finished: true) else { return .dropped }
        guard let filled = NuvioWatchedLength.filled(marked, meta: meta) else { return .noLength }
        return noteLocal(filled, kind: .watched, now: now) ? .queued : .noLength
    }
}
