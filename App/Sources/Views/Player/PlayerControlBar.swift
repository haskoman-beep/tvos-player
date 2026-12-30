import SwiftUI
import PlayerCore

/// Task 5.4 (`player.controlBar`): the control bar over the video in three layouts.
/// - `minimal`: only timeline and times, 80 from the left/right screen edge, 60 from the bottom.
/// - `standard`: title, badges and the way into the panels above
///   the timeline.
/// - `ausfuehrlich`: `standard` plus chapter marks on the timeline and the gesture help line.
/// Every layout has a low shade behind its content (`ControlBarShade`).
/// The bar has no focusable element: every remote key keeps reaching the play surface (gestures of Build 198).
struct PlayerControlBar: View {
    struct Content {
        var title: String
        var episodeLine: String?
        var position: Double
        var duration: Double
        var marks: [TimelineMark]
        /// Chapter starts as fractions 0…1 (shown only in `ausfuehrlich`).
        var chapters: [Double]
        var scrubTarget: Double?
        var current: Double
        var times: (leading: String, trailing: String)
        var badges: [String]
        /// "Ton … · Untertitel … · nach unten wischen: ändern"; nil = no tracks yet.
        var trackLine: String?
        /// The same without the gesture, and whether the track panel opens with a swipe down („Stille Bühne“).
        var trackChoice: String?
        var tracksDown = true
        /// "▲ Folgen · Kapitel · Infos" (side panel); nil = none.
        var sideHint: String?
        var sideHintSpoken: String?
        var gestureHint: String
    }

    let mode: LookControlBar
    let content: Content
    /// Height of the bar's content from the screen bottom (for the subtitle inset; the shade's fade does not count).
    var onHeight: (CGFloat) -> Void = { _ in }
    @Environment(\.theme) private var theme

    static let edgeH: CGFloat = 80
    static let edgeBottom: CGFloat = 60

    var body: some View {
        stack
            .padding(.horizontal, Self.edgeH)
            .padding(.bottom, Self.edgeBottom)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
            .background(alignment: .bottom) {
                let top = theme.stage ? ControlBarShade.stageTop : ControlBarShade.top
                let bottom = theme.stage ? ControlBarShade.stageBottom : ControlBarShade.bottom
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black.opacity(top)], startPoint: .top, endPoint: .bottom)
                        .frame(height: ControlBarShade.fade)
                    LinearGradient(colors: [.black.opacity(top), .black.opacity(bottom)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .padding(.top, -ControlBarShade.fade)
                .padding(.bottom, -Self.edgeBottom)   // the bar can end at the safe area: no bright strip below
                .allowsHitTesting(false)
            }
            .ignoresSafeArea(.container, edges: [.bottom, .horizontal])
    }

