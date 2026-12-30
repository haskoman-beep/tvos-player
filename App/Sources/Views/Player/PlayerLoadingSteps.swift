import SwiftUI
import AetherFEL
import PlayerCore

/// Standard für Backends ohne Startstand/Kapitel.
extension PlaybackEngine {
    var startupStatus: StartupStatus? { nil }
    var chapterMarks: [ChapterMark] { [] }
    func seek(_ seconds: Double, exact: Bool) async { await seek(seconds) }
}

/// AetherEngine 7.71.2: `startupProgress` (#361, echte Schritte, nie auf Zeit), `isAwaitingDisplaySwitch` (AE#1000),
/// `mediaChapters` (Matroska/MP4-Kapitel auf der `seek(to:)`-Achse).
extension AetherBackend {
    var startupStatus: StartupStatus? {
        guard let p = engine.startupProgress else { return nil }
        return StartupStatus(step: StartupStep(rawValue: p.stage.rawValue), fraction: p.fraction,
                             awaitingDisplaySwitch: engine.isAwaitingDisplaySwitch)
    }
    var chapterMarks: [ChapterMark] {
        engine.mediaChapters.map { ChapterMark(name: $0.name, start: $0.startSeconds, duration: $0.durationSeconds) }
    }
    func seek(_ seconds: Double, exact: Bool) async {
        MainThreadWatchdog.note("Engine seek")
        seekGoal.issued(max(0, seconds))
        await engine.seek(to: max(0, seconds), exact: exact)
    }
}

/// Ladeanzeige im Player: während des Starts Kreisel plus aktueller Schritt („Spuren werden gelesen 38 %“),
/// beim Springen/Nachpuffern nur der Kreisel (wie bisher).
struct PlayerLoadingSteps<E: PlaybackEngine>: View {
    @Environment(\.theme) private var theme
    @ObservedObject var engine: E

    var body: some View {
        let line = StartupSteps.line(engine.startupStatus, dynamicRange: engine.sourceVideoFormatName)
        if theme.stage {
            let starts = line != nil && (engine.isLoading || engine.startupStatus?.awaitingDisplaySwitch == true)
            if starts || engine.isLoading {
                StageLoadingCard(text: starts ? line?.text : nil, percent: starts ? line?.percent : nil)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onChange(of: line, initial: true) { _, l in log(starts ? l : nil) }
            }
        } else if let line, engine.isLoading || engine.startupStatus?.awaitingDisplaySwitch == true {
            VStack(spacing: 28) {
                ProgressView().scaleEffect(2)
                HStack(spacing: 14) {
                    Text(line.text)
                    if let p = line.percent { Text("\(p) %").monospacedDigit().foregroundStyle(.secondary) }
                }
                .font(.headline)
                if let p = line.percent {
                    ProgressView(value: Double(p), total: 100).frame(width: 420)
                }
            }
            .padding(.horizontal, 48).padding(.vertical, OverlayCardMetrics.padding)
            .overlayCard()   // Task 5.4
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(theme.motion.gated(.easeInOut(duration: 0.2)), value: line)
            .onChange(of: line, initial: true) { _, l in log(l) }
        } else if engine.isLoading {
            ProgressView().scaleEffect(2)
        }
    }

    private func log(_ l: StartupStepLine?) {
        if let l { RemoteLog.info("player", "Start: \(l.text)\(l.percent.map { " \($0) %" } ?? "")") }
    }
}
