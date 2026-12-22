import Foundation
import Network
import os
import PlayerCore
import UIKit

/// Ereignis-Log: os_log, Verlauf auf dem Gerät (`LogRing`, Caches/log-ring.json, alle 30 s) und – nur wenn
/// eingeschaltet – Sendung an den am Fernseher gewählten Log-Empfänger im Heimnetz (Bonjour `_playerlog._tcp`).
/// Task 1.5 (SEC-2): Fern-Log standardmäßig aus; gesendet wird nur an den Dienstnamen aus den Geräte-Einstellungen,
/// jede Sendung trägt `X-Player-Sig` (HMAC-SHA256 mit dem Geheimnis von der Handy-Seite). Bis zur Sendung bleiben
/// die letzten 2000 Zeilen im Speicher (`LogOutbox`); was darüber hinaus verloren geht, steht als Zeile im Log.
/// Wave 2 task 7 (SEC-07): each connection first asks `POST /hello` with a fresh nonce; only when the receiver proves
/// the shared secret (`X-Receiver-Proof`) do the lines follow on the same connection, signed together with the time
/// (`X-Player-Time`) against replay. Without a valid proof nothing is sent and the status shows
/// „Empfänger nicht bestätigt“.
@MainActor
final class RemoteLog {
    static let shared = RemoteLog()
    private let os = Logger(subsystem: "de.haskoman.player", category: "app")
    private var pending = LogOutbox()
    private var ring: LogRing
    private var ringDirty = false
    private let ringURL: URL?
    private var browser: NWBrowser?
    /// Angekündigte Empfänger nach Dienstname.
    private var found: [String: NWEndpoint] = [:]
    private var enabled = false
    private var receiver: String?
    private var secret: String?
    private var sending = false
    /// Number of the current send attempt; a late or second `finished` for an older attempt is ignored.
    private var attempt = 0
    /// A receiver that accepts the connection and then stays silent must not stop the remote log for good.
    private static let attemptTimeout: TimeInterval = 15
    /// The last `/hello` to the chosen receiver got no valid proof (wave 2 task 7).
    private var unconfirmed = false
    private let session = String(UUID().uuidString.prefix(8))
    private let iso = ISO8601DateFormatter()

