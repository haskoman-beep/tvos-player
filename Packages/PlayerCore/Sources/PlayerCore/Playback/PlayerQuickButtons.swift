import Foundation

/// Round buttons below the timeline of the look „Stille Bühne“.
public enum PlayerQuickButton: Hashable, Sendable, CaseIterable {
    case audio, subtitles, chapters, sleep

    public var title: String {
        switch self {
        case .audio: "Ton"
        case .subtitles: "Untertitel"
        case .chapters: "Kapitel"
        case .sleep: "Schlaf-Timer"
        }
    }

    public var symbol: String {
        switch self {
        case .audio: "waveform"
        case .subtitles: "captions.bubble"
        case .chapters: "list.bullet"
        case .sleep: "moon"
        }
    }

    /// Only what the running title offers. The bar „Minimal“ is timeline and times alone. `sidePanel` = nil in a trailer.
    public static func available(bar: LookControlBar, audioTracks: Int, subtitleTracks: Int,
                                 sidePanel: [SidePanelPage]?) -> [PlayerQuickButton] {
        guard bar != .minimal else { return [] }
        return allCases.filter {
            switch $0 {
            case .audio: audioTracks > 0
            case .subtitles: subtitleTracks > 0
            case .chapters: sidePanel?.contains(.chapters) ?? false
            case .sleep: sidePanel?.contains(.sleep) ?? false
            }
        }
    }
}

/// Up and down around the quick buttons. Down from the picture enters them while the bar is on screen; down once more
/// does what down did without them (track or side panel), up goes back to the picture.
public enum QuickButtonStep: Equatable, Sendable {
    case enter
    case leave
    /// Leave, then the way of the picture.
    case leaveAndPass
    /// The way of the picture, as without buttons.
    case pass
    case ignore

    /// A click on the edge of the touch surface can arrive as a swipe too: the second one within this time is dropped.
    public static let quiet = 0.35

    /// `available`: there are buttons, the bar shows them and nothing else holds the focus.
    public static func decide(_ gesture: TrackPanelGesture, available: Bool, active: Bool, sinceChange: Double?) -> QuickButtonStep {
        if let t = sinceChange, t >= 0, t < quiet { return .ignore }
        let down = gesture == .swipeDown || gesture == .clickDown
        if active { return down ? .leaveAndPass : .leave }
        return down && available ? .enter : .pass
    }
}

/// The white flag above the scrub target.
public enum TimelineFlag {
    /// „53:00 · Kapitel 3“, without chapters only the time.
    public static func text(time: String, chapter: String?) -> String {
        guard let chapter, !chapter.isEmpty else { return time }
        return "\(time) · \(chapter)"
    }

    /// Left edge of a flag of width `flag` centred over `fraction` of a bar of width `bar`, kept inside the bar.
    public static func leading(fraction: Double, bar: Double, flag: Double) -> Double {
        guard fraction.isFinite, bar > 0 else { return 0 }
        return max(0, min(min(max(fraction, 0), 1) * bar - flag / 2, bar - flag))
    }
}
