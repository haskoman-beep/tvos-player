import SwiftUI
import Combine
import AetherFEL
import PlayerCore

/// Eigene Player-Schnittstelle (Spec §4): Die App kennt nur dieses Protokoll,
/// damit später ein zweites Backend (AVPlayer) ohne App-Umbau möglich ist.
@MainActor
protocol PlaybackEngine: ObservableObject {
    /// Last jump until playback arrived there (error ladder).
    var seekGoal: SeekGoal { get set }
    var isPlaying: Bool { get }
    var isLoading: Bool { get }
    var isEnded: Bool { get }
    var currentTime: Double { get }
    var duration: Double { get }
    var audioTracks: [AudioTrackInfo] { get }
    var activeAudioID: Int? { get }
    var subtitleTracks: [AudioTrackInfo] { get }
    var activeSubtitleID: Int? { get }
    var errorText: String? { get }
    /// Fehler mit Art und Code für die Fehlerleiter (Standard und Aether-Umsetzung in PlaybackFailureMapping.swift).
    var playbackFailure: PlaybackFailure? { get }
    /// Engine hat im Hintergrund das Bild freigegeben: vor dem nächsten play() neu aufbauen (Standard false).
    var needsForegroundVideoRestore: Bool { get }
    var infoText: String { get }
    var errorDetail: String { get }
    /// Bildbreite der Quelle in Pixeln (für die Auflösungs-Plakette); nil vor dem Laden oder ohne Video.
    var sourceVideoWidth: Int? { get }
    /// Name des Dynamik-Formats der Quelle ("sdr", "hdr10", "hdr10Plus", "dolbyVision", "hlg"); nil = unbekannt.
    var sourceVideoFormatName: String? { get }
    /// Stand des laufenden Starts (Lade-Schritte); nil = kein Start läuft. Umsetzung: PlayerLoadingSteps.swift.
    var startupStatus: StartupStatus? { get }
    /// Kapitel der Datei (für „Intro überspringen“); leer = keine. Umsetzung: PlayerLoadingSteps.swift.
    var chapterMarks: [ChapterMark] { get }
    /// Erstes Bild, Nachpuffern, Sprung für den Lade-Wächter (Welle C-a). Umsetzung: PlayerStability.swift.
    var loadActivity: LoadActivity { get }
    /// Spul-Vorschau nur aus schon geladenen Daten (keine zweite Verbindung); Umsetzung: PlayerScrub.swift.
    var supportsScrubPreview: Bool { get }
    func scrubPreview(at seconds: Double, refined: Bool, maxWidth: Int) async -> ScrubStill?
    func endScrubPreview() async

    func load(_ url: URL, start: Double?, prefs: LoadPrefs) async throws
    /// Neue Sitzung an der aktuellen Stelle (frisches Fehlerbudget der Engine).
    func recover() async throws
    func play()
    func pause()
    func togglePlayPause()
    var stateText: String { get }
    func seek(_ seconds: Double) async
    /// Bildgenauer Sprung (Überspringen-Knopf); Standard: normaler `seek` (PlayerLoadingSteps.swift).
    func seek(_ seconds: Double, exact: Bool) async
    func selectAudio(_ id: Int)
    /// Wahl durch den Nutzer (Spur-Panel). Ab dann ändert keine Automatik mehr die Untertitel („Aus bleibt Aus“).
    func selectSubtitle(_ id: Int?)
    /// Automatische Wahl (Start-Auswahl, nachgeladene Addon-Untertitel). Tut nichts und liefert false,
    /// wenn der Nutzer in dieser Wiedergabe schon selbst gewählt hat.
    @discardableResult func autoSelectSubtitle(_ id: Int?) -> Bool
    /// true, sobald der Nutzer in dieser Wiedergabe selbst eine Untertitelspur (oder Aus) gewählt hat.
    var subtitleChosenByUser: Bool { get }
    /// Einstellungen für die automatische Wahl (aus dem Profil, vor dem Laden setzen). nil = keine Automatik.
    var subtitlePreferences: SubtitlePreferences? { get set }
    /// Automatische Wahl neu bewerten über die aktuelle `subtitleTracks` (auch später ergänzte, z. B. Addon).
    /// Tut nichts nach einer Nutzerwahl oder ohne `subtitlePreferences`; schaltet nur, wenn das Ergebnis von
    /// der aktiven Spur abweicht. `audioLanguage` nil = Sprache der aktiven Tonspur. Liefert die Wahl (nil = übersprungen).
    @discardableResult func reconsiderSubtitles(audioLanguage: String?) -> SubtitlePick?
    /// Externe Untertiteldatei als Spur anmelden (`isExternal = true`); liefert die Spur-ID oder nil.
    @discardableResult
    func addExternalSubtitle(url: URL, name: String, language: String?, formatHint: String?) -> Int?
    /// Untertitel-Versatz in Sekunden (+ = später), gilt für das eigene Overlay; Umsetzung: PlayerPictureSound.swift.
    var subtitleOffset: Double { get }
    func setSubtitleOffset(_ seconds: Double)
    func stop()
    /// Stopp vor der nächsten Folge: HDMI-Modus bleibt stehen (PlayerAudioOptions.swift).
    func stopKeepingDisplayMode()
    /// Placeholder clip recognised while the next `load` still opens it (PlaceholderWatch.swift).
    func watchForPlaceholder(_ id: UUID, runtimeMinutes: Double?, usualMinutes: Double?, _ found: @escaping @MainActor (String) -> Void)
    func endPlaceholderWatch(_ id: UUID)
    associatedtype Surface: View
    func surface() -> Surface
    /// Untertitel-Overlay für die aktive Spur (über der Surface, unter der Steuerleiste).
    associatedtype SubtitleLayer: View
    /// controlsInset: 0 = Steuerleiste verborgen, sonst ihre gemessene Höhe; die Untertitel stehen darüber.
    func subtitleLayer(controlsInset: CGFloat) -> SubtitleLayer
}

