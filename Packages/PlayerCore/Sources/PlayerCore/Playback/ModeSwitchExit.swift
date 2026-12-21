import Foundation

/// Geordneter Ausstieg aus dem Player, wenn der Fernseher beim Schließen den Bildmodus zurückschalten muss
/// (z. B. Dolby Vision → SDR-Menü). Ablauf: schwarze Abdeckung → `coverDelay` → Wiedergabe stoppen (die Engine
/// gibt dabei die Anzeige-Kriterien frei) → auf den Moduswechsel warten → `settle` → schließen.
/// Testbar ohne UIKit: der Aufrufer meldet in kurzen Abständen, ob tvOS gerade umschaltet.
public struct ModeSwitchExit: Sendable {
    /// Abdeckung steht, bevor die Bildfläche abgebaut wird.
    public static let coverDelay: Double = 0.25
    /// So lange auf den Beginn eines Wechsels warten; kommt keiner, sofort schließen. Ein Wechsel des
    /// Dynamikumfangs (HDR/Dolby Vision → SDR) beginnt bis zu etwa 1 s nach dem Stopp, bei SDR geht es höchstens
    /// um die Bildrate.
    public static let startGraceHDR: Double = 1.0
    public static let startGraceSDR: Double = 0.2

    /// Wartezeit nach Quellformat (Name des Engine-Formats, z. B. „sdr“, „dolbyVision“; nil = unbekannt → HDR).
    public static func startGrace(sourceFormat: String?) -> Double {
        sourceFormat?.lowercased() == "sdr" ? startGraceSDR : startGraceHDR
    }
    /// Nach dem Ende des Wechsels noch so lange Ruhe.
    public static let settle: Double = 0.3
    /// Höchstens so lange warten (tvOS meldet ein Ende manchmal nie).
    public static let maxWait: Double = 6
    /// The flag was on before the stop and tvOS reports no switch: long enough for one (2.5–2.9 s in the device log).
    public static let stuckWait: Double = 3.5
    /// Abfrage-Abstand.
    public static let pollInterval: Double = 0.1
    /// Schwarze Abdeckung nach der Rückkehr aus dem Hintergrund (keine Bildreste).
    public static let backgroundReturnCover: Double = 0.6

    public enum Step: Equatable, Sendable {
        case wait
        /// Schließen; `reason` fürs Log.
        case close(reason: String)
    }

    private let stoppedAt: Double
    public let startGrace: Double
    /// After a Dolby Vision start tvOS can leave its "switching" flag on for good: then only its messages count, and
    /// the flag again once it went off.
    private var flagStuck: Bool
    /// A switch began after the stop: the way back to the menu's mode.
    private var started = false
    /// tvOS announced it and it has not ended yet.
    private var announced = false
    private var flagSeenOn = false
    private var endedByMessage = false
    /// Something ended: the way back, or (without `started`) only the switch of the playback start.
    private var ended = false
    private var endedAt: Double?

    /// `stoppedAt`: Zeitpunkt, zu dem die Wiedergabe gestoppt wurde (monotone Sekunden). `flagStuck`: the flag was on
    /// already before the stop.
    public init(stoppedAt: Double, startGrace: Double = ModeSwitchExit.startGraceHDR, flagStuck: Bool = false) {
        self.stoppedAt = stoppedAt; self.startGrace = startGrace; self.flagStuck = flagStuck
    }

    /// Messages of tvOS since just before the stop (`AVDisplayManagerModeSwitchStart`/`…End`).
    public mutating func noteStart() {
        announced = true; started = true
        flagSeenOn = false; endedByMessage = false; ended = false; endedAt = nil
    }
    public mutating func noteEnd() { announced = false; endedByMessage = true; ended = true; endedAt = nil }

    /// Neuer Stand: `switching` = tvOS meldet einen laufenden Moduswechsel.
    public mutating func observe(switching: Bool, now: Double) -> Step {
        let waited = now - stoppedAt
        if waited >= Self.maxWait { return .close(reason: "Zeitgrenze \(Int(Self.maxWait)) s") }
        if !switching, flagStuck { flagStuck = false; ended = true }
        if switching, !flagStuck { flagSeenOn = true }
        // The end message counts also while the flag is still on, the flag going off also without the message.
        if !switching, announced, flagSeenOn { announced = false; ended = true }
        if announced { return .wait }
        if switching, !flagStuck, !endedByMessage {
            started = true; ended = true; endedAt = nil   // ends with the next observation without the flag
            return .wait
        }
        if ended {
            let at = endedAt ?? now
            endedAt = at
            guard now - at >= Self.settle else { return .wait }
            if started { return .close(reason: "Moduswechsel fertig") }
            // The way back can still begin.
            return waited >= startGrace ? .close(reason: "kein neuer Moduswechsel") : .wait
        }
        if flagStuck { return waited >= Self.stuckWait ? .close(reason: "Kennzeichen hängt, kein Wechsel gemeldet") : .wait }
        return waited >= startGrace ? .close(reason: "kein Moduswechsel") : .wait
    }
}