    private init() {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(LogRing.fileName)
        ringURL = url
        ring = Self.loadRing(url)
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in Task { @MainActor in RemoteLog.shared.flush() } }
        Timer.scheduledTimer(withTimeInterval: LogRing.saveInterval, repeats: true) { _ in
            Task { @MainActor in RemoteLog.shared.saveRing() }
        }
        // Wave 0: memory line every minute (footprint, free memory, highest footprint so far).
        Timer.scheduledTimer(withTimeInterval: MemoryLine.interval, repeats: true) { _ in
            Task { @MainActor in RemoteLog.shared.logMemory() }
        }
        // Also on the way into the background (same observer pattern as FocusVideoPlayer): tvOS may end a suspended
        // app without notice, the last up to 30 s of lines would be lost otherwise.
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil,
                                                   queue: .main) { _ in
            // queue .main: already on the main thread, so save right here instead of in a later Task.
            MainActor.assumeIsolated {
                RemoteLog.info("app", "Hintergrund")   // review W3b: leaving the app, not a crash
                RemoteLog.shared.logMemory(reason: "Hintergrund")   // wave 0
                RemoteLog.shared.flush()
                RemoteLog.shared.saveRing(now: true)
            }
        }
        // Review W3b (build 5 device test 1: three restarts on the home page, crash or exit?): one line per
        // lifecycle step; a restart without „Hintergrund“/„beendet“ before it was a crash or a kill.
        let lifecycle: [(Notification.Name, String)] = [
            (UIApplication.willResignActiveNotification, "inaktiv"),
            (UIApplication.didBecomeActiveNotification, "aktiv"),
            (UIApplication.didReceiveMemoryWarningNotification, "Speicherwarnung"),
        ]
        for (name, text) in lifecycle {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    RemoteLog.info("app", text)
                    // Wave 0: the memory state at the warning, after the existing line.
                    if name == UIApplication.didReceiveMemoryWarningNotification {
                        RemoteLog.shared.logMemory(reason: "Speicherwarnung")
                    }
                }
            }
        }
        _ = NotificationCenter.default.addObserver(forName: UIApplication.willTerminateNotification, object: nil,
                                                   queue: .main) { _ in
            MainActor.assumeIsolated {
                RemoteLog.info("app", "beendet")
                RemoteLog.shared.saveRing(now: true)
            }
        }
    }

    static func info(_ cat: String, _ msg: String) { shared.add("info", cat, msg) }

    // MARK: Memory (wave 0)

    /// Highest footprint of this process seen by `logMemory` so far.
    private var memoryPeak: UInt64?

    /// One line `speicher: RAM … · frei … · Spitze …` (format in PlayerCore `MemoryLine`).
    private func logMemory(reason: String? = nil) {
        let footprint = ImagePipeline.footprint()
        if let footprint { memoryPeak = max(memoryPeak ?? 0, footprint) }
        let available = UInt64(clamping: os_proc_available_memory())
        RemoteLog.info(MemoryLine.category, MemoryLine.text(footprintBytes: footprint, availableBytes: available,
                                                            peakBytes: memoryPeak, reason: reason))
    }
    static func error(_ cat: String, _ msg: String) { shared.add("error", cat, msg) }

    // MARK: Messpunkte (Task 1.8)

    /// Startzeitpunkt der `start.*`-Messpunkte; `AppModel.init` setzt ihn als Erstes.
    static var launch = ContinuousClock.now
    /// Schon gemeldete Einmal-Messpunkte (`once: true`), je Prozess.
    private static var metricsOnce: Set<Metric> = []

    /// Messzeile `metric: <name> <ms> · <feld> <wert> …` (Namen und Format in PlayerCore `Metric`).
    static func metric(_ m: Metric, ms: Int, fields: KeyValuePairs<String, String> = [:], once: Bool = false) {
        if once { guard metricsOnce.insert(m).inserted else { return } }
        info(Metric.category, Metric.line(m, ms: ms, fields: fields))
    }

    /// Millisekunden seit `launch`.
    static func msSinceLaunch() -> Int { Metric.ms(launch.duration(to: ContinuousClock.now)) }

    /// `start.usable`, genau einmal je Start, vom ersten bedienbaren Bildschirm: Startseite mit Hero (erster Fokus
    /// auf „Abspielen“ oder in den Reihen), Startseite ohne Hero, Profilwahl oder „Profile nicht lesbar“.
    /// `at` = Zeitpunkt, ab dem der Bildschirm bedienbar war; `weg` sagt, welcher Bildschirm es war.
    static func startUsable(_ way: String, at: ContinuousClock.Instant = ContinuousClock.now) {
        metric(.startUsable, ms: Metric.ms(launch.duration(to: at)), fields: ["weg": way], once: true)
        // Wave 0: the home page itself, measured from the profile choice when the picker was shown.
        guard way != "profilwahl", way != "wiederherstellung" else { return }
        let from = pickedAt ?? launch
        metric(.homeUsable, ms: Metric.ms(from.duration(to: at)),
               fields: ["weg": way, "ab": pickedAt == nil ? "start" : "profilwahl"], once: true)
    }

    /// Wave 0: moment the profile was chosen in the picker at launch (origin of `home.usable` then).
    private static var pickedAt: ContinuousClock.Instant?

    /// Wave 0: `start.profilePicked`, once per start, from the picker's callback.
    static func profilePicked() {
        guard pickedAt == nil else { return }
        let now = ContinuousClock.now
        pickedAt = now
        metric(.startProfilePicked, ms: Metric.ms(launch.duration(to: now)), once: true)
    }

    // MARK: Einstellungen

    /// Vom AppModel bei jeder Änderung der Geräte-Einstellungen oder der Profile (Geheimnis `playerlog`).
    func configure(enabled: Bool, receiver: String?, secret: String?) {
        let changed = enabled != self.enabled || receiver != self.receiver || secret != self.secret
        self.enabled = enabled
        self.receiver = receiver
        self.secret = secret
        if changed { unconfirmed = false }
        if enabled { startBrowsing() }
        if changed { flush() }
    }

    /// Sucht Empfänger (Auswahl in Einstellungen › System › Fern-Log und zum Senden). Läuft danach weiter.
    func startBrowsing() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_playerlog._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { results, _ in
            let named = Dictionary(results.compactMap { r -> (String, NWEndpoint)? in
                if case let .service(name, _, _, _) = r.endpoint { return (name, r.endpoint) }
                return nil
            }, uniquingKeysWith: { a, _ in a })
            Task { @MainActor in
                RemoteLog.shared.found = named
                RemoteLog.shared.flush()
            }
        }
        b.start(queue: .main)
        browser = b
    }

    /// Gefundene Dienstnamen, sortiert.
    var foundReceivers: [String] { found.keys.sorted() }

    var status: RemoteLogTarget.Status {
        RemoteLogTarget.status(enabled: enabled, receiver: receiver, secret: secret, found: Array(found.keys),
                               unconfirmed: unconfirmed)
    }

    /// Verlauf für die Seite „Diagnose“, neueste Zeile zuerst.
    func recent(_ limit: Int, errorsOnly: Bool) -> [LogLine] { ring.recent(limit, errorsOnly: errorsOnly) }

    // MARK: Zeilen

    /// Jede Zeile läuft durch `LogRedact.text`: Adressen nur mit Schema + Host (+ Dateiname/IMDb-ID),
    /// Schlüssel in Pfad/Query (Debrid, AIOStreams, Torrentio) landen weder im os_log, im Verlauf noch beim Empfänger.
    private func add(_ level: String, _ cat: String, _ raw: String) {
        let msg = LogRedact.text(raw)
        if level == "error" { os.error("\(cat, privacy: .public): \(msg, privacy: .public)") }
        else { os.info("\(cat, privacy: .public): \(msg, privacy: .public)") }
        let line = LogLine(time: iso.string(from: Date()), session: session, level: level, category: cat, message: msg)
        ring.append(line)
        ringDirty = true
        pending.append(line)
    }

    func flush() {
        guard !sending, let batch = pending.next(), let key = secret,
              let name = RemoteLogTarget.pick(enabled: enabled, receiver: receiver, secret: key, found: Array(found.keys)),
              let target = found[name] else { return }
        guard let body = try? JSONEncoder().encode(batch.lines) else { return }
        sending = true
        self.attempt += 1
        let attempt = self.attempt
        let c = NWConnection(to: target, using: .tcp)
        let nonce = LogSignature.newNonce()
        let hello = "POST /hello HTTP/1.1\r\nHost: player\r\n\(LogSignature.nonceHeader): \(nonce)\r\n"
            + "Content-Length: 0\r\n\r\n"
        c.stateUpdateHandler = { st in
            switch st {
            case .ready:
                c.send(content: Data(hello.utf8), completion: .contentProcessed { err in
                    guard err == nil else {
                        c.cancel()
                        Task { @MainActor in RemoteLog.shared.finished(attempt: attempt, sent: nil, confirmed: nil, receiver: name) }
                        return
                    }
                    RemoteLog.readHead(c) { answer in
                        guard let answer else {
                            // No answer at all (connection lost): try again with the next flush.
                            c.cancel()
                            Task { @MainActor in RemoteLog.shared.finished(attempt: attempt, sent: nil, confirmed: nil, receiver: name) }
                            return
                        }
                        guard LogSignature.receiverConfirmed(response: answer, nonce: nonce, secret: key) else {
                            c.cancel()
                            Task { @MainActor in RemoteLog.shared.finished(attempt: attempt, sent: nil, confirmed: false, receiver: name) }
                            return
                        }
                        RemoteLog.sendLines(c, body: body, secret: key) { ok in
                            Task { @MainActor in
                                RemoteLog.shared.finished(attempt: attempt, sent: ok ? batch : nil, confirmed: true, receiver: name)
                            }
                        }
                    }
                })
            case .failed, .waiting:
                c.cancel()
                Task { @MainActor in RemoteLog.shared.finished(attempt: attempt, sent: nil, confirmed: nil, receiver: name) }
            default: break
            }
        }
        c.start(queue: .main)
        // Watchdog: the attempt ends after `attemptTimeout` at the latest (connection cancelled, lines kept).
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.attemptTimeout) {
            MainActor.assumeIsolated {
                guard RemoteLog.shared.sending, RemoteLog.shared.attempt == attempt else { return }
                c.cancel()
                RemoteLog.shared.finished(attempt: attempt, sent: nil, confirmed: nil, receiver: name)
            }
        }
    }

    /// Second request on the confirmed connection: the lines, signed together with the current time.
    private nonisolated static func sendLines(_ c: NWConnection, body: Data, secret: String,
                                              done: @escaping @Sendable (Bool) -> Void) {
        let time = Int(Date().timeIntervalSince1970)
        let sig = LogSignature.sign(body: body, time: time, secret: secret)
        let head = "POST /log HTTP/1.1\r\nHost: player\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\n"
            + "\(LogSignature.timeHeader): \(time)\r\n\(LogSignature.header): \(sig)\r\nConnection: close\r\n\r\n"
        var req = Data(head.utf8)
        req.append(body)
        c.send(content: req, completion: .contentProcessed { err in
            c.receive(minimumIncompleteLength: 1, maximumLength: 512) { data, _, _, _ in
                let ok = err == nil && (data.map { String(decoding: $0, as: UTF8.self).contains(" 200 ") } ?? false)
                c.cancel()
                done(ok)
            }
        })
    }

    /// Reads up to the end of the HTTP answer head (blank line), at most 4 KiB; nil when the connection ends first.
    private nonisolated static func readHead(_ c: NWConnection, _ have: Data = Data(),
                                             done: @escaping @Sendable (Data?) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
            var buf = have
            if let data { buf.append(data) }
            if buf.range(of: Data("\r\n\r\n".utf8)) != nil { return done(buf) }
            guard error == nil, !isComplete else { return done(nil) }   // cut off: no answer, not a refusal
            guard buf.count < 4096 else { return done(buf) }   // no head end: not a valid proof answer
            readHead(c, buf, done: done)
        }
    }

    /// `confirmed`: result of `/hello` (nil when the connection failed or timed out before an answer).
    /// Only the first call for the current attempt counts.
    /// `sent`: the batch the receiver took, nil when it did not arrive.
    private func finished(attempt: Int, sent: LogOutbox.Batch?, confirmed: Bool?, receiver name: String) {
        guard sending, attempt == self.attempt else { return }
        if let sent { pending.confirm(sent) }
        if let confirmed, confirmed == unconfirmed {
            unconfirmed = !confirmed
            if confirmed { RemoteLog.info("log", "Empfänger \(name) bestätigt") }
            else { RemoteLog.error("log", "Empfänger \(name) nicht bestätigt, Zeilen bleiben im Puffer") }
        }
        sending = false
        // Package C (A-5): a backlog goes out at once instead of 500 lines every 5 s.
        if let sent, sent.lines.count >= LogOutbox.defaultBatchLimit { flush() }
    }

    // MARK: Verlauf auf dem Gerät

    /// Review of Phase 0b: lines logged after the background observer above ran (result of the save drain) are
    /// sent and written at once.
    func persistNow() { flush(); saveRing(now: true) }

    /// `now`: write at once on the calling thread (going into the background), otherwise off the main thread.
    private func saveRing(now: Bool = false) {
        guard ringDirty, let url = ringURL, let data = try? JSONEncoder().encode(ring) else { return }
        ringDirty = false
        if now { try? data.write(to: url, options: .atomic); return }
        Task.detached(priority: .utility) { try? data.write(to: url, options: .atomic) }
    }

    /// Gespeicherter Verlauf (die neuesten Zeilen bis zur aktuellen Größe), sonst leer.
    private static func loadRing(_ url: URL?) -> LogRing {
        var ring = LogRing()
        guard let url, let data = try? Data(contentsOf: url),
              let stored = try? JSONDecoder().decode(LogRing.self, from: data) else { return ring }
        for line in stored.snapshot().suffix(ring.capacity) { ring.append(line) }
        return ring
    }
}