extension PlaybackEngine {
    /// Für spätere Spuren (Addon-Untertitel): nach dem Hinzufügen aufrufen, nicht `autoSelectSubtitle`.
    @discardableResult func reconsiderSubtitles() -> SubtitlePick? { reconsiderSubtitles(audioLanguage: nil) }
}

extension PlaybackEngine {
    /// Backends ohne externe Untertitel melden nichts an.
    @discardableResult
    func addExternalSubtitle(url: URL, name: String, language: String?, formatHint: String?) -> Int? { nil }
}

/// Wünsche für das Laden, unabhängig vom Backend.
struct LoadPrefs {
    var audioLanguages: [String] = []
    var subtitleLanguages: [String] = []
    var headers: [String: String] = [:]
    /// Entferntes HLS direkt an AVPlayer (Trailer).
    var nativeRemoteHLS = false
    /// Plattencache (Welle B-d); nil oder aus = direkte Adresse wie bisher.
    var diskCache: DiskCacheSettings? = nil
    /// Ton-Formung, Versatz, Brücke (Welle C-c); nil = Engine-Standard (Trailer).
    var audio: AudioShapingSettings? = nil
    /// Bildmodus (Welle C-c); nil = Engine-Standard.
    var display: DisplayModeSettings? = nil
    /// Audio track to start with (track id); the engine checks it and makes its own choice if the file has no such track.
    var audioTrack: Int? = nil
}

/// AetherEngine-Backend.
@MainActor
final class AetherBackend: PlaybackEngine {
    let engine: AetherEngine
    /// What the TV presents (PlayerOutputFormat.swift); use this instead of `engine.videoFormat`.
    let output = OutputFormatTracker()
    private var bag: AnyCancellable?
    private var outputBag: AnyCancellable?
    /// Plattencache-Sitzung dieser Wiedergabe (nil = direkt); stop() schließt sie.
    /// Intern auch für PlayerAudioOptions.swift (`stopKeepingDisplayMode`); sonst nur hier setzen.
    var cacheSession: String?
    /// stop() kam (z. B. Verlassen während der Cache-Probe): eine danach fertige Sitzung sofort schließen.
    /// Intern auch für PlayerAudioOptions.swift (`stopKeepingDisplayMode`).
    var stopped = false
    var seekGoal = SeekGoal()
    var placeholderWatch: PlaceholderWatch?

    init() throws {
        engine = try AetherEngine()
        bag = engine.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        output.attach(engine)
        outputBag = output.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        // Keine feste Vorlauf-Reichweite: ohne Versatz liest die Engine eine Fernquelle nicht ein zweites Mal für
        // Cues voraus (AetherEngine-Doku „Cue retention“, AE#1015). Der Untertitel-Versatz im Spur-Panel (Welle D-a,
        // PlayerPictureSound.swift) setzt `setSoftwareSubtitleDelay`: ein negativer Wert (früher) startet bei
        // eingebetteten Spuren dieses Vorauslesen doch – nur von Hand (Hinweis im Panel, Log), aus dem
        // Spur-Gedächtnis nur bei externen/Addon-Spuren.
        engine.maximumSubtitleOffsetSeconds = 0
        Self.installEngineLog()
        // Eingebaute Zusatzteile der Engine (Paket-Traits, gesetzt in Packages/AetherFEL); erwartet: DolbyVisionFelCurves.
        let built = AetherEngine.OptionalComponent.allCases.filter(\.isBuiltIn).map(\.traitName)
        RemoteLog.info("engine", "Zusatzteile: \(built.isEmpty ? "keine" : built.joined(separator: ", "))")
        if !AetherEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn {
            RemoteLog.error("engine", "Dolby-Vision-FEL-Kurven fehlen im Build (Trait DolbyVisionFelCurves aus)")
        }
    }

