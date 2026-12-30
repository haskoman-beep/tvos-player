import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass
import GameController
import AetherFEL
import PlayerCore

// MARK: Vorschaubilder aus der Engine

/// Ein Vorschaubild und die Zeit, die es wirklich zeigt (nächstes dekodierbares Bild, kann vom Ziel abweichen).
struct ScrubStill {
    let image: CGImage
    let seconds: Double
}

/// Standard für Backends ohne Vorschau.
extension PlaybackEngine {
    var supportsScrubPreview: Bool { false }
    func scrubPreview(at seconds: Double, refined: Bool, maxWidth: Int) async -> ScrubStill? { nil }
    func endScrubPreview() async {}
}

/// AetherEngine 7.71.2: `scrubPreviewFrame` liest nur schon geladene Segmente bzw. den Paketpuffer, öffnet nie
/// eine zweite Verbindung und sucht nie in der Wiedergabe. `supportsCacheBackedStills` = Quelle liefert Standbilder
/// (nicht z. B. Dolby Vision Profil 5 ohne Umformung). Nach dem Spulen die Still-Dekoder freigeben.
extension AetherBackend {
    /// X0/I1: DV Profile 5 has stills with the reshaping trait (for the pause probe), but keeps no scrub previews.
    var supportsScrubPreview: Bool { engine.supportsCacheBackedStills && !profile5KeepsOldPreviews }
    func scrubPreview(at seconds: Double, refined: Bool, maxWidth: Int) async -> ScrubStill? {
        guard supportsScrubPreview else { return nil }
        // `isCancelled: { false }` genügt: die Engine prüft zusätzlich `Task.isCancelled`, und der Aufruf läuft
        // strukturiert im `previewTask` des ScrubController (dessen Abbruch beendet die Abfrage).
        guard let f = await engine.scrubPreviewFrame(atSeconds: seconds, refined: refined, maxWidth: maxWidth,
                                                     isCancelled: { false }) else { return nil }
        return ScrubStill(image: f.image, seconds: f.actualSeconds)
    }
    func endScrubPreview() async { await engine.releaseScrubPreviewDecoders() }
}

// MARK: Spul-Steuerung

/// Spulen über die Touchfläche (Welle C-c, #18): Wischen mit Beschleunigung, Drehrad am Außenring, Vorschau,
/// Select bestätigt, Menü bricht ab. Logik: `ScrubPlanner` (PlayerCore). Eine Wiedergabe = ein Controller.
@MainActor
final class ScrubController: ObservableObject {
    @Published private(set) var isActive = false
    @Published private(set) var target: Double = 0
    @Published private(set) var preview: CGImage?
    /// Zeit des gezeigten Bildes (kann vom Ziel abweichen, solange das neue lädt).
    @Published private(set) var previewTime: Double?
    /// Task 3.5 (W-B-7): 2-s field of the time the shown image was requested for (the image's own time can be a
    /// keyframe further away). Set together with `preview`.
    private var previewField: Int?
    /// Welle G-a: Schnellsuchlauf (◀/▶ gehalten): Geschwindigkeit mit Vorzeichen, nil = nichts gehalten.
    @Published private(set) var holdSpeed: Double?
    /// Ziel steht an der Grenze (Anfang, Dateiende, vor dem Abspann).
    @Published private(set) var holdAtLimit = false

    private var planner = ScrubPlanner()
    private var cache = ScrubPreviewCache<ScrubStill>(capacity: 48)
    private let input = RemoteTouchInput()
    private var previewTask: Task<Void, Never>?
    private var idleTask: Task<Void, Never>?
    private var fetching = false
    /// Wechselt mit jedem Spul-Ende: ein abgebrochener alter Vorschau-Task setzt `fetching` nicht mehr zurück.
    private var previewGen = 0
    private var usedPreview = false