    @ViewBuilder private var stack: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            if mode != .minimal { header }
            timeline
            times
            if mode == .ausfuehrlich, theme.stage {
                hints([Hint("arrow.left.and.right", "10 s · halten: Suchlauf"), Hint("hand.draw", "Wischen: spulen"),
                       Hint("playpause", "Pause"), Hint("chevron.backward", "Zurück: beenden")])
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(content.gestureHint)
            } else if mode == .ausfuehrlich {
                Text(content.gestureHint).textRole(.rowDetail).lineLimit(1).minimumScaleFactor(0.8)
            }
        }
    }

    @ViewBuilder private var header: some View {
        VStack(alignment: .leading, spacing: theme.space.xs) {
            Text(content.title).textRole(.sectionTitle).lineLimit(1)
            if let ep = content.episodeLine { Text(ep).textRole(.rowDetail).lineLimit(1) }
        }
        if !content.badges.isEmpty {
            HStack(spacing: theme.space.xs) {
                ForEach(content.badges, id: \.self) { b in
                    ThemeBadge(kind: .tech(.detail), text: b, spokenText: PlayerControlBar.spoken(b))
                }
            }
        }
        if theme.stage { stageHints } else { chips }
    }

    private struct Hint: Hashable {
        let symbol: String
        let text: String
        init(_ symbol: String, _ text: String) { self.symbol = symbol; self.text = text }
    }

    /// „Stille Bühne“: the same ways as `chips`, without boxes: nothing that cannot take the focus looks like a button.
    @ViewBuilder private var stageHints: some View {
        let list = [content.trackChoice.map { Hint(content.tracksDown ? "arrow.down" : "arrow.up", $0) },
                    content.sideHint.map { Hint(content.tracksDown ? "arrow.up" : "arrow.down",
                                                $0.trimmingCharacters(in: CharacterSet(charactersIn: "▲▼ "))) }].compactMap { $0 }
        if !list.isEmpty {
            hints(list)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel([content.trackLine, content.sideHintSpoken].compactMap { $0 }.joined(separator: ", "))
        }
    }

    private func hints(_ list: [Hint]) -> some View {
        HStack(spacing: theme.space.l) {
            ForEach(list, id: \.self) { h in
                HStack(spacing: theme.space.xs) {
                    Image(systemName: h.symbol).fontWeight(.medium).imageScale(.small)
                    Text(h.text).lineLimit(1)
                }
            }
        }
        .font(theme.type.font(.rowDetail).monospacedDigit())
        .foregroundStyle(.white.opacity(0.72))
    }

    /// The "buttons" of the configurator: the ways into Ton & Untertitel and the side panel, as hint chips without
    /// focus (they name the gesture; opening stays on the swipe/arrow of the play surface).
    @ViewBuilder private var chips: some View {
        if content.trackLine != nil || content.sideHint != nil {
            HStack(spacing: theme.space.s) {
                if let t = content.trackLine { chip(t, spoken: nil) }
                if let s = content.sideHint { chip(s, spoken: content.sideHintSpoken) }
            }
        }
    }

    private func chip(_ text: String, spoken: String?) -> some View {
        Text(text)
            .font(theme.type.font(.rowDetail))
            .foregroundStyle(theme.color.primary)
            .lineLimit(1)
            .padding(.horizontal, theme.space.s).padding(.vertical, theme.space.xs / 2)
            .background(theme.color.badgeFill, in: Capsule())
            .accessibilityLabel(spoken ?? text)
    }

    private var timeline: some View {
        PlayerTimeline(position: content.position, duration: content.duration, marks: content.marks,
                       chapters: mode == .ausfuehrlich ? content.chapters : [],
                       scrubTarget: content.scrubTarget, current: content.current)
    }

    private var times: some View {
        HStack {
            Text(content.times.leading)
            Spacer()
            Text(content.times.trailing)
        }
        .font(theme.type.font(.rowDetail).monospacedDigit())
        .foregroundStyle(theme.color.primary)
    }

    /// VoiceOver text of a short badge.
    static func spoken(_ badge: String) -> String? {
        switch badge {
        case "DV": "Dolby Vision"
        case "DD+": "Dolby Digital Plus"
        case "DD": "Dolby Digital"
        case "Atmos": "Dolby Atmos"
        default: nil
        }
    }
}

/// Task 5.4: what VoiceOver hears on the video surface and the actions it offers (play/pause, ±10 s). Applied to
/// the picture only, so the skip button and the cards over it stay their own elements.
struct PlayerSurfaceAccessibility: ViewModifier {
    let title: String
    let value: String
    let toggle: () -> Void
    let seek: (Double) -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(title)
            .accessibilityValue(value)
            .accessibilityAction(named: Text("Wiedergabe/Pause")) { toggle() }
            .accessibilityAction(named: Text("10 Sekunden vor")) { seek(10) }
            .accessibilityAction(named: Text("10 Sekunden zurück")) { seek(-10) }
            .accessibilityAdjustableAction { dir in
                switch dir {
                case .increment: seek(10)
                case .decrement: seek(-10)
                @unknown default: break
                }
            }
    }
}

extension PlayerControls {
    /// Task 5.4: the stream's technical data for `PlayerBadgeSet` (engine values plus the data rate of the source:
    /// file size from the addon text over the running time).
    var streamTech: StreamTechInfo {
        let snap = (engine as? any PlaybackTechInfoSource)?.trackPanelTech
        var rate: Double?
        if let s = sideExtras?.links?.stream, engine.duration > 0 {
            var t = StreamTraits.parse(s)
            t.durationSeconds = engine.duration
            rate = t.bitrateMbps
        }
        return StreamTechInfo(videoWidth: snap?.videoWidth ?? engine.sourceVideoWidth,
                              videoFormat: snap?.sourceFormat ?? engine.sourceVideoFormatName,
                              videoCodec: snap?.videoCodec,
                              audio: engine.audioTracks.first { $0.id == engine.activeAudioID },
                              bitrateMbps: rate)
    }
}
