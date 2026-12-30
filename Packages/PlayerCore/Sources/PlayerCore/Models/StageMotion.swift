import Foundation

/// Times of „Stille Bühne“ in seconds, all on one curve (`curve`, a quick start that runs out softly).
public struct StageMotion: Sendable, Hashable {
    /// Control points of the one timing curve.
    public static let curve = (0.22, 1.0, 0.36, 1.0)

    /// The focus arrives; it leaves a little faster, so no card trails behind while the user pages quickly.
    public var focusIn: Double
    public var focusOut: Double
    public var press: Double
    public var release: Double
    /// Crossfade of the hero picture; title and facts follow `heroTextDelay` later.
    public var hero: Double
    public var heroTextDelay: Double

    public static let standard = StageMotion(focusIn: 0.19, focusOut: 0.15, press: 0.085, release: 0.14, hero: 0.52, heroTextDelay: 0.06)
    static let off = StageMotion(focusIn: 0, focusOut: 0, press: 0, release: 0, hero: 0, heroTextDelay: 0)

    /// „Bewegung: Dezent“ stays as much shorter than „Standard“ as in „Klassisch“; pressing is feedback and keeps its time.
    public static func of(_ m: LookMotion, reduceMotion: Bool) -> StageMotion {
        guard !reduceMotion, m != .aus else { return off }
        let own = LookMetrics.motion(m), base = LookMetrics.motion(.standard)
        var t = standard
        t.focusIn *= own.focus / base.focus
        t.focusOut *= own.focus / base.focus
        t.hero *= own.backdrop / base.backdrop
        return t
    }
}

/// The GIF of a focused folder that plays full screen behind the home page instead of in its tile.
public struct BackdropGIF: Sendable, Hashable {
    public let folderID: String
    public let url: String
    /// Quiet before it loads, in milliseconds: folders the user only passes load nothing.
    public static let restMilliseconds = 400

    /// `playsInBackdrop`: full-screen hero of „Stille Bühne“ whose picture follows the focus. A focus video goes first and
    /// stays in the tile; genre rows (`TileMotion.isStillRow`) and "reduce motion" stay still.
    public static func of(_ f: Folder, playsInBackdrop: Bool, stillRow: Bool, reduceMotion: Bool) -> BackdropGIF? {
        guard playsInBackdrop, !stillRow, case .gif(let url) = TileMotion.of(f, reduceMotion: reduceMotion) else { return nil }
        return BackdropGIF(folderID: f.id, url: url)
    }
}

extension GIFFramePlan {
    /// Memory of a full-screen GIF, all frames together.
    public static let backdropBytes = 36 * 1024 * 1024
    /// Longest edge of its frames, however few there are.
    public static let backdropMaxPixels = 1280

    /// Longest edge of the frames so that all kept ones fit into `budget` (4 bytes per pixel): 48 frames of 16:9 get about
    /// 590 px, ten get 1280. Fewer frames instead would make the motion jerk.
    public static func pixels(width: Int, height: Int, frameCount: Int, budget: Int = backdropBytes,
                              limit: Int = backdropMaxPixels) -> Int {
        let frames = max(1, min(frameCount, maxFrames))
        guard width > 0, height > 0 else { return min(limit, maxPixels) }
        let area = Double(budget) / Double(frames) / 4
        let ratio = Double(max(width, height)) / Double(min(width, height))
        return max(1, min(limit, Int((area * ratio).squareRoot())))
    }
}