    /// Von PlayerControls beim Erscheinen gesetzt.
    private var canScrub: () -> Bool = { false }
    private var position: () -> Double = { 0 }
    private var duration: () -> Double = { 0 }
    private var edges: () -> [Double] = { [] }
    private var supportsPreview: () -> Bool = { false }
    private var fetch: (Double, Bool) async -> ScrubStill? = { _, _ in nil }
    private var release: () async -> Void = {}
    /// Schnellsuchlauf: Ausgangsstelle (verbraucht einen gesammelten ±10-s-Sprung) und Obergrenze ab einer Stelle.
    private var holdAllowed: () -> Bool = { false }
    private var holdOrigin: (Bool) -> Double = { _ in 0 }
    private var holdLimit: (Double) -> Double = { _ in .greatestFiniteMagnitude }
    private var holdTask: Task<Void, Never>?
    /// Welle F-h/F-h3: senkrechter Wisch (Spur-Panel je Stil). tvOS meldet ihn nicht als `onMoveCommand`.
    private var swipe: (TrackPanelGesture) -> Void = { _ in }

    static let previewWidth = 480
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    func attach<E: PlaybackEngine>(engine: E, canScrub: @escaping () -> Bool, edges: @escaping () -> [Double],
                                   holdAllowed: @escaping () -> Bool,
                                   holdOrigin: @escaping (Bool) -> Double, holdLimit: @escaping (Double) -> Double,
                                   swipe: @escaping (TrackPanelGesture) -> Void, verticalQuiet: @escaping () -> Bool = { false }) {
        self.canScrub = canScrub
        self.swipe = swipe
        self.edges = edges
        self.holdAllowed = holdAllowed
        self.holdOrigin = holdOrigin
        self.holdLimit = holdLimit
        position = { [weak engine] in engine?.currentTime ?? 0 }
        duration = { [weak engine] in engine?.duration ?? 0 }
        supportsPreview = { [weak engine] in engine?.supportsScrubPreview ?? false }
        fetch = { [weak engine] t, refined in await engine?.scrubPreview(at: t, refined: refined, maxWidth: ScrubController.previewWidth) }
        release = { [weak engine] in await engine?.endScrubPreview() }
        input.onPan = { [weak self] dx, vx in self?.pan(dx, vx) }
        input.onPanEnded = { [weak self] in self?.planner.panEnded() }
        input.onSwipe = { [weak self] g in self?.swipe(g) }
        input.verticalQuiet = verticalQuiet
        input.onTouch = { [weak self] x, y in self?.touch(x, y) }
        input.onTouchEnded = { [weak self] in self?.planner.touchEnded() }
        input.onHoldBegan = { [weak self] forward in self?.holdBegan(forward) }
        input.onHoldEnded = { [weak self] in self?.holdEnded() }
        input.canHold = { [weak self] in self?.canHold() ?? false }
        input.start()
    }

    /// Player verschwindet (auch fürs Spur-Panel): Eingaben abmelden, laufendes Spulen verwerfen.
    func detach() {
        input.stop()
        _ = cancel(log: false)
    }

    /// ◀/▶ kommt kurz nach einer Wischbewegung (die Geste löst sie mit aus): nicht als ±10-s-Sprung werten.
    func suppressesMove() -> Bool { planner.suppressesMove(now: Self.now) }

    /// ◀/▶-Klick während des Spulens: Ziel um 10 s verschieben.
    func nudge(_ seconds: Double) {
        if planner.nudge(seconds, now: Self.now) { publish() }
    }

    /// Select/Play: Ziel übernehmen (nil = nichts zu springen).
    func confirm() -> Double? {
        let t = planner.confirm()
        end()
        RemoteLog.info("spulen", t.map { "bestätigt → \(Int($0))s" } ?? "bestätigt ohne Änderung")
        return t
    }

    /// Menü: verwerfen. true = es lief ein Spulen (Taste verbraucht).
    func cancel(log: Bool = true) -> Bool {
        guard planner.cancel() else { return false }
        end()
        if log { RemoteLog.info("spulen", "abgebrochen") }
        return true
    }

    // MARK: Eingaben

