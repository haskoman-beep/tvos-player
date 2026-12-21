import AVKit
import SwiftUI
import PlayerCore

/// Geordneter Ausstieg (Welle C-c, #26) und schwarze Abdeckung nach dem Hintergrund (#20).
/// Die Engine setzt beim Start die Anzeige-Kriterien (Bildrate, HDR/Dolby Vision) und gibt sie bei `stop()` frei;
/// der Fernseher schaltet dann zurück. Schließt der Player sofort, sieht man das Menü während des Umschaltens
/// grau oder verzerrt, manche Fernseher bleiben hängen. Deshalb: Abdeckung → kurz warten → stoppen → den Wechsel
/// abwarten (Plan in PlayerCore `ModeSwitchExit`, höchstens 6 s) → schließen.
/// Während des Ablaufs ist `leaving` gesetzt: alle Fernbedienungs-Befehle sind gesperrt (PlayerScreen).
extension PlayerControls {
    /// Menü/„Andere Quelle“/zu lange im Hintergrund: Fortschritt speichern und geordnet schließen.
    func leaveWithModeSwitch() {
        guard !leaving else { return }
        leave {
            saveProgress()
            orderlyExit { dismiss() }
        }
    }

    /// Ende der Datei. Startet gleich die nächste Folge und ist „HDMI-Modus zwischen Folgen halten“ an, bleibt
    /// der Modus stehen; sonst (Film, letzte Folge, „Noch da?“, Autoplay aus, Up-next abgebrochen) geordnet
    /// schließen. `autoplay` geht unverändert an den Aufrufer (er zeigt z. B. „Noch da?“).
    func finishAtEnd(autoplay: Bool) {
        guard !leaving else { return }
        if prefs.display?.keepsMode(nextStarts: autoplay, hasNext: nextTitle != nil) == true {
            engine.stopKeepingDisplayMode()
            leave { onEnded(autoplay) }
        } else {
            leave { orderlyExit { onEnded(autoplay) } }
        }
    }

    /// „Nächste Folge“ (Karte/Countdown): Modus halten, wenn eingestellt; sonst normaler Stopp (die nächste
    /// Wiedergabe schaltet ohnehin gleich wieder um).
    func stopBeforeNext(_ nextStarts: Bool) {
        if prefs.display?.keepsMode(nextStarts: nextStarts, hasNext: nextTitle != nil) == true {
            engine.stopKeepingDisplayMode()
        } else {
            engine.stop()
        }
    }

    /// Source given up, the next one follows: keep the picture mode (same setting as between episodes). The source list
    /// releases it when it has no other source.
    func stopBeforeFallback() {
        if prefs.display?.keepsMode(nextStarts: true, hasNext: triesNextSource) == true { engine.stopKeepingDisplayMode() } else { engine.stop() }
    }

    /// Kern des Ausstiegs (nur innerhalb von `leave` aufrufen): laufende Aufgaben abbrechen, Ton aus, Abdeckung,
    /// stoppen, Moduswechsel abwarten, dann `close`.
    func orderlyExit(then close: @escaping @MainActor () -> Void) {
        loadTask?.cancel(); recoverTask?.cancel(); addonSubTask?.cancel()
        // Wartezeit auf den Wechsel nach Quellformat (vor dem Stopp lesen, danach ist es zurückgesetzt).
        let grace = ModeSwitchExit.startGrace(sourceFormat: engine.sourceVideoFormatName)
        engine.pause()   // Ton sofort aus; gestoppt wird nach der Abdeckung
        blackCover = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ModeSwitchExit.coverDelay))
            // Before the stop: the flag can hang since a Dolby Vision start, and the start message can come at once.
            let messages = ModeSwitchMessages(), flagBefore = AetherBackend.displayModeSwitchInProgress
            engine.stop()
            // „Inhalt anpassen“ aus: tvOS schaltet nie um, nichts abzuwarten.
            guard AetherBackend.systemMatchesContent != false else { close(); return }
            let clock = { ProcessInfo.processInfo.systemUptime }
            let stoppedAt = clock()
            var plan = ModeSwitchExit(stoppedAt: stoppedAt, startGrace: grace, flagStuck: flagBefore)
            while true {
                messages.drain(into: &plan)
                switch plan.observe(switching: AetherBackend.displayModeSwitchInProgress, now: clock()) {
                case .wait:
                    try? await Task.sleep(for: .seconds(ModeSwitchExit.pollInterval))
                case .close(let reason):
                    RemoteLog.info("player", "Ausstieg: \(reason) nach \(String(format: "%.1f", clock() - stoppedAt)) s (Wartezeit \(grace) s · Kennzeichen vorher \(flagBefore ? "an" : "aus") · Meldungen \(messages.log))")
                    close()
                    return
                }
            }
        }
    }

    /// Zurück aus dem Hintergrund: 0,6 s schwarz, damit keine Bildreste der alten Sitzung zu sehen sind.
    func coverAfterBackground() {
        blackCover = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(ModeSwitchExit.backgroundReturnCover))
            // Inzwischen verlassen: Abdeckung bleibt bis zum Schließen.
            guard !leaving else { return }
            blackCover = false
        }
    }
}

/// Start and end messages of tvOS about the display mode, in order, from `init` on.
@MainActor
private final class ModeSwitchMessages {
    private var waiting: [Bool] = []   // true = start
    private var tokens: [NSObjectProtocol] = []
    private(set) var log = "keine"

    init() {
        for (name, start) in [(Notification.Name.AVDisplayManagerModeSwitchStart, true), (.AVDisplayManagerModeSwitchEnd, false)] {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.note(start) }
            })
        }
    }

    deinit { for t in tokens { NotificationCenter.default.removeObserver(t) } }

    private func note(_ start: Bool) {
        waiting.append(start)
        log = (log == "keine" ? "" : log + ",") + (start ? "Beginn" : "Ende")
    }

    func drain(into plan: inout ModeSwitchExit) {
        for start in waiting { if start { plan.noteStart() } else { plan.noteEnd() } }
        waiting = []
    }
}