    /// Engine-Meldungen (Muxer-Neustarts, Ton-Bridge, Sitzung) ins Fern-Log.
    private static var logInstalled = false
    private static func installEngineLog() {
        guard !logInstalled else { return }
        logInstalled = true
        // Rule in PlayerCore `EngineLogFilter`: only the important lines; for 20 s after a seek began also every
        // session and demux line plus accesslog/march-rate. The engine calls this on any thread.
        let filter = EngineLogFilter()
        EngineLog.structuredHandler = { line, cat, _ in
            if let size = PlaceholderCheck.openedSize(engineLine: line) { Task { @MainActor in AetherBackend.sourceOpened(size: size) } }
            let verdict = filter.verdict(line: line, category: cat.rawValue, now: ProcessInfo.processInfo.systemUptime)
            if verdict == .drop { return }
            Task { @MainActor in
                RemoteLog.info("engine.\(cat.rawValue)", LogRedact.text(line))
                if verdict == .passAtLimit { RemoteLog.info("engine", EngineLogFilter.limitNote) }
            }
        }
    }

    var isPlaying: Bool { engine.state == .playing }
    var isLoading: Bool { engine.state == .loading || engine.state == .seeking }
    var isEnded: Bool { engine.state == .ended }
    var currentTime: Double { engine.clock.currentTime }
    var duration: Double { engine.duration }
    var audioTracks: [AudioTrackInfo] {
        engine.audioTracks.map {
            AudioTrackInfo(id: $0.id, language: $0.language, name: $0.name, channels: $0.channels, codec: $0.codec,
                           isDefault: $0.isDefault, isCommentary: $0.isCommentary, isVisualImpaired: $0.isVisualImpaired,
                           profile: $0.profile, isAtmos: $0.isAtmos || $0.trueHDAtmos == .atmos, isDTSX: $0.isDTSX,
                           channelLayout: $0.channelLayout)
        }
    }
    var activeAudioID: Int? { engine.activeAudioTrackIndex }
    var subtitleTracks: [AudioTrackInfo] {
        engine.subtitleTracks.map {
            AudioTrackInfo(id: $0.id, language: $0.language, name: $0.name, codec: $0.codec,
                           isDefault: $0.isDefault, isForced: $0.isForced, isHearingImpaired: $0.isHearingImpaired,
                           isCommentary: $0.isCommentary, isExternal: $0.isExternal,
                           isImage: MediaLabels.isImageSubtitleCodec($0.codec),
                           isNativelyRendered: $0.isNativelyRenderedSubtitle)
        }
    }
    var activeSubtitleID: Int? { engine.activeSubtitleTrackIndex }
    var errorText: String? {
        if case .error(let s) = engine.state { return s }
        return engine.errorInfo.map { "\($0.kind)" }
    }
    var infoText: String {
        let dv = engine.sourceDVProfile.map { "DV P\($0)" } ?? "\(engine.sourceVideoFormat)"
        return "\(engine.sourceVideoCodecName ?? "?") · \(dv) → \(output.name) · Ton \(engine.activeAudioDecoder ?? "-") (\(engine.audioDelivery))"
    }
    var sourceVideoWidth: Int? { engine.sourceVideoWidth > 0 ? Int(engine.sourceVideoWidth) : nil }
    /// Quellformat (nicht das auf das Panel geklemmte `videoFormat`): Plakette zeigt, was die Datei ist.
    var sourceVideoFormatName: String? { "\(engine.sourceVideoFormat)" }

    var errorDetail: String { engine.errorInfo.map { String(describing: $0) } ?? "-" }