    private func pan(_ dx: Double, _ vx: Double) {
        guard planner.isActive || canScrub() else { return }
        let was = planner.isActive
        prepare(was)
        if planner.pan(deltaX: dx, velocityX: vx, position: position(), duration: duration(), now: Self.now) || planner.isActive != was {
            publish()
        }
    }

    private func touch(_ x: Double, _ y: Double) {
        guard planner.isActive || canScrub() else { planner.touchEnded(); return }
        let was = planner.isActive
        prepare(was)
        if planner.touch(x: x, y: y, position: position(), duration: duration(), now: Self.now) || planner.isActive != was {
            publish()
        }
    }

    /// ◀/▶ gehalten (`FastSeek.holdThreshold`): Ziel läuft mit steigender Geschwindigkeit, bis losgelassen wird.
    /// Gleiche Bedingung für den Recognizer (`gestureRecognizerShouldBegin`) und den Beginn (R1 M4).
    private func canHold() -> Bool { holdAllowed() && (planner.isActive || canScrub()) }

    private func holdBegan(_ forward: Bool) {
        guard canHold() else { return }
        let was = planner.isActive
        prepare(was)
        let from = was ? planner.target : holdOrigin(forward)
        let upper = holdLimit(from)
        planner.holdBegin(forward: forward, position: from, duration: duration(), upper: upper, now: Self.now)
        RemoteLog.info("spulen", "Schnellsuchlauf \(forward ? "vor" : "zurück") ab \(Int(planner.target))s"
            + (upper < .greatestFiniteMagnitude ? " · Grenze \(Int(upper))s" : ""))
        publish()
        holdTask?.cancel()
        holdTask = Task { [weak self] in
            var lastSpeed: Double?
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(FastSeek.tick))
                guard let self, !Task.isCancelled, self.planner.isHolding else { return }
                let moved = self.planner.holdTick(now: Self.now)
                let sp = self.planner.holdSpeed(now: Self.now)
                if sp != lastSpeed, let sp {
                    lastSpeed = sp
                    RemoteLog.info("spulen", "Schnellsuchlauf \(FastSeek.label(speed: sp)) bei \(Int(self.planner.target))s")
                }
                if moved || sp != self.holdSpeed || self.planner.holdAtLimit != self.holdAtLimit { self.publish() }
            }
        }
    }

    /// Losgelassen: Ziel bleibt stehen; Select/Play springt, Menü verwirft.
    private func holdEnded() {
        guard planner.isHolding else { return }
        holdTask?.cancel(); holdTask = nil
        planner.holdEnd(now: Self.now)
        RemoteLog.info("spulen", "Schnellsuchlauf losgelassen bei \(Int(planner.target))s\(planner.holdAtLimit ? " (Grenze)" : "")")
        publish()
    }

    private func prepare(_ active: Bool) {
        if !active { planner.snapEdges = edges() }
    }

    private func publish() {
        let started = !isActive && planner.isActive
        isActive = planner.isActive
        target = planner.target
        holdSpeed = planner.holdSpeed(now: Self.now)
        holdAtLimit = planner.holdAtLimit
        guard isActive else { return }
        if started {
            RemoteLog.info("spulen", "Beginn bei \(Int(planner.origin))s · Vorschau \(supportsPreview() ? "ja" : "nein (Quelle liefert keine Standbilder)")")
            startIdleWatch()
        }
        requestPreview()
    }

    private func end() {
        isActive = false
        holdTask?.cancel(); holdTask = nil
        holdSpeed = nil; holdAtLimit = false
        previewTask?.cancel(); previewTask = nil
        idleTask?.cancel(); idleTask = nil
        preview = nil; previewTime = nil; previewField = nil
        previewGen &+= 1; fetching = false
        // Bilder nicht über das Spulen hinaus halten (bis zu 48 × 480 px); die Engine behält ihre eigenen.
        cache.reset()
        if usedPreview {
            usedPreview = false
            Task { await release() }
        }
    }

    private func startIdleWatch() {
        idleTask?.cancel()
        idleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                if self.planner.idleExpired(now: Self.now) {
                    RemoteLog.info("spulen", "ohne Eingabe → verworfen")
                    _ = self.cancel(log: false)
                    return
                }
            }
        }
    }

    // MARK: Vorschau

    /// Grobes Bild je 2-s-Feld (aus dem Zwischenspeicher oder neu), nach kurzer Ruhe ein genaues für das Ziel.
    /// Immer nur eine Abfrage gleichzeitig; danach gilt das dann aktuelle Ziel.
    private func requestPreview() {
        guard supportsPreview() else { return }
        if let hit = cache.value(at: target) { show(hit, for: target) }
        guard !fetching else { return }
        previewTask?.cancel()
        let gen = previewGen
        previewTask = Task { [weak self] in await self?.runPreview(gen) }
    }

    private func show(_ img: ScrubStill, for t: Double) {
        preview = img.image; previewTime = img.seconds
        previewField = ScrubPreviewCache<ScrubStill>.key(t)
    }

    /// Task 3.5 (W-B-7): the image for the card. Hidden (placeholder) as soon as the target is more than one 2-s
    /// field away from the time the image was made for, instead of an old image under the new target time.
    var currentPreview: CGImage? {
        guard let preview, let f = previewField else { return nil }
        return abs(ScrubPreviewCache<ScrubStill>.key(target) - f) <= 1 ? preview : nil
    }

    private func runPreview(_ gen: Int) async {
        fetching = true
        defer { if gen == previewGen { fetching = false } }
        var lastCoarse: Int?
        while !Task.isCancelled, isActive {
            let t = target, key = ScrubPreviewCache<ScrubStill>.key(t)
            if key != lastCoarse, cache.value(at: t) == nil {
                lastCoarse = key
                usedPreview = true
                let img = await fetch(t, false)
                guard !Task.isCancelled, isActive else { return }
                if let img {
                    cache.store(img, at: t)
                    if ScrubPreviewCache<ScrubStill>.key(target) == key { show(img, for: t) }
                }
                continue
            }
            // Ziel ruht: genaues Bild für genau diese Stelle (nicht zwischengespeichert).
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, isActive else { return }
            guard target == t else { continue }
            usedPreview = true
            if let img = await fetch(t, true), !Task.isCancelled, isActive, target == t { show(img, for: t) }
            // Bis zur nächsten Bewegung nichts mehr tun.
            while !Task.isCancelled, isActive, target == t { try? await Task.sleep(for: .milliseconds(100)) }
        }
    }
}

