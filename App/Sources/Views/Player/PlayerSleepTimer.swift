import SwiftUI
import PlayerCore

/// The running sleep timer (logic: PlayerCore `SleepTimer`). Shared, because it goes on over several episodes, each
/// with its own player. In memory only.
@MainActor
final class SleepTimerSession: ObservableObject {
    static let shared = SleepTimerSession()
    @Published private(set) var timer = SleepTimer()

    func set(_ c: SleepTimer.Choice, titleID: String?) {
        timer.set(c, titleID: titleID)
        RemoteLog.info("player", "Schlaf-Timer: \(SleepTimer.name(c, isSeries: true))")
    }

    func titleStarted(_ id: String?) {
        let before = timer
        var t = timer
        t.titleStarted(id)
        guard t != before else { return }
        timer = t
        RemoteLog.info("player", "Schlaf-Timer: gilt für den neuen Titel nicht mehr")
    }

    func extend() {
        timer.extend()
        RemoteLog.info("player", "Schlaf-Timer: verlängert, \(timer.detail(isSeries: true))")
    }

    func finish(_ why: String) {
        timer = SleepTimer()
        RemoteLog.info("player", "Schlaf-Timer: \(why)")
    }
}

/// Notice in the last minute. Takes no focus; Select on the picture extends (PlayerControls).
struct SleepTimerNotice: View {
    let seconds: Int?
    /// Select belongs to another button on screen just now.
    let selectTaken: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        if let seconds {
            VStack {
                HStack {
                    Spacer()
                    HStack(spacing: theme.space.m) {
                        Image(systemName: "moon.zzz.fill").textRole(.sectionTitle)
                        VStack(alignment: .leading, spacing: theme.space.xs) {
                            Text("Pause in \(seconds) s").textRole(.rowTitleEmphasis).monospacedDigit()
                            if !selectTaken {
                                Text("OK drücken: \(SleepTimer.extensionMinutes) Minuten länger").textRole(.rowDetail)
                            }
                        }
                    }
                    .padding(.horizontal, 30).padding(.vertical, 18)
                    .overlayCard()
                }
                Spacer()
            }
            .padding(60)
            .allowsHitTesting(false)
            .transition(.opacity)
        }
    }
}
