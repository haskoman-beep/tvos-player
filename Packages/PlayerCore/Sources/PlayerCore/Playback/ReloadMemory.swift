import Foundation

/// Where the last jump wants to go until playback has arrived there. An error in between must not throw the user
/// back to the place before the jump.
public struct SeekGoal: Sendable, Equatable {
    /// Playing this close counts as arrived (key frame seeks land a little early).
    public static let tolerance: Double = 15
    /// After this many observations of playback elsewhere the jump did not happen.
    static let maxMisses = 5

    public private(set) var target: Double?
    private var misses = 0

    public init() {}

    public mutating func issued(_ t: Double) { target = t; misses = 0 }

    /// Once per second while the engine really plays.
    public mutating func playing(at position: Double) {
        guard let t = target else { return }
        misses += 1
        if abs(position - t) <= Self.tolerance || misses >= Self.maxMisses { target = nil; misses = 0 }
    }
}

/// Tracks to restore after a reload (error ladder). A reload that fails leaves the engine empty with its clock at 0,
/// and after one that works the tracks come back later (audio reload, subtitle addons): the choice taken before the
/// first attempt counts until they are back or the user chose again.
public struct ReloadMemory<Choice: Sendable>: Sendable {
    private var held: Choice?
    /// A reload has begun and not worked yet.
    public private(set) var engineEmpty = false

    public init() {}

    /// A reload begins. `fromEngine`: the engine still knows position and source and may reload by itself; false = load
    /// from the remembered position (an attempt failed before, or a jump has not arrived yet).
    public mutating func begin(current: Choice, openSeek: Bool) -> (choice: Choice, fromEngine: Bool) {
        let choice = held ?? current, fromEngine = !engineEmpty && !openSeek
        held = choice
        engineEmpty = true
        return (choice, fromEngine)
    }

    /// The load worked; the tracks may still be missing.
    public mutating func loaded() { engineEmpty = false }

    /// Playing with the tracks chosen again, or it is settled that they are gone.
    public mutating func restored() { if !engineEmpty { held = nil } }

    /// The user picked a track himself.
    public mutating func userChose() { if !engineEmpty { held = nil } }
}

/// Position and length to save as progress.
public struct ProgressPoint: Sendable, Equatable {
    public var position: Double
    public var duration: Double
    public init(_ position: Double, of duration: Double) { self.position = position; self.duration = duration }

    /// A jump that never arrived counts only up to this share: it must not mark the title as watched (80 % with a
    /// sync service).
    static let openSeekLimit = 0.79

    /// After a failed reload the engine is empty (0 of 0): then the place counts where it last played (`last`).
    /// A jump still on its way is where the user wants to be. `leaving`: the exit has saved already and stopped the
    /// engine on purpose; only what the engine itself still reports counts then.
    public static func toSave(engine: ProgressPoint, openSeek: Double?, last: ProgressPoint?,
                              leaving: Bool = false) -> ProgressPoint? {
        if leaving { return engine.duration > 0 && engine.position > 0 ? engine : nil }
        guard let known = engine.duration > 0 && engine.position > 0 ? engine : last,
              known.duration > 0, known.position > 0 else { return nil }
        guard let openSeek, openSeek > 0, openSeek <= openSeekLimit * known.duration else { return known }
        return .init(openSeek, of: known.duration)
    }
}