// MARK: Touchfläche (UIKit/GameController)

/// Wischbewegung über einen Pan-Recognizer am Fenster (erreicht jede fokussierte Ansicht, stört den Fokus
/// nicht) und absolute Fingerposition über `GCMicroGamepad` (für das Drehrad). Beim Abmelden wird der
/// vorige Gamepad-Zustand wiederhergestellt.
@MainActor
final class RemoteTouchInput: NSObject, UIGestureRecognizerDelegate {
    var onPan: (Double, Double) -> Void = { _, _ in }
    var onPanEnded: () -> Void = {}
    /// Welle F-h: Wischbewegung endete senkrecht (`TrackPanelEntry.isSwipeDown`/`isSwipeUp`); F-h3: beide Richtungen.
    var onSwipe: (TrackPanelGesture) -> Void = { _ in }
    /// Welle F-h2 R1: senkrechtes Wischen gehört gerade jemand anderem (offenes Spur-Panel): nichts melden, nichts loggen.
    var verticalQuiet: () -> Bool = { false }
    var onTouch: (Double, Double) -> Void = { _, _ in }
    var onTouchEnded: () -> Void = {}
    /// Welle G-a: ◀/▶ gehalten (true = vor) bzw. losgelassen.
    var onHoldBegan: (Bool) -> Void = { _ in }
    var onHoldEnded: () -> Void = {}
    /// Halten darf beginnen (sonst scheitert der Recognizer und der Druck läuft normal weiter, z. B. Up-next abbrechen).
    var canHold: () -> Bool = { false }