    func load(_ url: URL, start: Double?, prefs: LoadPrefs) async throws {
        var o = LoadOptions()
        o.preferredAudioLanguages = prefs.audioLanguages
        o.preferredSubtitleLanguages = prefs.subtitleLanguages
        o.httpHeaders = prefs.headers
        o.nativeRemoteHLS = prefs.nativeRemoteHLS
        // Schnellerer Start bei Fernquellen: kleinere Analyse, 8 MiB / 5 s statt 50 MB / 60 s.
        o.probesize = 8 * 1024 * 1024
        o.maxAnalyzeDuration = 5_000_000
        o.skipsContainerAttachments = true
        applyAudioOptions(prefs, to: &o)   // Ton/„Inhalt anpassen“ (PlayerAudioOptions.swift)
        let audioIndex = prefs.audioTrack.flatMap { Int32(exactly: $0) }
        stopped = false
        output.reset(assertsDolbyVision: prefs.display?.panelPresentsDolbyVision ?? false)
        // Plattencache: nur die Adresse tauschen; jeder Fehler dort → direkte Adresse.
        let routed = await routeCheckingProfile5(url, prefs: prefs, options: &o)   // X0: route + DV P5 pre-check → ladder option (XRayProfile5.swift)
        if let s = routed.session, Task.isCancelled || stopped {
            if cacheSession == s { cacheSession = nil }
            await DiskCacheProxy.shared.close(s); throw CancellationError()
        }
        if let s = routed.session { cacheSession = s }
        armPlaceholderWatch()
        do { MainThreadWatchdog.note("Engine load"); _ = try await engine.load(url: routed.url, startPosition: start, options: o, audioSourceStreamIndex: audioIndex) }
        catch where routed.session != nil && !Task.isCancelled && !stopped {
            RemoteLog.error("cache", "Laden über den Plattencache fehlgeschlagen (\(error)) → direkte Adresse")
            if let s = routed.session { await DiskCacheProxy.shared.giveUp(url, token: s) }
            cacheSession = nil
            MainThreadWatchdog.note("Engine load")
            _ = try await engine.load(url: url, startPosition: start, options: o, audioSourceStreamIndex: audioIndex)
        }
        await settleProfile5(url: url, options: o)   // X0/I1: DV P5 keeps old playback (XRayProfile5.swift)
    }
    func recover() async throws {
        // Plattencache: Listener nach Ruhezustand neu auf dem alten Port; sonst wirft recover → load() → route.
        if let s = cacheSession, !(await DiskCacheProxy.shared.ensureServing(s)) {
            throw DiskCacheError.badAnswer("lokaler Proxy nicht mehr auf der alten Adresse")
        }
        MainThreadWatchdog.note("Engine reloadAtCurrentPosition")
        try await engine.reloadAtCurrentPosition()
    }
    func play() { MainThreadWatchdog.note("Engine play"); engine.play() }
    func pause() { MainThreadWatchdog.note("Engine pause"); engine.pause() }
    /// Engine liest den echten AVPlayer-Zustand (der veröffentlichte `state` kann hinterherhinken).
    func togglePlayPause() { MainThreadWatchdog.note("Engine togglePlayPause"); engine.togglePlayPause() }
    var stateText: String { "\(engine.state)" }
    func seek(_ seconds: Double) async { MainThreadWatchdog.note("Engine seek"); seekGoal.issued(max(0, seconds)); await engine.seek(to: max(0, seconds)) }
    func selectAudio(_ id: Int) { MainThreadWatchdog.note("Engine selectAudioTrack"); engine.selectAudioTrack(index: id) }
    private(set) var subtitleChosenByUser = false
    func selectSubtitle(_ id: Int?) {
        subtitleChosenByUser = true
        applySubtitle(id)
    }
    @discardableResult func autoSelectSubtitle(_ id: Int?) -> Bool {
        guard !subtitleChosenByUser else { return false }
        applySubtitle(id)
        return true
    }
    var subtitlePreferences: SubtitlePreferences?
    @discardableResult func reconsiderSubtitles(audioLanguage: String?) -> SubtitlePick? {
        guard let prefs = subtitlePreferences else { return nil }
        let lang = audioLanguage ?? audioTracks.first(where: { $0.id == activeAudioID })?.language
        let pick = SubtitlePicker.pick(subtitleTracks, preferences: prefs, audioLanguage: lang)
        guard !subtitleChosenByUser else {
            RemoteLog.info("player", "UT: Nutzerwahl bleibt (\(pick.logText))")
            return nil
        }
        if pick.track?.id != activeSubtitleID { applySubtitle(pick.track?.id) }
        RemoteLog.info("player", pick.logText)
        return pick
    }
    private func applySubtitle(_ id: Int?) {
        if let id { MainThreadWatchdog.note("Engine selectSubtitleTrack"); engine.selectSubtitleTrack(index: id) }
        else { MainThreadWatchdog.note("Engine clearSubtitle"); engine.clearSubtitle() }
    }
    func stop() {
        MainThreadWatchdog.note("Engine stop")
        stopped = true
        engine.stop()
        Self.releaseKeptDisplayMode()   // gehaltener Modus einer vorigen Folge (PlayerAudioOptions.swift)
        if let s = cacheSession { cacheSession = nil; Task { await DiskCacheProxy.shared.close(s) } }
    }
    func surface() -> some View { AetherPlayerSurface(engine: engine) }
    /// AetherEngine #88: Spur erscheint in `subtitleTracks` (synthetische ID, `isExternal`), wählbar über `selectSubtitle`.
    /// `httpHeaders` nil: Kopfzeilen der Quelle gehen nur an denselben Ursprung.
    @discardableResult
    func addExternalSubtitle(url: URL, name: String, language: String?, formatHint: String?) -> Int? {
        MainThreadWatchdog.note("Engine addExternalSubtitleTrack")
        return engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: url, name: name, language: language, formatHint: formatHint)).id
    }
}
