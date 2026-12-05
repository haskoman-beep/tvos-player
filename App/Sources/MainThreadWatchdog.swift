import Foundation
import QuartzCore
import os
import PlayerCore

/// Welle C-b (#8): Hänger des Hauptthreads messen statt fühlen. Ein Beobachter am Haupt-Runloop notiert
/// jeden Schritt; liegt zwischen zwei Schritten (ohne Schlafpause) mehr als 250 ms, geht eine Log-Zeile
/// mit Dauer, letzter Notiz („Brotkrume“) und Speicherverbrauch raus (Regeln in `HitchDetector`).
/// Schalter: Einstellungen › System › Diagnose › „Ruckler protokollieren“ (Standard an, kostet nur einen Zeitstempel je Schritt).
@MainActor
enum MainThreadWatchdog {
    static let settingKey = "diag.hitchLog"
    private static var observer: CFRunLoopObserver?
    private static var detector = HitchDetector()
    /// Letzte kurze Ereignisnotiz (z. B. „Fokus tt123“), erscheint in der Hänger-Zeile.
    private static var lastNote: String?

    // Wave 0 T7: endless-hang watchdog. The run loop observer feeds `HangMonitor`; a background timer checks it
    // every second and keeps `hang.json` (Caches) up to date while the main thread hangs, so a hang that never
    // ends (app killed) is reported at the next launch. The check queue never touches the main actor or RemoteLog.
    /// Shared between the main thread (observer, `note`) and the check queue.
    nonisolated private static let hangState = OSAllocatedUnfairLock(initialState: HangMonitor())
    /// File of an ongoing hang; nil if the Caches directory is unavailable.
    nonisolated private static let hangFileURL: URL? =
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("hang.json")
    private static var hangTimer: DispatchSourceTimer?
    private static var lastRunReported = false

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    }

    /// Beim Start und nach Umschalten aufrufen.
    static func apply() {
        if isEnabled { reportLastRun() }
        isEnabled ? start() : stop()
    }

    static func note(_ s: String) {
        guard observer != nil else { return }
        lastNote = s
        hangState.withLock { $0.note(s) }
    }

    /// Once per launch, before the check timer starts: a hang file left by the previous run (main thread was
    /// still stuck when the app ended) goes to the log as an error and is removed.
    static func reportLastRun() {
        guard !lastRunReported else { return }
        lastRunReported = true
        guard let url = hangFileURL, let data = try? Data(contentsOf: url) else { return }
        try? FileManager.default.removeItem(at: url)
        if let r = HangReport.decode(data) {
            RemoteLog.error("ruckler", HangReport.text(r))
        } else {
            RemoteLog.info("ruckler", "Hänger-Datei vom letzten Lauf unlesbar, verworfen")
        }
    }

    private static func start() {
        guard observer == nil else { return }
        detector = HitchDetector()
        let activities: CFRunLoopActivity = [.entry, .beforeTimers, .beforeSources, .beforeWaiting, .afterWaiting, .exit]
        let obs = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, activities.rawValue, true, 0) { _, activity in
            // Läuft auf dem Hauptthread (Beobachter am Haupt-Runloop).
            MainActor.assumeIsolated { MainThreadWatchdog.observe(activity) }
        }
        observer = obs
        CFRunLoopAddObserver(CFRunLoopGetMain(), obs, .commonModes)
        hangState.withLock { $0 = HangMonitor() }
        let timer = makeHangTimer()
        hangTimer = timer
        timer.resume()
        RemoteLog.info("ruckler", "Hänger-Wächter an (ab \(Int(HitchDetector.defaultThreshold * 1000)) ms)")
    }

    private static func stop() {
        guard let obs = observer else { return }
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), obs, .commonModes)
        observer = nil
        lastNote = nil
        hangTimer?.cancel()
        hangTimer = nil
        // The main thread runs here, so a reported hang is over: drop its file unless the timer did already.
        let ended = hangState.withLock { (m: inout HangMonitor) -> Bool in
            let e = m.takeHangEnded()
            m = HangMonitor()
            return e
        }
        if ended, let url = hangFileURL { try? FileManager.default.removeItem(at: url) }
        RemoteLog.info("ruckler", "Hänger-Wächter aus")
    }

    private static func observe(_ activity: CFRunLoopActivity) {
        let now = CACurrentMediaTime()
        let sleeping = activity == .beforeWaiting
        let waking = activity == .afterWaiting
        hangState.withLock { (m: inout HangMonitor) in
            if waking { m.didWake(at: now) } else { m.step(at: now) }
            if sleeping { m.willSleep(at: now) }
        }
        if let h = detector.step(at: now) {
            let mb = ImagePipeline.footprint().map { Int($0 / UInt64(ImageCacheBudget.mb)) }
            RemoteLog.info("ruckler", HitchDetector.text(h, note: lastNote, footprintMB: mb))
        }
        if activity == .beforeWaiting, let h = detector.willSleep(at: now) {
            RemoteLog.info("ruckler", HitchDetector.text(h, note: lastNote, footprintMB: nil))
        }
    }

    /// Built outside the main actor so the handler closure is not main-actor isolated (it runs on the check queue).
    nonisolated private static func makeHangTimer() -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "hang-watch", qos: .utility))
        timer.schedule(deadline: .now() + 1, repeating: 1, leeway: .milliseconds(100))
        timer.setEventHandler { MainThreadWatchdog.checkHang() }
        return timer
    }

    /// Check queue, every second: write the ongoing hang (latest duration) atomically, remove the file when it ended.
    nonisolated private static func checkHang() {
        let now = CACurrentMediaTime()
        let wall = Date().timeIntervalSince1970
        let (report, ended) = hangState.withLock { (m: inout HangMonitor) -> (HangReport?, Bool) in
            if let r = m.check(at: now, wallClock: wall) { return (r, false) }
            return (nil, m.takeHangEnded())
        }
        guard let url = hangFileURL else { return }
        if let report, let data = HangReport.encode(report) {
            try? data.write(to: url, options: .atomic)
        } else if ended {
            try? FileManager.default.removeItem(at: url)
        }
    }
}