    private var recognizer: UIPanGestureRecognizer?
    private var holdRecognizer: ArrowHoldRecognizer?
    private var lastTranslation: CGFloat = 0
    /// Je Gamepad der vorige Zustand (absolute Werte, Handler), beim Abmelden zurückgesetzt.
    private var pads: [(pad: GCMicroGamepad, absolute: Bool, handler: GCControllerDirectionPadValueChangedHandler?)] = []
    private var connectObserver: NSObjectProtocol?

    func start() {
        stop()
        if let window = PlayerWindow.key {
            let g = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
            g.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            g.cancelsTouchesInView = false
            g.delaysTouchesBegan = false
            g.delaysTouchesEnded = false
            g.delegate = self
            window.addGestureRecognizer(g)
            recognizer = g
            let h = ArrowHoldRecognizer(target: self, action: #selector(handleHold(_:)))
            h.delegate = self
            window.addGestureRecognizer(h)
            holdRecognizer = h
        } else {
            RemoteLog.info("spulen", "kein Fenster für die Wischgeste")
        }
        attachPads()
        connectObserver = NotificationCenter.default.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.attachPads() }
        }
    }

    func stop() {
        if let g = recognizer { g.view?.removeGestureRecognizer(g) }
        recognizer = nil
        if let h = holdRecognizer { h.view?.removeGestureRecognizer(h) }
        holdRecognizer = nil
        for p in pads {
            p.pad.dpad.valueChangedHandler = p.handler
            p.pad.reportsAbsoluteDpadValues = p.absolute
        }
        pads = []
        if let o = connectObserver { NotificationCenter.default.removeObserver(o) }
        connectObserver = nil
    }

    private func attachPads() {
        for c in GCController.controllers() {
            guard let pad = c.microGamepad, !pads.contains(where: { $0.pad === pad }) else { continue }
            let previous = pad.dpad.valueChangedHandler
            pads.append((pad, pad.reportsAbsoluteDpadValues, previous))
            pad.reportsAbsoluteDpadValues = true
            pad.dpad.valueChangedHandler = { [weak self] d, x, y in
                previous?(d, x, y)
                MainActor.assumeIsolated {
                    if x == 0 && y == 0 { self?.onTouchEnded() } else { self?.onTouch(Double(x), Double(y)) }
                }
            }
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        switch g.state {
        case .began:
            lastTranslation = g.translation(in: g.view).x
        case .changed:
            let tr = g.translation(in: g.view)
            let dx = tr.x - lastTranslation
            lastTranslation = tr.x
            // Schräges/senkrechtes Wischen (z. B. ▼ zum Spur-Panel) spult nicht.
            guard ScrubPlanner.panIsHorizontal(translationX: Double(tr.x), translationY: Double(tr.y)) else { return }
            onPan(Double(dx), Double(g.velocity(in: g.view).x))
        case .ended, .cancelled, .failed:
            let tr = g.translation(in: g.view)
            lastTranslation = 0
            onPanEnded()
            // Welle F-h: senkrechter Wisch öffnet je nach Stil das Spur-Panel (Spulen ist nur waagerecht).
            guard g.state == .ended, !verticalQuiet() else { return }
            let vy = Double(g.velocity(in: g.view).y)
            if TrackPanelEntry.isSwipeDown(translationX: Double(tr.x), translationY: Double(tr.y), velocityY: vy) {
                onSwipe(.swipeDown)
            } else if TrackPanelEntry.isSwipeUp(translationX: Double(tr.x), translationY: Double(tr.y), velocityY: vy) {
                onSwipe(.swipeUp)
            } else if abs(tr.y) > abs(tr.x) * 1.5, abs(tr.y) >= TrackPanelEntry.swipeFastDistance {
                RemoteLog.info("spulen", "Senkrechtes Wischen ohne Wirkung (dy \(Int(tr.y)), vy \(Int(vy)))")
            }
        default: break
        }
    }

    @objc private func handleHold(_ g: ArrowHoldRecognizer) {
        switch g.state {
        case .began: onHoldBegan(g.forward)
        case .ended, .cancelled, .failed: onHoldEnded()
        default: break
        }
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        g === holdRecognizer ? canHold() : true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer,
                           shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Welle G-a: ◀/▶ (Rand der Touchfläche bzw. Ring) länger als `FastSeek.holdThreshold` gedrückt. Erkannt
/// bricht er den Druck für die Ansichten ab (`cancelsTouchesInView`), danach kommt kein ◀/▶-Befehl mehr an;
/// ein kurzer Druck scheitert und läuft unverändert als ±10-s-Sprung (onMoveCommand) durch.
/// Nur Tasten, keine Berührungen: Wischen und Drehrad bleiben beim Pan-Recognizer bzw. GameController.
@MainActor
final class ArrowHoldRecognizer: UIGestureRecognizer {
    private(set) var forward = true
    private var press: UIPress?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        allowedPressTypes = [NSNumber(value: UIPress.PressType.leftArrow.rawValue),
                             NSNumber(value: UIPress.PressType.rightArrow.rawValue)]
        allowedTouchTypes = []
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard press == nil, let p = presses.first(where: { $0.type == .leftArrow || $0.type == .rightArrow }) else { return }
        press = p
        forward = p.type == .rightArrow
        perform(#selector(holdReached), with: nil, afterDelay: FastSeek.holdThreshold)
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let p = press, presses.contains(p) else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(holdReached), object: nil)
        state = (state == .began || state == .changed) ? .ended : .failed
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent) {
        guard let p = press, presses.contains(p) else { return }
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(holdReached), object: nil)
        state = (state == .began || state == .changed) ? .cancelled : .failed
    }

    override func reset() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(holdReached), object: nil)
        press = nil
        super.reset()
    }

    @objc private func holdReached() {
        guard press != nil, state == .possible else { return }
        state = .began
    }
}

// MARK: Ansichten

/// Vorschaukarte über der Zeitleiste: Bild (falls die Quelle Standbilder liefert), Zielzeit und Abstand.
struct ScrubPreviewCard: View {
    @ObservedObject var controller: ScrubController
    @Environment(\.theme) private var theme
    let duration: Double
    let current: Double
    @State private var cardSize = CGSize.zero
    /// Bottom of the card on the stage, above the flag of the timeline.
    private static let stageBottom: CGFloat = 332

    var body: some View {
        GeometryReader { geo in
            if controller.isActive {
                let d = max(duration, 1), f = min(max(controller.target / d, 0), 1)
                let cardW: CGFloat = 480, inset: CGFloat = 60
                // The help line can be wider than the picture; the stage keeps the whole card on screen.
                let half = (theme.stage ? max(cardW, cardSize.width) : cardW) / 2 + 20
                let x = min(max(inset + f * (geo.size.width - 2 * inset), half), geo.size.width - half)
                VStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.6))
                        if let img = controller.currentPreview {
                            Image(decorative: img, scale: 1).resizable().scaledToFit()
                                .clipShape(RoundedRectangle(cornerRadius: 12))
                        } else {
                            Image(systemName: "film").font(.largeTitle).foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: cardW, height: cardW * 9 / 16)
                    HStack(spacing: 12) {
                        // Welle G-a: Geschwindigkeit des Schnellsuchlaufs (auch bei ausgeblendeter Steuerleiste).
                        if let sp = controller.holdSpeed {
                            Text(FastSeek.label(speed: sp)).font(.title3.monospacedDigit().bold())
                                .padding(.horizontal, 12).padding(.vertical, 4)
                                .background(.white.opacity(0.18), in: Capsule())
                        }
                        // On the stage the flag at the timeline names the target.
                        if !theme.stage { Text(PlayerClock.text(controller.target)).font(.title3.monospacedDigit().bold()) }
                        Text(PlayerClock.delta(controller.target - current)).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    if controller.holdAtLimit {
                        Text(controller.target < 1 ? "Anfang erreicht" : "Halt vor dem Ende")
                            .textRole(.rowDetail)
                    }
                    Text(controller.holdSpeed != nil ? "Loslassen: anhalten · Select/Play: springen · Zurück: abbrechen"
                                                     : "Select/Play: springen · ◀▶ halten: Schnellsuchlauf · Zurück: abbrechen")
                        .textRole(.rowDetail).lineLimit(1).minimumScaleFactor(0.85)
                }
                .padding(14)
                .overlayCard()   // Task 5.4
                .onGeometryChange(for: CGSize.self) { $0.size } action: { cardSize = $0 }
                .opacity(theme.stage && cardSize == .zero ? 0 : 1)
                .position(x: x, y: theme.stage ? geo.size.height - Self.stageBottom - cardSize.height / 2 : geo.size.height - 300 - cardW * 9 / 32)
                .transition(.opacity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .animation(theme.motion.gated(.easeInOut(duration: 0.15)), value: controller.isActive)
    }
}

/// Zeitleiste der Steuerleiste: Fortschritt, farbige Bereiche (Intro, Rückblick, Abspann) und beim Spulen das Ziel.
struct PlayerTimeline: View {
    let position: Double
    let duration: Double
    var marks: [TimelineMark] = []
    /// Task 5.4: chapter starts as fractions 0…1, drawn as thin ticks (control bar `ausfuehrlich`).
    var chapters: [Double] = []
    /// Ziel beim Spulen (nil = kein Spulen); dann zeigt `position` die laufende Stelle als dünnen Strich.
    var scrubTarget: Double? = nil
    var current: Double = 0
    /// „Stille Bühne“: text of the white flag above the scrub target; nil = none.
    var flag: String? = nil
    @State private var flagWidth: CGFloat = 0
    @Environment(\.theme) private var theme

    /// „Stille Bühne“: 10 pt, 12 while scrubbing; muted segments, rounded with the bar.
    private var stage: some View {
        GeometryReader { geo in
            let w = geo.size.width, d = max(duration, 1), h: CGFloat = scrubTarget == nil ? 10 : 12
            let shown = min(max((scrubTarget ?? position) / d, 0), 1)
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.26))
                    ForEach(marks, id: \.self) { m in
                        Rectangle().fill(Self.stageColor(m.kind)).frame(width: max(2, (m.to - m.from) * w)).offset(x: m.from * w)
                    }
                    Rectangle().fill(.white).frame(width: max(0, shown * w))
                    ForEach(Array(chapters.filter { $0 > 0 && $0 < 1 }.enumerated()), id: \.offset) { _, c in
                        Rectangle().fill(.black.opacity(0.55)).frame(width: 3).offset(x: CGFloat(c) * w - 1.5)
                    }
                }
                .frame(height: h)
                .clipShape(Capsule())
                if scrubTarget != nil {
                    let c = min(max(current / d, 0), 1)
                    Capsule().fill(.white).overlay { Capsule().strokeBorder(.black.opacity(0.6), lineWidth: 1) }
                        .frame(width: 5, height: 22).offset(x: c * w - 2.5)
                    Circle().fill(.white).overlay { Circle().strokeBorder(.black.opacity(0.85), lineWidth: 2.5) }
                        .frame(width: 28, height: 28).offset(x: shown * w - 14)
                }
            }
            .frame(maxHeight: .infinity, alignment: .center)
            .overlay(alignment: .topLeading) {
                if scrubTarget != nil, let flag { stageFlag(flag, fraction: shown, bar: w) }
            }
        }
        .frame(height: 22)
    }

    /// Time and chapter of the scrub target over its handle; kept inside the bar at both ends, its stem at the target.
    private func stageFlag(_ text: String, fraction: Double, bar: CGFloat) -> some View {
        let stem: CGFloat = 12
        return ZStack(alignment: .bottomLeading) {
            Rectangle().fill(.white).frame(width: 4, height: stem + 6)
                .offset(x: min(max(CGFloat(fraction) * bar - 2, 24), max(24, bar - 28)))
            Text(text).font(theme.type.stage(30, .bold)).monospacedDigit().lineLimit(1)
                .foregroundStyle(Theme.Stage.ink)
                .padding(.horizontal, 24).padding(.vertical, 6)
                .background(.white, in: Capsule())
                .frame(maxWidth: bar, alignment: .leading)
                .fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { flagWidth = $0 }
                .offset(x: TimelineFlag.leading(fraction: fraction, bar: bar, flag: flagWidth), y: -stem)
                .opacity(flagWidth > 0 ? 1 : 0)
        }
        .frame(width: bar, height: 60, alignment: .bottomLeading)
        .offset(y: -64)   // clear of the handle
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private static func stageColor(_ k: SkipSegment.Kind) -> Color {
        switch k {
        case .intro, .recap: Theme.Stage.sand
        case .credits, .postCredits: Theme.Stage.slate
        case .preview: Theme.Stage.slateLight
        }
    }

    var body: some View {
        if theme.stage { stage } else { classic }
    }

    private var classic: some View {
        GeometryReader { geo in
            let w = geo.size.width, d = max(duration, 1)
            let shown = min(max((scrubTarget ?? position) / d, 0), 1)
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.25))
                ForEach(marks, id: \.self) { m in
                    Rectangle().fill(Self.color(m.kind))
                        .frame(width: max(2, (m.to - m.from) * w), height: 10)
                        .offset(x: m.from * w)
                }
                Capsule().fill(.white).frame(width: max(0, shown * w))
                    .opacity(scrubTarget == nil ? 1 : 0.85)
                // Index ids: two chapters may start at the same fraction.
                ForEach(Array(chapters.filter { $0 > 0 && $0 < 1 }.enumerated()), id: \.offset) { _, c in
                    Rectangle().fill(.black.opacity(0.55)).frame(width: 3, height: 10).offset(x: CGFloat(c) * w - 1.5)
                }
                if scrubTarget != nil {
                    let c = min(max(current / d, 0), 1)
                    Rectangle().fill(.white.opacity(0.6)).frame(width: 3, height: 18).offset(x: c * w - 1.5)
                    Circle().fill(.white).frame(width: 22, height: 22).offset(x: shown * w - 11)
                }
            }
            .frame(height: 10)
            .frame(maxHeight: .infinity, alignment: .center)
        }
        .frame(height: 22)
    }

    static func color(_ k: SkipSegment.Kind) -> Color {
        switch k {
        case .intro, .recap: return .yellow.opacity(0.75)
        case .credits, .postCredits: return .cyan.opacity(0.6)
        case .preview: return .purple.opacity(0.6)   // wave P-a
        }
    }
}

/// Zeitangaben im Player („1:02:03“, „+2:10“).
enum PlayerClock {
    static func text(_ s: Double) -> String {
        let t = Int(max(0, s.isFinite ? s : 0))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
    static func delta(_ s: Double) -> String {
        guard s.isFinite else { return "" }
        return (s < 0 ? "−" : "+") + text(abs(s))
    }
}

// MARK: PlayerControls

extension PlayerControls {
    /// Select/Play beim Spulen: an das Ziel springen (gleiche Sperre wie ±10 s nach dem Hintergrund).
    func confirmScrub() {
        guard !leaving else { _ = scrub.cancel(log: false); return }
        guard let t = scrub.confirm() else { poke(); return }
        guard !restorePending, !restoring else { RemoteLog.info("player", "Spulen gesperrt bis Play/Neuaufbau (nach Hintergrund)"); return }
        dropFractionJump()   // Task 3.2 fix: the user's target wins over a pending sync jump
        // Ziel bis zur Landung halten (wie `queueSeek`), sonst springt die Zeitleiste kurz zurück.
        seekTask?.cancel(); pendingSeek = t
        RemoteLog.info("player", "Spulen \(Int(engine.currentTime)) → \(Int(t))s")
        seekTask = Task {
            guard !Task.isCancelled, !leaving else { return }
            await engine.seek(t)
            guard !Task.isCancelled else { return }
            pendingSeek = nil
        }
        poke()
    }
}
