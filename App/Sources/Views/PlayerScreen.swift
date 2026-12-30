import SwiftUI
import UIKit
import Combine
import PlayerCore

/// Vollbild-Player. Kennt nur `PlaybackEngine`; das Backend ist austauschbar.
struct PlayerScreen: View {
    @Environment(AppModel.self) var model
    let url: URL
    let request: PlayRequest
    var headers: [String: String] = [:]
    /// true = nächste Folge darf automatisch starten.
    var onEnded: (Bool) -> Void = { _ in }
    /// Quelle taugt nicht (Platzhalter, Fehler nach Neustart): nächste Quelle versuchen.
    var onFallback: (String) -> Void = { _ in }
    /// See `PlayerControls.triesNextSource`.
    var triesNextSource = false
    /// Trailer: kein Fortschritt, kein Scrobble, kein Up-next, kein Fortsetzen.
    var isTrailer = false
    /// Adresse ist ein entferntes HLS-Master (AVPlayer direkt, ohne Demuxer-Probe).
    var remoteHLS = false
    /// Jeder Tastendruck im Player („Noch da?“-Zähler zurücksetzen).
    var onUserInput: () -> Void = {}
    /// „Noch da?“ steht an: kein Up-next-Countdown, die Abfrage kommt nach dem Ende.
    var holdsUpNext = false
    /// Welle C-a: Urteil über die laufende Quelle (fehlgeschlagen / Platzhalter / stabil) für das 8-h-Gedächtnis.
    var onSourceVerdict: (SourceVerdict) -> Void = { _ in }
    /// Dateiname der Quelle (`behaviorHints.filename`) für den Untertitel-Abgleich; nil = aus der Adresse.
    var releaseName: String? = nil
    /// Welle D-a: eigener Fortschritt (TorBox-Dateien): Startstelle und Ablage statt ProgressBook; Profil-Einstellungen
    /// für Plattencache, Ton und Bild gelten dann wie bei Filmen, sonst bleibt es beim Trailer-Verhalten.
    var ownProgress: OwnProgress? = nil
    /// Wave P-b: what the side panel may do (other source, other episode); nil = only Kapitel and Infos.
    var sideLinks: PlayerSideLinks? = nil
    /// Wave P-b: held position of a source switch; wins over the saved progress and its thresholds.
    var startOverride: Double? = nil
    @ObservedObject private var sleep = SleepTimerSession.shared
    @StateObject private var extras = PlayerExtras()   // Wave P-b: side panel and pause card data
    @State private var sideExit: SidePanelExit?
    @State private var backend: AetherBackend?
    @State private var initError: String?
    /// Kennzeichen beim Vorladen: solange ein Player offen ist, keine Vorlade-Abfragen.
    @State private var prefetchToken = UUID()
    /// Spur-Panel (fullScreenCover) offen: ein onDisappear dabei ist kein Verlassen des Players.
    @State private var tracksOpen = false
    /// Task 3.5 (W-B-2): the controls are leaving (Menü, Hintergrund, Ende, Rückfall). From now on every
    /// onDisappear is a real exit, even with the panel still open.
    @State private var leavingPlayer = false
    /// Task 3.5 (W-B-2): onDisappear came while the panel was open (the cover hid the player). A later exit then
    /// releases at once, because SwiftUI may not call onDisappear a second time when the player closes.
    @State private var hiddenByPanel = false
    /// Task 3.5 (W-B-2): scrobble, prefetch lock and extras already released for this appearance (no double stop).
    @State private var released = false
    /// Task 3.1 (Build 2 carry-over): profile scope of this playback session. The track memory is read and written
    /// for this profile by ID, so a profile switch during playback never lands a choice in the new profile.
    @State private var session: ProfileScope?

    /// W3 (review focus 5): a movie pressed on the detail page before its meta came has no runtime in the request;
    /// the merged meta, cached by then, gives it, so the placeholder check (`isPlaceholderVideo`) stays on. Taken
    /// once when the backend is made (fix round 1: never changes during playback).
    @State private var expectedRuntime: Double?

    /// Usual episode length of the series, only for the file size check: a single episode may be much shorter. Not for
    /// specials (season 0), which can be real clips of a few minutes.
    private var usualEpisodeMinutes: Double? {
        guard !isTrailer, request.type == "series", let season = request.season, season > 0,
              let base = request.id.split(separator: ":").first else { return nil }
        return parseRuntimeMinutes(model.cachedMeta(type: "series", imdb: String(base), log: false)?.runtime)
    }

    /// Next episode by itself (nil = none: trailer, setting off, „Noch da?“ due, sleep timer „Ende der Folge“).
    private var nextTitle: String? {
        guard !isTrailer, !holdsUpNext, model.profile.autoplayNext else { return nil }
        guard sleep.timer.choice != .endOfTitle || !sleep.timer.stopsNext(titleID: request.id) else { return nil }
        return request.nextRequest?.title
    }

    private func lookUpRuntime() -> Double? {
        if let r = request.runtimeMinutes { return r }
        guard !isTrailer, request.type == "movie" else { return nil }
        return parseRuntimeMinutes(model.cachedMeta(type: "movie", imdb: request.id, log: false)?.runtime)
    }

    var body: some View {
        Group {
            if let backend { PlayerControls(engine: backend, url: url, title: request.title, profile: model.profile,
                                                       start: ownProgress != nil ? ownProgress?.start : (isTrailer ? nil : PlayerStartChoice.choose(held: startOverride, resume: model.progress.resumePosition(for: request.id, restartedAt: request.restartedAt), fraction: nil).start),
                                                       startFraction: isTrailer || ownProgress != nil || startOverride != nil ? nil : model.progress.resumeFraction(for: request.id, restartedAt: request.restartedAt),
                                                       runtimeMinutes: expectedRuntime,
                                                       usualEpisodeMinutes: usualEpisodeMinutes,
                                                       heading: PlayerHeading(request),
                                                       checksPlaceholder: !isTrailer,
                                                       fallsBackOnLoadError: isTrailer,
                                                       triesNextSource: triesNextSource,
                                                       prefs: LoadPrefs(audioLanguages: model.profile.audioPriority.filter { $0 != "orig" },
                                                                        // Untertitel bewusst ohne Engine-Vorwahl: SubtitlePicker wählt nach dem Laden.
                                                                        subtitleLanguages: [],
                                                                        headers: headers, nativeRemoteHLS: remoteHLS,
                                                                        diskCache: isTrailer && ownProgress == nil ? nil : model.profile.diskCache,
                                                                        audio: isTrailer && ownProgress == nil ? nil : model.device.audioShaping,
                                                                        display: isTrailer && ownProgress == nil ? nil : model.device.displayMode),
                                                       report: { pos, dur in
                                                           if let ownProgress { ownProgress.record(pos, dur) }
                                                           else if !isTrailer { model.recordProgress(request, position: pos, duration: dur) }
                                                       },
                                                       // Ausgang bei offenem Panel: danach ist onDisappear echt.
                                                       onEnded: { tracksOpen = false; onEnded($0) },
                                                       onFallback: { tracksOpen = false; onFallback($0) },
                                                       onPause: { if !isTrailer { model.scrobblePause(request) } },
                                                       nextTitle: nextTitle,
                                                       onNextSoon: {
                                                           guard let n = request.nextRequest else { return }
                                                           Task { _ = await model.streams(type: n.type, id: n.id) }
                                                       },
                                                       addonSubtitles: { media, headers in await model.addonSubtitles(for: request, media: media, headers: headers, enabled: !isTrailer) },
                                                       onTracksShown: { tracksOpen = $0 },
                                                       // Task 3.5 (W-B-2): leaving always releases, panel open or not.
                                                       onLeaving: {
                                                           leavingPlayer = true; tracksOpen = false
                                                           if hiddenByPanel { releasePlayback() }
                                                       },
                                                       reresolve: { isTrailer ? nil : await model.freshStream(for: request) },
                                                       skipLookup: { isTrailer ? nil : await model.introDBQuery(for: request) },
                                                       postPlayItem: isTrailer || ownProgress != nil || request.type != "movie" ? nil : request.item,   // wave P-a
                                                       onUserInput: onUserInput,
                                                       onSourceVerdict: isTrailer ? { _ in } : onSourceVerdict,
                                                       releaseName: releaseName,
                                                       trackMemory: memoryKey.flatMap { PlayerMemory.shared.trackMemory(profile: sessionProfile, key: $0) },
                                                       onRemember: memoryKey.map { [sessionProfile] key -> (TrackMemoryChange) -> Void in
                                                           { change in PlayerMemory.shared.remember(change, key: key, profile: sessionProfile) }
                                                       },
                                                       onSubtitleStyle: { [sessionProfile] style in
                                                           // Only into the profile this playback belongs to.
                                                           if model.profile.id == sessionProfile { model.update { $0.subtitleStyle = style } }
                                                       },
                                                       startAudioTrack: startAudioKey.flatMap { PlayerMemory.shared.startAudio(profile: sessionProfile, file: $0) },
                                                       onStartAudio: startAudioKey.map { [sessionProfile] key -> (Int) -> Void in
                                                           { PlayerMemory.shared.rememberStartAudio($0, file: key, profile: sessionProfile) }
                                                       },
                                                       sideExtras: isTrailer ? nil : extras) }
            else {
                VStack(spacing: Theme.Space.l) {
                    Text(initError ?? "Player wird gestartet …")
                    // N6: Fehlerseite mit Fokusziel; „Zurück“ schließt den Player (zur startenden Seite).
                    if initError != nil { FocusAnchor(kind: .back) }
                }
            }
        }
        .onDisappear {
            PostPlayRoute.flushLater()   // wave P-a: fallback; the stream list runs the route in playerDismissed
            // Öffnet das Spur-Panel (fullScreenCover) und löst onDisappear aus: Vorlader bleibt gesperrt,
            // kein Wiedergabe-Ende melden. Task 3.5 (W-B-2): after `onLeaving` it is always a real exit.
            guard !tracksOpen || leavingPlayer else { hiddenByPanel = true; return }
            releasePlayback()
        }
        .onAppear {
            hiddenByPanel = false; released = false
            // Beim Vorlader immer anmelden (onDisappear meldet ab), das Backend aber nur einmal anlegen.
            StreamPrefetcher.shared.playerAppeared(prefetchToken)
            if !isTrailer { extras.attach(model: model, request: request, links: sideLinks?.closing { tracksOpen = false; sideExit = $0 }) }   // Wave P-b
            guard backend == nil else { return }
            session = model.scopes.current   // Task 3.1: before the backend, so the controls see it from the start
            expectedRuntime = lookUpRuntime()
            do { let b = try AetherBackend(); NowPlayingBridge.stage(b, request: request, skipSeconds: model.profile.player.remoteSkipSeconds); backend = b } catch { initError = "Player-Start fehlgeschlagen: \(error)"; RemoteLog.error("player", initError ?? "") }
        }
        // Task 5.3: every badge in the player (control bar, track panel cover, side panel) draws `logos` as
        // `gefuellt`; set once here, so all three ways in (stream list, trailer, TorBox files) get it.
        .badgesInPlayer()
    }

    /// Task 3.5 (W-B-2): end of this player for the prefetcher, the side extras and the scrobble (once per appearance).
    private func releasePlayback() {
        guard !released else { return }
        released = true
        StreamPrefetcher.shared.playerDisappeared(prefetchToken)
        extras.cancel()   // Wave P-b
        // Wave P-b: a source switch pauses the scrobble (the new player continues it), it never stops it.
        if !isTrailer { if sideExit?.stopsScrobble == false { model.scrobblePause(request) } else { model.endPlayback(request) } }
    }

    /// Task 3.1: the profile this playback started in (the active one until `onAppear` ran).
    private var sessionProfile: UUID { session?.profile ?? model.profile.id }

    /// This file's key for the audio track it starts with; nil = trailer or a source without a file name.
    private var startAudioKey: String? { isTrailer ? nil : TrackMemoryBook.startAudioKey(id: request.id, file: releaseName) }

    /// Spur-Wahl je Serie/Film (Welle D-a): nil = aus (Einstellung) oder Trailer.
    private var memoryKey: String? {
        guard model.profile.player.rememberTracks, !isTrailer || ownProgress != nil else { return nil }
        return TrackMemoryBook.key(itemID: request.item.id)
    }
}

struct PlayerControls<E: PlaybackEngine>: View {
    @ObservedObject var engine: E
    let url: URL
    let title: String
    let profile: Profile
    let start: Double?
    var startFraction: Double? = nil
    var runtimeMinutes: Double? = nil
    var usualEpisodeMinutes: Double? = nil
    /// Kopfzeile der Steuerleiste (Serienname + Folge); nil = `title`.
    var heading: PlayerHeading? = nil
    /// Trailer sind kurz: keine Platzhalter-Erkennung.
    var checksPlaceholder = true
    /// Laden fehlgeschlagen → onFallback statt Fehlertext stehen lassen (Trailer: zurück zur Detailseite mit Hinweis).
    var fallsBackOnLoadError = false
    /// `onFallback` starts another source at once: the picture mode of the TV stays until then.
    var triesNextSource = false
    var prefs = LoadPrefs()
    let report: (Double, Double) -> Void
    let onEnded: (Bool) -> Void
    var onFallback: (String) -> Void = { _ in }
    var onPause: () -> Void = {}
    /// Titel der nächsten Folge (nil = kein Up-next).
    var nextTitle: String? = nil
    /// Kurz vor Ende: Quellen der nächsten Folge vorab holen.
    var onNextSoon: () -> Void = {}
    /// Untertitel aus Addons holen (nil = keine; Ergebnis nil = kein Untertitel-Addon installiert).
    /// Address and headers of the link that plays (a fresh one after a re-resolve).
    var addonSubtitles: (@MainActor (URL, [String: String]) async -> [AddonSubtitle]?)? = nil
    /// Spur-Panel auf/zu (für PlayerScreen: onDisappear bei offenem Panel ist kein Verlassen).
    var onTracksShown: (Bool) -> Void = { _ in }
    /// Task 3.5 (W-B-2): the player is leaving (called once from `leave`, after the exit step started).
    var onLeaving: () -> Void = {}
    /// Abgelaufenen Link derselben Quelle neu auflösen (nil = geht nicht, z. B. Trailer).
    var reresolve: (@MainActor () async -> (url: URL, headers: [String: String])?)? = nil
    /// Fehlerleiter, TV-aus-Verhalten, Fehlermeldung, neu aufgelöster Link (Logik in PlayerCore, PlayerLifecycle.swift).
    /// Intern auch für PlayerStability.swift (gesunde Spielzeit, W-A-9).
    @State var recoveryPlan = RecoveryPlanner()
    @State var life = PlaybackLifecycle()
    @State var lifeTask: Task<Void, Never>?
    @State private var failureNotice: String?
    @State var resolvedURL: URL?
    /// Ladewünsche mit den Kopfzeilen der neu aufgelösten Quelle (nil = `prefs`).
    @State var resolvedPrefs: LoadPrefs?
    /// Nach dem Hintergrund: Engine hat das Bild freigegeben, Neuaufbau erst beim Play-Druck (PlayerLifecycle.swift).
    @State var restorePending = false
    @State var restoring = false
    /// IntroDB-Abfrage für „Intro überspringen“ (nil bzw. Ergebnis nil = keine, z. B. Trailer); Kapitel gelten immer.
    var skipLookup: (@MainActor () async -> IntroDBQuery?)? = nil
    /// Wave P-a: the movie for the card after the movie (nil = episode, trailer, own file).
    var postPlayItem: MetaPreview? = nil
    /// Sprungbereiche, Überspringen-Knopf, Abspann-Zeitpunkt (`skip.upNextAt`); SkipSegmentButton.swift.
    @StateObject private var skip = SkipSegmentController()
    /// Fokus der Spielerfläche; geht zurück, sobald der Überspringen-Knopf verschwindet.
    @FocusState private var surfaceFocused: Bool
    @Environment(\.theme) private var theme
    /// Jeder Tastendruck („Noch da?“-Zähler).
    var onUserInput: () -> Void = {}
    /// Welle C-a: Urteil über die Quelle (PlayerStability.swift); Lade-Wächter, Netz-Warten, Startzeiten.
    var onSourceVerdict: (SourceVerdict) -> Void = { _ in }
    @State var stab = PlayerStabilityState()
    @ObservedObject var stability = PlaybackStability.shared
    /// Dateiname der Quelle für den Untertitel-Abgleich (AddonSubtitleLoader); nil = aus der Adresse.
    var releaseName: String? = nil
    /// Welle D-a: gemerkte Spur-Wahl dieses Titels (nil = keine) und Rückruf für neue Wahlen im Panel.
    var trackMemory: TrackMemory? = nil
    var onRemember: ((TrackMemoryChange) -> Void)? = nil
    var onSubtitleStyle: (SubtitleStyle) -> Void = { _ in }
    /// Wave P-b: side panel and pause card (PlayerSidePanel.swift, PlayerPauseCard.swift); nil = trailer.
    /// Audio track this file started with last time; `onStartAudio` reports a new one (PlayerCore `TrackMemoryBook`).
    var startAudioTrack: Int? = nil
    var onStartAudio: ((Int) -> Void)? = nil
    var sideExtras: PlayerExtras? = nil
    @State var sideOpen = false
    /// Quick buttons of „Stille Bühne“: the focus is asked for; `quickActive` is what counts.
    @State private var quick = false
    @State private var quickChangedAt: Double?
    @State private var quickStep = PlayerControlBar.QuickStep()
    /// A quick button was pressed: the same Select can reach the surface too.
    @State private var quickPressedAt: Double = -1
    /// Where the panel opens when a quick button opened it.
    @State var sidePage: SidePanelPage?
    @State private var trackColumn: TrackPanelColumn?
    @State var sideAfterClose: (@MainActor () -> Void)?
    /// Source switch from the side panel: record no progress on the way out (`SidePanelExit.sourceSwitch`).
    @State var sideHoldsProgress = false
    /// When a panel last closed (uptime), for the side panel's quiet time.
    @State var lastPanelClose: Double?
    @StateObject var pauseCard = PauseCardState()
    @State var subtitleMemoryPending = false
    /// Bildschirmschoner-Regel (PlayerPictureSound.swift).
    @State var idle = IdleTimerPolicy()
    @State var idleToken = UUID()
    /// Laufende Addon-UT-Abfrage; abgebrochen beim Verlassen und vor dem Neuladen.
    @State var addonSubTask: Task<Void, Never>?
    /// Laufendes Neuladen nach einem Fehler; abgebrochen beim Verlassen.
    @State var recoverTask: Task<Void, Never>?
    /// Welle F-h R1: die Fehlerleiter lädt gerade neu (Spurwahl gesperrt). `recoverGen` zählt die Aufgaben, damit eine
    /// abgelöste alte das Flag der neuen nicht zurücksetzt.
    @State var recovering = false
    @State var recoverGen = 0
    /// Laden und Start; läuft einmal (ein onAppear nach dem Spur-Panel lädt nicht neu), abgebrochen beim Verlassen.
    /// Intern auch für PlayerExit.swift (Abbruch beim geordneten Ausstieg).
    @State var loadTask: Task<Void, Never>?
    /// Addon-URL je angelegter Addon-UT-Spur (ID → URL): Wiederwahl nach dem Neuladen, keine Dubletten.
    @State var addonTrackURLs: [Int: String] = [:]
    /// Player wird verlassen (Menü, Ende, nächste Quelle): onDisappear ist dann echt, auch bei offenem Panel.
    @State var leaving = false
    @ObservedObject private var sleep = SleepTimerSession.shared
    /// Seconds of the sleep timer's notice (last minute while playing), else nil.
    @State private var sleepNotice: Int?
    @State private var upNext: Int?
    @State private var upNextCancelled = false
    /// Review M1: uptime of the last „Abbrechen“; a Select that tvOS also hands to the surface right after is dropped.
    @State private var upNextCancelledAt: TimeInterval = -1
    /// Review M2: focus did not land on the up-next buttons; the surface keeps the focus and acts for the card.
    @State private var upNextFocusMissed = false
    @State private var nextPrefetched = false
    @Environment(\.dismiss) var dismiss
    @State private var showOverlay = true
    @State private var showTracks = false
    /// F-h3 R1: vom Panel (Leiste unten) bzw. Menü gemeldete bedeckte Höhe am unteren Rand; 0 = nichts gemeldet.
    @State private var coverBottom: CGFloat = 0
    /// Welle F-h2 R1: Ton-Neuladen aus dem Panel läuft (sperrt Untertitel/Versatz, `TrackLock.audioSwitching`).
    @State private var audioSwitch = AudioSwitchWatch()
    /// R2 N2: Takt der Zeitgrenzen; als gehaltener Task, nicht `.task`, denn dieses View verschwindet unterm Panel.
    @State private var audioSwitchTick: Task<Void, Never>?
    /// Task 1.8: audio choice at the start differs from the engine's (second session build): target track, time of
    /// the choice and whether the engine has been loading since; ends with the `player.audioReload` line.
    @State private var startAudioReload: (target: Int, at: ContinuousClock.Instant, sawLoading: Bool)?
    @State private var hideTask: Task<Void, Never>?
    @State private var loadError: String?
    /// Shown on the error card while a longer wait before the next attempt runs.
    @State private var retryHint: String?
    @State private var tick = 0
    /// Task 3.2: which start steps run after each successful load (PlayerCore `StartSequence`).
    /// Intern auch für PlayerScrub.swift und PlayerSidePanel.swift (Nutzersprung verwirft den Sync-Sprung).
    @State var startSeq = StartSequence()
    /// Fix round 1: audio reload of a start step's `selectAudio`; the sync jump waits until it has finished.
    @State private var jumpAudio = AudioSwitchWatch()
    /// Sync fraction jump waiting for the duration (runs from `onChange(of: engine.duration)`).
    @State private var fractionAwaitingDuration: Double?
    /// Gesammeltes Sprungziel: mehrere ±10-s-Drücke werden zu einem Sprung (Muxer-Neustarts sparen).
    /// Intern auch für PlayerScrub.swift (`confirmScrub`); sonst nur hier setzen.
    @State var pendingSeek: Double?
    @State var seekTask: Task<Void, Never>?
    /// Welle G-a: letzter ◀/▶-Sprung (Richtung, Zeit), damit ein Halten den Sprung desselben Drucks abfängt.
    @State private var lastArrow: (forward: Bool, at: Double)?
    @State private var lastToggle = Date.distantPast
    @State private var lastGoodTime: Double = 0
    /// Length at `lastGoodTime`: a failed reload leaves the engine empty, the place must still be saved.
    @State private var lastGoodDuration: Double = 0
    /// Tracks before the first reload of an error, kept until a reload worked.
    @State var reloadMemory = ReloadMemory<ReloadChoice>()
    /// The addon subtitle from before a reload is still being fetched.
    @State private var subtitleRestoreOpen = false
    /// The steps after the load (audio choice first) have run: from then on the start can be over.
    @State private var startStepsDone = false
    @State private var playsSince: Date?
    /// Gemessene Höhe der Steuerleiste (nil = noch nicht gemessen), für das Untertitel-Overlay.
    @State private var controlsHeight: CGFloat?
    /// Spulen über die Touchfläche (PlayerScrub.swift) und schwarze Abdeckung (Ausstieg/Rückkehr, PlayerExit.swift).
    @StateObject var scrub = ScrubController()
    @State var blackCover = false
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    // Three parts (layers, keys, the rest): Xcode 26.3 cannot type-check them as one expression.
    private var layers: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            videoLayer   // Task 5.4: own property (type-checker load of this body)
            engine.subtitleLayer(controlsInset: subtitleInset).environment(\.subtitleStyle, profile.subtitleStyle)
                .opacity(upNextFullScreen ? 0 : 1)
            PlayerLoadingSteps(engine: engine)
            PlayerNetworkBanner(text: stab.networkNotice)
            if let e = loadError ?? engine.errorText { errorCard(e) }
            // F-h3: Leiste unten bzw. Menü decken den unteren Rand; dann keine Steuerleiste darunter.
            if showOverlay && !panelCoversBottom && !pauseCard.isVisible && !upNextFullScreen {
                // Höhe der Steuerleiste (Titel, Folge, Plaketten, Zeitleiste, Hinweis) → controlsInset der Untertitel.
                overlay.transition(.opacity)
            }
            if let n = upNext, nextTitle != nil { upNextCard(n) }
            SleepTimerNotice(seconds: sleepNotice, selectTaken: skip.holdsFocus || upNextHoldsFocus || quickActive)
            SkipSegmentButton(controller: skip, engine: engine, lookup: skipLookup,
                              onBeforeSkip: {
                                  guard !leaving else { return false }   // geordneter Ausstieg: kein Sprung auf die stoppende Engine
                                  onUserInput()  // Klick auf den Knopf ist ein Tastendruck („Noch da?“)
                                  seekTask?.cancel(); pendingSeek = nil
                                  // Wie queueSeek: Bild nach dem Hintergrund freigegeben, erst Play baut neu auf.
                                  guard !restorePending, !restoring else { RemoteLog.info("player", "Überspringen gesperrt bis Play/Neuaufbau (nach Hintergrund)"); return false }
                                  dropFractionJump()   // Task 3.2 fix: the skip wins over a pending sync jump
                                  return true
                              },
                              // Wave P-a: action per type, cards that cover the credits, jumps without side effects.
                              settings: profile.skip, upNextCard: nextTitle != nil, postPlayItem: postPlayItem,
                              canSkip: { !leaving && !restorePending && !restoring && jumpsPossible && !showTracks && !sideOpen },   // P-b side panel blocks jumps too
                              onLeave: { leaveWithModeSwitch() })
                .opacity(panelCoversBottom ? 0 : 1)   // F-h3: nicht unter Leiste unten / Menü durchscheinen
            ScrubPreviewCard(controller: scrub, duration: engine.duration, current: engine.currentTime)
            PlayerPauseCardLayer(state: pauseCard, engine: engine, content: sideExtras?.pauseContent,
                                 accessoryContext: pauseAccessoryContext,
                                 blockReason: PauseCardRule.blockReason(panelOpen: showTracks, scrubbing: scrub.isActive,
                                     failure: failureNotice != nil || loadError != nil || engine.errorText != nil, upNext: upNext != nil,
                                     skipPrompt: skip.holdsFocus, loading: engine.isLoading, leaving: leaving || blackCover,
                                     noPicture: !engine.loadActivity.hasFirstFrame || restorePending))   // Wave P-b
            if blackCover { Color.black.ignoresSafeArea() }
        }
    }

    /// Focus of the play surface and the remote's keys.
    private var surface: some View {
        layers
        // Steht der Überspringen-Knopf oder die Up-next-Karte (Knöpfe, Entscheidung 26.11.), bekommt sie den Fokus;
        // Befehle unten erreichen die Fläche weiterhin.
        .focusable(!skip.holdsFocus && !upNextHoldsFocus && !quickActive)
        .focused($surfaceFocused)
        .onChange(of: skip.holdsFocus) { _, held in if !held && !upNextHoldsFocus { surfaceFocused = true } }
        .onChange(of: upNextHoldsFocus) { _, held in if !held && !skip.holdsFocus { surfaceFocused = true } }
        .onChange(of: quickActive) { _, on in
            if on { return }
            quick = false
            if !skip.holdsFocus && !upNextHoldsFocus { surfaceFocused = true }
        }
        .onPlayPauseCommand { MainThreadWatchdog.note("Taste Play/Pause"); guard !leaving else { return }; onUserInput(); skip.noteKey(); if scrub.isActive { lastToggle = Date(); confirmScrub(); return }; togglePlay() }   // G-a R1: Doppel als MP-Toggle fällt in den 350-ms-Filter
        .onTapGesture {   // Klick auf das Touchpad (Mitte) pausiert ebenfalls
            MainThreadWatchdog.note("Taste Select")
            guard !leaving else { return }   // geordneter Ausstieg läuft (schwarz): keine Eingaben mehr
            if scrub.isActive { onUserInput(); confirmScrub(); return }   // Select bestätigt das Spulen
            // Select auf dem Überspringen-Knopf überspringt nur, kein zusätzliches Pausieren; ebenso die Up-next-Knöpfe.
            guard !skip.holdsFocus, !upNextHoldsFocus, !quickActive else { return }
            if ProcessInfo.processInfo.systemUptime - quickPressedAt < 0.5 { return }
            // Review M1: the Select that pressed „Abbrechen“ must not also pause.
            if ProcessInfo.processInfo.systemUptime - upNextCancelledAt < 0.5 {
                RemoteLog.info("player", "Up-next: Select nach Abbrechen ignoriert"); return
            }
            // Review M2: buttons without focus, Select on the surface plays the next episode.
            if upNext != nil, nextTitle != nil {
                onUserInput(); RemoteLog.info("player", "Up-next: Jetzt abspielen (Fläche, ohne Knopf-Fokus)"); startNext(); return
            }
            onUserInput()
            if sleepNotice != nil { extendSleep(); return }   // the notice offers Select; Play/Pause still pauses
            togglePlay()
        }
        .onMoveCommand { dir in
            MainThreadWatchdog.note("Taste Pfeil")
            guard !leaving else { return }
            onUserInput()
            if skip.noteKey() { return }   // wave P-a: stops a skip countdown; the card after a movie takes the arrows
            // Decision 26.11.: the arrows move between „Jetzt abspielen“ and „Abbrechen“ (no cancel by arrow).
            if upNextHoldsFocus { return }
            // Review M2: buttons without focus, an arrow cancels as before the decision (never 20 s dead input).
            if upNext != nil, nextTitle != nil {
                withAnimation(theme.motion.gated(.default)) { upNext = nil }; upNextCancelled = true
                RemoteLog.info("player", "Up-next abgebrochen (Pfeil, ohne Knopf-Fokus)"); return
            }
            if quickActive, dir == .left || dir == .right {   // along the quick buttons, no jump
                quickStep = .init(count: quickStep.count &+ 1, forward: dir == .right); poke(); return
            }
            // Beim Spulen verschieben ◀/▶ das Ziel; kurz nach einer Wischbewegung zählen sie nicht als Sprung.
            if scrub.isActive { if dir == .left { scrub.nudge(-10) } else if dir == .right { scrub.nudge(10) }; poke(); return }
            if dir == .left || dir == .right, scrub.suppressesMove() { return }
            if dir == .left || dir == .right { lastArrow = (dir == .right, ProcessInfo.processInfo.systemUptime) }
            switch dir {
            case .left: queueSeek(-10)
            case .right: queueSeek(10)
            case .down: vertical(.clickDown)
            case .up: vertical(.clickUp)
            default: break
            }
            poke()
        }
        .onExitCommand {
            MainThreadWatchdog.note("Taste Menu")
            guard !leaving else { return }
            if quickActive { onUserInput(); setQuick(false); poke(); return }   // back to the picture first
            if scrub.cancel() { onUserInput(); return }   // Menü bricht zuerst das Spulen ab
            if skip.dismissPrompt() { onUserInput(); return }   // Menü schließt zuerst den Überspringen-Knopf
            if pauseCard.dismiss() { onUserInput(); poke(); return }   // Wave P-b: Menu closes only the pause card
            // N5 (Welle F-c): offene Überlagerung schließt nur sich selbst, erst bei freiem Bild verlassen.
            switch PlayerMenuStep.decide(upNext: upNext != nil, controlsVisible: showOverlay,
                                         hasPicture: engine.loadActivity.hasFirstFrame,
                                         failed: loadError != nil || engine.errorText != nil) {
            case .cancelUpNext:
                onUserInput()
                withAnimation(theme.motion.gated(.default)) { upNext = nil }; upNextCancelled = true
                RemoteLog.info("player", "Menu: Up-next abgebrochen")
            case .hideControls:
                onUserInput()
                hideTask?.cancel()
                withAnimation(theme.motion.gated(.default)) { showOverlay = false }
                RemoteLog.info("player", "Menu: Steuerleiste ausgeblendet")
            case .leave:
                leaveWithModeSwitch()   // Abdeckung, Moduswechsel abwarten, dann schließen (PlayerExit.swift)
            }
        }
    }

    var body: some View {
        surface
        .onReceive(timer) { _ in
            tick &+= 1
            // Gesunde Spielzeit für die Fehlerleiter zählt stabilityTick (nur ohne Puffern, Position läuft; W-A-9).
            if engine.isPlaying, engine.errorText == nil {
                lastGoodTime = engine.currentTime; lastGoodDuration = engine.duration
                engine.seekGoal.playing(at: engine.currentTime)
                if !engine.isLoading, !jumpAudio.isActive, !subtitleRestoreOpen { reloadMemory.restored() }
            }
            driveFractionJump()
            if tick % 10 == 0 && engine.isPlaying { saveProgress() }
            sleepTick()
            upNextTick()
            stabilityTick(blocked: failureNotice != nil || loadError != nil)
            idleTick(failed: failureNotice != nil || loadError != nil)
        }
        .onChange(of: engine.loadActivity.hasFirstFrame) { _, f in
            guard f else { return }
            let counted = !stab.firstFrameSeen
            stabilityFirstFrame()
            if counted { logFirstFrameMetric() }
        }
        .onChange(of: stability.isOnline) { _, on in stabilityNetworkChanged(on) }
        .onAppear {
            surfaceFocused = true
            if loadTask == nil { sleep.titleStarted(sleepTitleID) }
            scrub.attach(engine: engine,
                         canScrub: { !leaving && !showTracks && !quickActive && upNext == nil && !skip.holdsFocus && failureNotice == nil
                                     && !restorePending && !restoring && jumpsPossible },
                         edges: { SkipSegments.snapEdges(skip.segments) + engine.chapterMarks.map(\.start) },
                         holdAllowed: { !leaving },
                         holdOrigin: { fastSeekOrigin(forward: $0) },
                         holdLimit: { FastSeek.upperLimit(duration: engine.duration, creditsStart: skip.upNextAt, origin: $0) },
                         // F-h2: im offenen Panel ist senkrechtes Wischen ein Listenschritt (kein Öffnen, kein Log-Rauschen).
                         swipe: { if !showTracks { vertical($0) } },
                         verticalQuiet: { showTracks })
            idleTick(failed: failureNotice != nil || loadError != nil)
            NowPlayingBridge.route(engine, handlers: .init(context: { RemoteTransportContext(isPlaying: engine.isPlaying, isBusy: engine.isLoading, position: pendingSeek ?? engine.currentTime, inputBlocked: leaving || scrub.isActive || showTracks || failureNotice != nil, upNextShowing: upNext != nil, sinceLastPress: Date().timeIntervalSince(lastToggle)) }, toggle: { MainThreadWatchdog.note("Taste Play/Pause (System)"); onUserInput(); togglePlay() }, seekBy: { MainThreadWatchdog.note("Taste Sprung (System)"); onUserInput(); queueSeek($0); poke() }))
            guard loadTask == nil else { return }
            loadTask = Task { await loadAndStart() }
        }
        .onDisappear {
            saveProgress(afterExit: leaving)
            scrub.detach()
            // Das Spur-Panel (fullScreenCover) kann onDisappear auslösen: dann laufen Laden, Abfrage und
            // Neuladen weiter. Bei einem Ausgang (leave) ist es echt, auch wenn das Panel noch offen ist.
            RemoteLog.info("player", "Verlassen (Panel \(showTracks ? "offen" : "zu")\(leaving ? ", Ausgang" : ""))")
            guard !showTracks || leaving else { return }
            loadTask?.cancel(); addonSubTask?.cancel(); recoverTask?.cancel(); lifeTask?.cancel()
            releaseIdleTimer()
        }
        .onChange(of: engine.errorText) { _, e in
            guard let e else { return }
            RemoteLog.error("player", "Engine: \(e) · \(engine.infoText) · \(engine.errorDetail) · bei \(Int(lastGoodTime))s")
            recover(e)
        }
        .onChange(of: engine.duration) { _, d in
            // Stand aus Trakt/Simkl kennt nur den Anteil: der Startschritt `seek` wartet hier auf die Laufzeit.
            guard d > 0, let f = fractionAwaitingDuration else { return }
            fractionAwaitingDuration = nil
            seekToFraction(f)
        }
        .onChange(of: engine.isEnded) { _, ended in
            guard ended else { return }
            if engine.duration > 0 { report(engine.duration, engine.duration) }
            finishAtEnd(autoplay: !upNextCancelled && !sleepStopsAtEnd())   // HDMI-Modus halten oder geordneter Ausstieg (PlayerExit.swift)
        }
        .onChange(of: showTracks) { _, open in if !open { coverBottom = 0; lastPanelClose = ProcessInfo.processInfo.systemUptime }; onTracksShown(open) }
        .onChange(of: scrub.isActive) { _, a in if a { onUserInput() }; poke() }
        .onChange(of: scrub.holdSpeed != nil) { _, h in if h { onUserInput() } }   // G-a R1: Halten zählt als Eingabe
        .onChange(of: scrub.target) { _, _ in poke() }
        .modifier(XRayProbeHook(engine: engine, playing: engine.isPlaying, blocked: leaving || showTracks || scrub.isActive || failureNotice != nil))   // X0: debug face probe on pause (XRayProbeHook.swift)
        .fullScreenCover(isPresented: $showTracks, onDismiss: runSideAfterClose) {
            if sideOpen, let sideExtras { sidePanel(sideExtras) }   // Wave P-b
            else {
                // Task 5.4: one panel for Seite / Unten / Mitte (PlayerTrackPanel.swift).
                PlayerTrackPanel(engine: engine, profile: profile, style: trackStyle, startColumn: trackColumn, sourceURL: url, audioLocked: restorePending,
                                 shownLock: trackLock, lock: { trackLock }, onAudioSwitch: { reloadMemory.userChose(); beginAudioSwitch($0) },
                                 onRemember: { if case .offset = $0 {} else { reloadMemory.userChose() }; onRemember?($0) }, onCoverBottom: { coverBottom = $0 },
                                 onSubtitleStyle: onSubtitleStyle)
            }
        }
        .onChange(of: engine.isLoading) { _, _ in checkAudioSwitch(); noteStartAudioReload(); driveFractionJump() }
        .onChange(of: engine.activeAudioID) { _, _ in checkAudioSwitch(); noteStartAudioReload(); driveFractionJump() }
        // Play von außen (Siri, Kontrollzentrum) nach dem Hintergrund: erst neu aufbauen.
        .onChange(of: engine.isPlaying) { _, p in playsSince = p ? Date() : nil; if p { noteStartPlaying(); pauseCard.noteInput() }; if p, restorePending { restoreAndPlay() } }
        .onPlayerLifecycle { handlePhase($0) }
        .playbackErrorAlert($failureNotice, chooseOther: { leaveWithModeSwitch() },
                            retry: { recoveryPlan.reset(); life.userResumed(); recover("Erneut versuchen", manual: true) })
    }

    /// Auch auf dem Bildschirm ohne Schlüssel/volle Adressen (Fotos, Bildschirmfotos).
    /// Task 5.4: an overlay card; the state colour only on the symbol (A5: never colour alone).
    private func errorCard(_ e: String) -> some View {
        OverlayCard {
            HStack(alignment: .firstTextBaseline, spacing: theme.space.s) {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.Tone.error.color)
                VStack(alignment: .leading, spacing: theme.space.xs) {
                    Text(PlaybackErrorClassifier.classify(engine.playbackFailure ?? PlaybackFailure(message: e)).label).textRole(.rowTitle)
                    if let retryHint { Text(retryHint).textRole(.rowDetail) }
                }
            }
        }
    }

    /// Laden, Ton- und UT-Wahl, Start. Läuft als `loadTask` genau einmal je Player.
    private func loadAndStart() async {
        do {
            RemoteLog.info("player", "Laden \(title) · Start \(start.map { Int($0) } ?? 0)s · \(url.host ?? "?")")
            stabilityLoadBegins()
            startStepsDone = false
            // Task 1.8: press on the source until loading begins (a stale press is dropped by `markResolved`).
            let timing = PlaybackStability.shared.timing
            if let ms = StartTiming.ms(timing.tapUptime, timing.resolvedUptime) {
                RemoteLog.metric(.playerLoadBegins, ms: ms)
            }
            let watch = UUID()
            if checksPlaceholder {
                engine.watchForPlaceholder(watch, runtimeMinutes: runtimeMinutes, usualMinutes: usualEpisodeMinutes) { what in
                    guard !leaving else { return }
                    RemoteLog.info("player", "Platzhalter beim Öffnen erkannt (\(what), erwartet \((runtimeMinutes ?? usualEpisodeMinutes).map { Int($0) } ?? 0) min) → nächste Quelle")
                    loadTask?.cancel()
                    stabilityLoadEnded()
                    leavePlaceholder()
                }
            }
            defer { engine.endPlaceholderWatch(watch) }
            // Wiederholter Start nach neu aufgelöstem Link: dessen Adresse und Kopfzeilen.
            var loadPrefs = resolvedPrefs ?? prefs
            loadPrefs.audioTrack = startAudioTrack
            try await engine.load(resolvedURL ?? url, start: start, prefs: loadPrefs)
            // Während des Ladens verlassen (oder Start vom Lade-Wächter abgebrochen): nicht mehr wählen und nicht starten.
            guard !Task.isCancelled, !leaving else { return }
            stabilityLoadEnded()
            reloadMemory.loaded()
            runStartSteps(startSeq.afterSuccessfulLoad(isFirst: true, remembered: nil, pendingFraction: syncFraction))
        } catch {
            // Abgebrochen, weil der Player verlassen wurde: kein Fehlertext, keine nächste Quelle.
            guard !Task.isCancelled, !leaving else { RemoteLog.info("player", "Laden abgebrochen (verlassen oder Neustart)"); return }
            stabilityLoadEnded()
            RemoteLog.error("player", "Laden fehlgeschlagen: \(error)")
            let shown = LogRedact.text("\(error)")
            if fallsBackOnLoadError { stopBeforeFallback(); leave { onFallback("Laden fehlgeschlagen: \(shown)") } } else { loadError = shown }
        }
    }

    private func leavePlaceholder() {
        onSourceVerdict(.placeholder)
        stopBeforeFallback(); leave { onFallback("Quelle noch nicht bereit (Platzhalter)") }
    }

    /// Task 3.2: one executor for the start steps of both ways in (loadAndStart and the error ladder).
    /// `audioBefore`: the audio track active before a reload (for `selectAudio(restore:)`).
    private func runStartSteps(_ steps: [StartSequence.Step], audioBefore: TrackMemory.Entry? = nil) {
        RemoteLog.info("player", "Startschritte \(StartSequence.logText(steps))")
        let wholeStart = steps.contains(.placeholderCheck)
        // Tonwahl läuft asynchron: die Sprache der gewählten Spur direkt mitgeben (auch an die Addon-UT).
        var startAudio = engine.audioTracks.first(where: { $0.id == engine.activeAudioID })?.language
        for step in steps {
            switch step {
            case .placeholderCheck:
                if checksPlaceholder, isPlaceholderVideo(duration: engine.duration, expectedRuntimeMinutes: runtimeMinutes) {
                    RemoteLog.info("player", "Platzhalter erkannt (\(Int(engine.duration))s, erwartet \(runtimeMinutes.map { Int($0) } ?? 0) min) → nächste Quelle")
                    leavePlaceholder(); return
                }
                RemoteLog.info("player", "Geladen · \(Int(engine.duration))s · \(engine.infoText) · Ton: " +
                    engine.audioTracks.map { "\($0.id):\($0.language ?? "?")/\($0.channels ?? 0)ch" }.joined(separator: " ") +
                    " · UT: \(engine.subtitleTracks.count)")
            case .selectAudio(restore: .none):
                // Spur-Gedächtnis (Welle D-a) vor der Automatik, nur wenn die Sprache da ist.
                let best = rememberedAudio() ?? preferredAudioTrack(engine.audioTracks, priority: profile.audioPriority)
                if let best, best.id != engine.activeAudioID {
                    if wholeStart { startAudioReload = (target: best.id, at: ContinuousClock.now, sawLoading: false) }
                    jumpAudio.begin(best.id, now: Date())
                    engine.selectAudio(best.id)
                    onStartAudio?(best.id)   // the next start of this file loads only once
                } else if wholeStart {
                    startAudioReload = nil
                    RemoteLog.metric(.playerAudioReload, ms: 0, fields: ["neu": "nein"])
                }
                if let best { startAudio = best.language }
            case .selectAudio(restore: let id?):
                // W-A-3: a fresh load starts with the engine's choice; choose the previous track again (ID, else language).
                let before = audioBefore ?? TrackMemory.Entry(audioID: id, audioLanguage: nil)
                if let t = before.track(in: engine.audioTracks) {
                    if t.id != engine.activeAudioID {
                        jumpAudio.begin(t.id, now: Date())
                        engine.selectAudio(t.id)
                        RemoteLog.info("player", "Tonspur wiederhergestellt: \(t.id) · \(t.language ?? "?")")
                    }
                    startAudio = t.language
                } else {
                    RemoteLog.info("player", "Tonspur \(id) (\(before.audioLanguage ?? "?")) nach dem Neuladen nicht da → Engine-Wahl")
                }
            case .subtitleAutomatic:
                engine.subtitlePreferences = SubtitlePreferences(profile: profile)
                if !applyRememberedSubtitles() { engine.reconsiderSubtitles(audioLanguage: startAudio) }
            case .addonSubtitles:
                let audio = startAudio
                addonSubTask = Task { await loadAddonSubtitles(audioLanguage: audio) }
            case .seek(let f):
                if let f { seekToFraction(f) }
            case .play:
                if wholeStart {
                    RemoteLog.info("player", "Spielt · Tonspur \(engine.activeAudioID.map(String.init) ?? "-") · UT \(engine.activeSubtitleID.map(String.init) ?? "aus") · \(engine.infoText)")
                }
                playUnlessHeld()
                if wholeStart { poke() }
            }
        }
        if wholeStart { startStepsDone = true; noteStartPlaying() }
    }

    /// Synced fraction (Trakt/Simkl) to jump to; nil = fixed start position or none.
    private var syncFraction: Double? { start == nil ? startFraction : nil }

    /// W-A-4/W-B-4: jump to the synced fraction. PlayerCore `StartSequence` decides when: after the start's audio
    /// reload, retried once if it did not land, given up after a limit; until then no progress is saved.
    private func seekToFraction(_ f: Double) {
        let d = engine.duration
        guard d > 0 else { fractionAwaitingDuration = f; return }
        startSeq.planJump(target: f * d, now: ProcessInfo.processInfo.systemUptime)
        RemoteLog.info("player", "Sprung auf Sync-Anteil \(Int((f * 100).rounded())) % geplant → \(Int(f * d))s")
        driveFractionJump()
    }

    /// After planning, every tick and on engine changes: carry out what `StartSequence.observeJump` decides.
    private func driveFractionJump() {
        if jumpAudio.isActive, let o = jumpAudio.update(activeID: engine.activeAudioID, isLoading: engine.isLoading,
                                                        failed: engine.errorText != nil, now: Date()) {
            if o != .done { startAudioReload = nil }   // no such reload any more: no measurement
            if startSeq.holdsProgress { RemoteLog.info("player", "Start-Tonwahl \(o.logText) → Sync-Sprung frei") }
            noteStartPlaying()
        }
        guard startSeq.holdsProgress, !leaving else { return }
        let busy = engine.isLoading || engine.loadActivity.seeking || engine.errorText != nil || recovering
            || stab.loadInFlight || restorePending || restoring
        switch startSeq.observeJump(audioReloading: jumpAudio.isActive, busy: busy, position: engine.currentTime,
                                    now: ProcessInfo.processInfo.systemUptime) {
        case .wait: break
        case .seek(let t):
            RemoteLog.info("player", "Sprung auf Sync-Anteil → \(Int(t))s")
            Task { await engine.seek(t) }
        case .retry(let t):
            RemoteLog.info("player", "Sprung wiederholt → \(Int(t))s · bei \(Int(engine.currentTime))s")
            Task { await engine.seek(t) }
        case .arrived:
            RemoteLog.info("player", "Sprung auf Sync-Anteil angekommen · bei \(Int(engine.currentTime))s")
        case .gaveUp:
            RemoteLog.info("player", "Sprung auf Sync-Anteil aufgegeben · bei \(Int(engine.currentTime))s")
        }
    }

    /// The user jumped himself: the pending sync jump must not pull him back (and progress saving resumes).
    func dropFractionJump() {
        guard startSeq.holdsProgress else { return }
        startSeq.userSeeked()
        RemoteLog.info("player", "Sprung auf Sync-Anteil verworfen (Nutzer springt)")
    }

    /// Task 1.8: start of loading until the first frame (and from the press, if there was one); once per load.
    private func logFirstFrameMetric() {
        let t = PlaybackStability.shared.timing
        guard let ms = StartTiming.ms(t.resolvedUptime, t.firstFrameUptime) else { return }
        let press = StartTiming.ms(t.tapUptime, t.firstFrameUptime).map { "\($0)" } ?? "-"
        RemoteLog.metric(.playerFirstFrame, ms: ms, fields: ["druck": press])
    }

    /// Task 1.8: the start's audio reload is over once the engine has loaded and plays the chosen track.
    private func noteStartAudioReload() {
        guard var r = startAudioReload else { return }
        if engine.isLoading { r.sawLoading = true; startAudioReload = r; return }
        guard r.sawLoading, engine.activeAudioID == r.target else { return }
        startAudioReload = nil
        RemoteLog.metric(.playerAudioReload, ms: Metric.ms(r.at.duration(to: ContinuousClock.now)), fields: ["neu": "ja"])
    }

    /// The start is over when it plays with the chosen audio track: before that the reported start time was too good.
    private func noteStartPlaying() {
        guard engine.isPlaying, startStepsDone, !jumpAudio.isActive else { return }
        stabilityPlaying(since: playsSince ?? Date())
    }

    /// Jeder Ausgang aus dem Player (Menü, Ende, nächste Folge, nächste Quelle) geht hier durch.
    func leave(_ exit: () -> Void) {
        leaving = true
        audioSwitchTick?.cancel()
        releaseIdleTimer()   // Bildschirmschoner wieder frei (Welle D-a)
        NowPlayingBridge.detach(engine)   // Now Playing: Befehle sperren, Karte leeren (Welle G-b)
        exit()
        // Task 3.5 (W-B-2): after `exit` (progress already saved), so PlayerScreen releases even with the panel open.
        onLeaving()
    }

    /// Up-next: Karte mit 20-s-Countdown (`UpNextCountdown`, Entscheidung 26.11.) ab Abspannbeginn (`skip.upNextAt`,
    /// Welle B-b), sonst 20 s vor Ende; 2 min vor Ende bzw. 100 s vor der Karte vorladen, dann nächste Folge.
    private func upNextTick() {
        guard nextTitle != nil, engine.duration > 300, engine.errorText == nil else { return }
        if sleep.timer.stopsNext(titleID: sleepTitleID) {   // the pause is due within a minute: no new episode
            if upNext != nil { withAnimation(theme.motion.gated(.default)) { upNext = nil } }
            return
        }
        let now = engine.currentTime, rem = engine.duration - now
        // Abspann-Zeitpunkt bei jedem Takt neu lesen (Kapitel/IntroDB kommen später); nie später als die alte Regel.
        let cardAt = min(skip.upNextAt ?? .greatestFiniteMagnitude, engine.duration - 20)
        // Vor den Abspann zurückgespult: abgebrochenes Up-next gilt wieder.
        if upNextCancelled, now < cardAt - 20 { upNextCancelled = false }
        if rem < 120 || now >= cardAt - 100, !nextPrefetched { nextPrefetched = true; onNextSoon() }
        if let n = upNext {
            if now < cardAt - 20 { withAnimation(theme.motion.gated(.default)) { upNext = nil } }   // zurückgespult
            // F-h2 R1 M7: hinter dem offenen Spur-Panel zählt die Karte nicht weiter.
            else if engine.isPlaying, !showTracks { if n <= 1 { startNext() } else { upNext = n - 1 } }
        } else if now >= cardAt, rem > 0, engine.isPlaying, !upNextCancelled, !showTracks {
            let fromCredits = cardAt < engine.duration - 20 ? " · ab Abspann \(Int(cardAt))s" : ""
            RemoteLog.info("player", "Up-next: \(nextTitle ?? "")\(fromCredits) · Stil \(profile.themeLook.player.upNext.rawValue)")
            upNextFocusMissed = false
            withAnimation(theme.motion.gated(.default)) { upNext = UpNextCountdown.seconds }
        }
    }

    // MARK: Sleep timer (PlayerSleepTimer.swift)

    /// Title for „Ende der Folge“; nil in a trailer.
    private var sleepTitleID: String? { sideExtras?.request?.id }

    private func sleepTick() {
        guard !leaving else { return }
        switch sleep.timer.step(isPlaying: engine.isPlaying, isLoading: engine.isLoading) {
        case .none: break
        case .drop: sleep.finish("abgelaufen, war schon pausiert")
        case .pause:
            sleep.finish("abgelaufen, Pause bei \(Int(engine.currentTime))s")
            engine.pause()
            idle.sleepTimerPaused()   // the Apple TV may go to sleep now, not after the normal pause limit
            saveProgress()
            onPause()
            poke()
        }
        let seconds = engine.isPlaying ? sleep.timer.warningSeconds() : nil
        guard seconds != sleepNotice else { return }
        if sleepNotice == nil { RemoteLog.info("player", "Schlaf-Timer: Hinweis, Pause in \(seconds ?? 0) s") }
        withAnimation(theme.motion.gated(.default)) { sleepNotice = seconds }
    }

    private func extendSleep() {
        sleep.extend()
        withAnimation(theme.motion.gated(.default)) { sleepNotice = nil }
    }

    /// The title ended: does the sleep timer keep the next one from starting? Then it is done.
    private func sleepStopsAtEnd() -> Bool {
        guard sleep.timer.stopsNext(titleID: sleepTitleID) else { return false }
        sleep.finish("Titel zu Ende, nächste Folge startet nicht")
        return true
    }

    private func startNext() {
        guard !leaving else { return }
        upNext = nil
        if engine.duration > 0 { report(engine.duration, engine.duration) }
        RemoteLog.info("player", "Nächste Folge startet")
        stopBeforeNext(true)
        leave { onEnded(true) }
    }

    /// Task 5.4: up-next in the layout of `player.upNext` (PlayerUpNext.swift).
    private func upNextCard(_ n: Int) -> some View {
        let style = profile.themeLook.player.upNext
        return PlayerUpNextView(style: style, seconds: n, info: upNextInfo,
                                onPlay: { onUserInput(); RemoteLog.info("player", "Up-next: Jetzt abspielen"); startNext() },
                                onCancel: {
                                    onUserInput()
                                    upNextCancelledAt = ProcessInfo.processInfo.systemUptime   // review M1
                                    withAnimation(theme.motion.gated(.default)) { upNext = nil }; upNextCancelled = true
                                    RemoteLog.info("player", "Up-next abgebrochen (Knopf)")
                                },
                                onFocusMissed: {
                                    guard upNext != nil, !upNextFocusMissed else { return }
                                    upNextFocusMissed = true
                                    RemoteLog.info("player", "Up-next: Knöpfe ohne Fokus, Fläche übernimmt (Select spielt, Pfeil bricht ab)")
                                })
            .transition(style == .karte ? .move(edge: .trailing).combined(with: .opacity) : .opacity)
    }

    /// Task 5.4: the picture, with the `vollbild` backdrop and shrink and the VoiceOver surface.
    @ViewBuilder private var videoLayer: some View {
        if upNextFullScreen { PlayerUpNextView.backdrop(upNextInfo).transition(.opacity) }
        // `upNext = vollbild`: the video shrinks to 420 × 236 at the top left over the still.
        let scale: CGFloat = upNextFullScreen ? PlayerUpNextFullScreen.videoScale : 1
        let inset: CGFloat = upNextFullScreen ? PlayerUpNextFullScreen.videoInset : 0
        engine.surface().ignoresSafeArea()
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: inset, y: inset)
            .modifier(PlayerSurfaceAccessibility(title: heading?.title ?? title, value: surfaceAccessibilityValue,
                                                 toggle: surfaceToggle, seek: surfaceSeek))
    }

    private func surfaceToggle() {
        guard !leaving else { return }
        onUserInput(); togglePlay()
    }

    private func surfaceSeek(_ by: Double) {
        guard !leaving else { return }
        onUserInput(); queueSeek(by); poke()
    }

    /// The up-next card stands with its buttons: the surface gives up its focus (decision 26.11.).
    private var upNextHoldsFocus: Bool { upNext != nil && nextTitle != nil && !upNextFocusMissed }
    /// Task 5.4: up-next fills the screen (`vollbild`): the video shrinks, the control bar and subtitles step aside.
    private var upNextFullScreen: Bool { upNext != nil && nextTitle != nil && profile.themeLook.player.upNext == .vollbild }

    /// Task 5.4: control bar in the layout of `player.controlBar` (PlayerControlBar.swift).
    private var overlay: some View {
        let _ = tick
        let look = profile.themeLook.player
        return PlayerControlBar(mode: look.controlBar, content: controlBarContent(look), onHeight: { controlsHeight = $0 },
                                onQuick: { pressQuick($0) }, onQuickMoved: { onUserInput(); poke() },
                                onQuickMissed: { RemoteLog.info("player", "Schnellknöpfe ohne Fokus"); setQuick(false) })
    }

    private func controlBarContent(_ look: LookPlayer) -> PlayerControlBar.Content {
        let d = max(engine.duration, 1)
        let pos = scrub.isActive ? scrub.target : (pendingSeek ?? engine.currentTime)
        let hasTracks = !engine.audioTracks.isEmpty || !engine.subtitleTracks.isEmpty
        let pages = sideExtras?.pages(chapters: engine.chapterMarks.count)
        let chapters = engine.duration > 0 ? engine.chapterMarks.map { $0.start / engine.duration } : []
        return PlayerControlBar.Content(
            title: heading?.title ?? title, episodeLine: heading?.episodeLine,
            position: min(pos, d), duration: d,
            marks: SkipSegments.timelineMarks(skip.segments, duration: engine.duration),
            chapters: chapters, scrubTarget: scrub.isActive ? scrub.target : nil, current: engine.currentTime,
            times: PlayerTimeText.make(position: pos, duration: engine.duration, now: Date(), mode: look.timeDisplay),
            badges: PlayerBadgeSet.make(streamTech, mode: look.badges),
            // Welle F-h: aktuelle Spurwahl und der Weg ins Panel stehen sichtbar in der Leiste.
            trackLine: hasTracks ? TrackChoice.overlayLine(audio: TrackChoice.active(engine.audioTracks, id: engine.activeAudioID),
                                                           subtitle: TrackChoice.active(engine.subtitleTracks, id: engine.activeSubtitleID)) : nil,
            trackChoice: hasTracks ? TrackChoice.choiceLine(audio: TrackChoice.active(engine.audioTracks, id: engine.activeAudioID),
                                                            subtitle: TrackChoice.active(engine.subtitleTracks, id: engine.activeSubtitleID)) : nil,
            tracksDown: !SidePanelGesture.opensDownward(trackStyle: trackStyle),
            sideHint: pages.flatMap { SidePanelMenu.hint(trackStyle: trackStyle, pages: $0) },   // Wave P-b
            sideHintSpoken: pages.map { "Mehr: " + $0.map(\.title).joined(separator: ", ") },
            gestureHint: "◀▶ 10 s · ◀▶ halten: Schnellsuchlauf · waagerecht wischen/Rand drehen: spulen · \(SidePanelGesture.trackHint(trackStyle: trackStyle)) · ⏯ Pause · Zurück beenden",
            targetChapter: scrub.isActive ? SideChapters.rows(engine.chapterMarks, position: scrub.target).first(where: \.isCurrent)?.title : nil,
            quick: quickButtons, quickActive: quickActive, quickStep: quickStep, sleepRunning: sleep.timer.choice != .off)
    }

    // MARK: Quick buttons („Stille Bühne“; rules: PlayerCore `QuickButtonStep`)

    private var quickButtons: [PlayerQuickButton] {
        guard theme.stage else { return [] }
        return PlayerQuickButton.available(bar: profile.themeLook.player.controlBar, audioTracks: engine.audioTracks.count,
                                           subtitleTracks: engine.subtitleTracks.count,
                                           sidePanel: sideExtras?.pages(chapters: engine.chapterMarks.count))
    }

    /// The bar with the buttons is on screen and nothing else holds the focus.
    private var quickAvailable: Bool {
        theme.stage && showOverlay && !showTracks && !leaving && !scrub.isActive && !pauseCard.isVisible && upNext == nil
            && !skip.holdsFocus && failureNotice == nil && loadError == nil && engine.errorText == nil && !quickButtons.isEmpty
    }

    private var quickActive: Bool { quick && quickAvailable }

    private func setQuick(_ on: Bool) {
        quick = on
        quickChangedAt = ProcessInfo.processInfo.systemUptime
    }

    /// ▲/▼ as click or swipe: into the quick buttons, out of them, or the way of the picture (`openTracks`).
    private func vertical(_ gesture: TrackPanelGesture) {
        let since = quickChangedAt.map { ProcessInfo.processInfo.systemUptime - $0 }
        switch QuickButtonStep.decide(gesture, available: quickAvailable, active: quickActive, sinceChange: since) {
        case .enter: onUserInput(); setQuick(true); poke()
        case .leave: onUserInput(); setQuick(false); poke()
        case .leaveAndPass: setQuick(false); openTracks(gesture)
        case .pass: openTracks(gesture)
        case .ignore: break
        }
    }

    private func pressQuick(_ b: PlayerQuickButton) {
        quickPressedAt = ProcessInfo.processInfo.systemUptime
        setQuick(false)
        switch b {
        case .audio: openPanel(side: false, guardStyle: trackStyle, column: .audio, via: "Knopf \(b.title)")
        case .subtitles: openPanel(side: false, guardStyle: trackStyle, column: .subtitles, via: "Knopf \(b.title)")
        case .chapters: openPanel(side: true, guardStyle: trackStyle, page: .chapters, via: "Knopf \(b.title)")
        case .sleep: openPanel(side: true, guardStyle: trackStyle, page: .sleep, via: "Knopf \(b.title)")
        }
    }

    /// Task 5.4: "Pausiert, 42:10 von 2:08:00" for VoiceOver.
    private var surfaceAccessibilityValue: String {
        let state = engine.isPlaying ? "Läuft" : "Pausiert"
        guard engine.duration > 0 else { return state }
        let pos = pendingSeek ?? engine.currentTime
        return "\(state), \(PlayerTimeText.clock(pos)) von \(PlayerTimeText.clock(engine.duration))"
    }

    /// Welle F-h3: „Ton & Untertitel öffnen“ (Profil); beim Öffnen gelesen.
    private var trackStyle: TrackPanelStyle { profile.player.trackPanelStyle }

    /// Leiste unten bzw. Menü offen: Steuerleiste und Überspringen-Knopf ausblenden.
    private var panelCoversBottom: Bool { showTracks && (sideOpen || trackStyle.coversBottom) }   // P-b: side panel too

    /// Untertitel über der Steuerleiste; bei offener Leiste unten bzw. offenem Menü darüber (gemessene Höhe, R1 I1/M5).
    /// Gewählt statt das Menü zu verschieben: der Platz unten rechts bleibt wie vereinbart, und die Untertitel bleiben
    /// ganz sichtbar, auch beim Einstellen des Versatzes.
    private var subtitleInset: CGFloat {
        if panelCoversBottom, coverBottom > 0 { return coverBottom }
        return showOverlay && !panelCoversBottom ? (controlsHeight ?? SubtitleOverlayView.fallbackControlsInset) : 0
    }

    /// Welle F-h: Spur-Panel öffnen, per Wisch (Pan-Recognizer der Spul-Steuerung) oder Klick auf den Rand
    /// (`onMoveCommand`); tvOS meldet einen Wisch nicht als Move-Befehl. F-h3: welche Geste öffnet, hängt vom Stil ab.
    private func openTracks(_ gesture: TrackPanelGesture) {
        // Wave P-b: the vertical direction the track style leaves free opens the side panel.
        let side = sideExtras != nil && SidePanelGesture.opens(trackStyle: trackStyle, gesture: gesture)
        if side, !showTracks, let why = SidePanelGesture.holdBack(controlsVisible: showOverlay && !pauseCard.isVisible,
                                                                 sincePanelClosed: lastPanelClose.map { ProcessInfo.processInfo.systemUptime - $0 }) {
            RemoteLog.info("player", "Seitenpanel nicht geöffnet (\(gesture.logText)): \(why)")
            poke()   // the press shows the control bar (a swipe does not reach onMoveCommand's poke)
            return
        }
        openPanel(side: side, guardStyle: side ? SidePanelGesture.guardStyle(for: gesture) : trackStyle, gesture: gesture,
                  via: "\(gesture.logText), \(side ? "Seitenpanel" : trackStyle.title)")
    }

    /// Opens the track or side panel behind the same guards for a gesture and a quick button (`gesture` nil).
    private func openPanel(side: Bool, guardStyle: TrackPanelStyle, gesture given: TrackPanelGesture? = nil,
                           page: SidePanelPage? = nil, column: TrackPanelColumn? = nil, via: String) {
        let gesture = given ?? (TrackPanelEntry.opens(style: guardStyle, gesture: .clickDown) ? .clickDown : .clickUp)
        switch TrackPanelEntry.decide(style: guardStyle, gesture: gesture,
                                      leaving: leaving, scrubbing: scrub.isActive, upNextShowing: upNext != nil,
                                      failureShowing: failureNotice != nil, alreadyOpen: showTracks,
                                      skipPromptShowing: skip.holdsFocus, lock: trackLock) {
        case .open:
            onUserInput()
            // Gesammelter ±10-s-Sprung nicht parallel zu einem Ton-Neuladen aus dem Panel (R1 M3).
            if pendingSeek != nil {
                seekTask?.cancel(); seekTask = nil; pendingSeek = nil
                RemoteLog.info("player", "Gesammelter Sprung verworfen (Spur-Panel öffnet)")
            }
            RemoteLog.info("player", "Spur-Panel öffnen (\(via)) · " + TrackChoice.summary(
                audio: TrackChoice.active(engine.audioTracks, id: engine.activeAudioID),
                subtitle: TrackChoice.active(engine.subtitleTracks, id: engine.activeSubtitleID))
                + " · \(engine.audioTracks.count) Ton, \(engine.subtitleTracks.count) UT")
            sideOpen = side
            sidePage = page; trackColumn = column
            showTracks = true
        case .cancelUpNext:
            onUserInput()
            withAnimation(theme.motion.gated(.default)) { upNext = nil }; upNextCancelled = true
            RemoteLog.info("player", "Up-next abgebrochen")
        case .ignore(.otherGesture) where !gesture.isSwipe:
            break   // ▲/▼ der anderen Richtung tut nichts, wie bisher ▲ (kein Log-Rauschen)
        case .ignore(let why):
            RemoteLog.info("player", "Spur-Panel nicht geöffnet (\(via)): \(why.logText)")
        }
    }

    /// Welle F-h R1: Spurwahl gesperrt während Neuaufbau, Fehlerleiter, Start (TrackLock in PlayerCore).
    var trackLock: TrackLock? {
        TrackLock.current(restoring: restoring, recovering: recovering, loadInFlight: stab.loadInFlight,
                          startPending: stab.startPending, waitingForNetwork: stab.networkNotice != nil,
                          engineError: engine.errorText != nil, audioSwitching: audioSwitch.isActive)
    }

    /// Welle F-h2 R1: Ton-Neuladen aus dem Panel begonnen.
    private func beginAudioSwitch(_ id: Int) {
        audioSwitch.begin(id, now: Date())
        // Zeitgrenzen (verworfen nach 3 s, hart nach 30 s) auch ohne Engine-Änderung und bei offenem Panel prüfen.
        audioSwitchTick?.cancel()
        audioSwitchTick = Task { @MainActor in
            while !Task.isCancelled, let d = audioSwitch.nextDeadline {
                try? await Task.sleep(for: .seconds(max(0, d.timeIntervalSinceNow) + 0.1))
                guard !Task.isCancelled else { return }
                checkAudioSwitch()
            }
        }
        RemoteLog.info("player", "Tonwechsel lädt (Ton-ID \(id)) · Untertitel/Versatz gesperrt")
    }

    private func checkAudioSwitch() {
        guard audioSwitch.isActive else { return }
        let target = audioSwitch.target
        if let o = audioSwitch.update(activeID: engine.activeAudioID, isLoading: engine.isLoading,
                                      failed: engine.errorText != nil, now: Date()) {
            RemoteLog.info("player", "Tonwechsel \(o.logText) (Ziel \(target.map(String.init) ?? "-") · aktiv \(engine.activeAudioID.map(String.init) ?? "-")) · Spurwahl frei")
        }
    }

    private func togglePlay() {
        guard !leaving else { return }
        // Ein Druck kann doppelt ankommen (Play/Pause-Taste + Systembefehl): zweiten innerhalb 350 ms ignorieren.
        let now = Date()
        if now.timeIntervalSince(lastToggle) < 0.35 { RemoteLog.info("player", "Play/Pause doppelt, ignoriert"); return }
        lastToggle = now
        life.userResumed()
        if upNext != nil { startNext(); return }
        let before = engine.stateText
        if engine.errorText != nil { recoveryPlan.reset(); recover("Neuer Versuch per Play/Pause", manual: true); return }
        if restorePending { restoreAndPlay(); poke(); return }
        engine.togglePlayPause()
        RemoteLog.info("player", "Play/Pause gedrückt · Zustand vorher \(before)")
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            RemoteLog.info("player", "Play/Pause · Zustand danach \(engine.stateText)")
            if !engine.isPlaying { saveProgress(); onPause() }
        }
        poke()
    }

    /// While a source loads or after an error the engine's clock is at 0: a jump from there would lead to the start.
    var jumpsPossible: Bool { engine.duration > 0 && engine.errorText == nil && !recovering && !stab.loadInFlight && !reloadMemory.engineEmpty }

    /// ±10 s sammeln und nach 450 ms einmal springen.
    private func queueSeek(_ delta: Double) {
        guard !leaving else { return }
        // Bild nach dem Hintergrund freigegeben: erst Play baut neu auf (ein Neuaufbau würde von selbst starten).
        guard !restorePending, !restoring else { RemoteLog.info("player", "Sprung gesperrt bis Play/Neuaufbau (nach Hintergrund)"); return }
        guard jumpsPossible else { RemoteLog.info("player", "Sprung gesperrt (Quelle lädt oder Fehler)"); return }
        dropFractionJump()
        let base = pendingSeek ?? engine.currentTime
        let limit = engine.duration > 10 ? engine.duration - 5 : .greatestFiniteMagnitude
        let target = min(max(0, base + delta), limit)
        pendingSeek = target
        seekTask?.cancel()
        seekTask = Task {
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            RemoteLog.info("player", "Sprung \(Int(engine.currentTime)) → \(Int(target))s")
            await engine.seek(target)
            // Task 3.5 (W-B-5): replaced by a newer press meanwhile: that task owns `pendingSeek` now.
            guard !Task.isCancelled else { return }
            pendingSeek = nil
        }
    }

    /// Welle G-a: Schnellsuchlauf beginnt. Ein gesammelter ±10-s-Sprung springt nicht mehr (Ziel = Ausgangsstelle,
    /// der Sprung desselben Drucks fällt weg: `FastSeek.origin`); gesprungen wird erst bei Select/Play.
    private func fastSeekOrigin(forward: Bool) -> Double {
        let age = lastArrow.map { ProcessInfo.processInfo.systemUptime - $0.at }
        let from = FastSeek.origin(pending: pendingSeek, current: engine.currentTime, lastArrowForward: lastArrow?.forward,
                                   lastArrowAge: age, forward: forward)
        if pendingSeek != nil { RemoteLog.info("player", "Gesammelter Sprung → Schnellsuchlauf ab \(Int(from))s") }
        seekTask?.cancel(); seekTask = nil; pendingSeek = nil
        dropFractionJump()   // Task 3.2 fix: holding ◀/▶ wins over a pending sync jump
        return from
    }

    /// Fehler: einordnen (PlayerCore `RecoveryPlanner`) und je Klasse gleiche Quelle neu laden, Link neu auflösen,
    /// nächste Quelle oder Meldung. `manual`: Nutzer will es erneut versuchen, auch wo die Leiter aufgeben würde.
    /// `failure`: eigener Fehler (Lade-Wächter); `networkBack`: Netz zurück nach `.waitForNetwork` (Welle C-a).
    func recover(_ reason: String, manual: Bool = false, failure given: PlaybackFailure? = nil, networkBack: Bool = false) {
        guard !leaving else { return }
        addonSubTask?.cancel()
        recoveryPlan.canReresolve = reresolve != nil
        let failure = given ?? engine.playbackFailure ?? PlaybackFailure(message: reason)
        let (cls, planned) = networkBack ? (PlaybackErrorClass.offline, recoveryPlan.networkRestored())
                                         : recoveryPlan.next(for: failure, context: stabilityContext())
        var step = planned
        if case .giveUp = planned {
            // Trailer: nie stehen bleiben (zurück zur Detailseite mit Hinweis); Nutzerwunsch: trotzdem versuchen.
            if fallsBackOnLoadError { step = .nextSource } else if manual { step = planned.forManualRetry }
        } else if manual { step = planned.forManualRetry }
        retryHint = step.waitHint(for: cls)
        RemoteLog.info("player", "Fehlertext: \(LogRedact.text(reason).prefix(200))")   // the screen only names the class
        RemoteLog.info("player", "Fehler eingeordnet: \(cls.rawValue) (\(failure.logText)) → \(step) · Versuch \(recoveryPlan.total)/\(recoveryPlan.maxAttempts) · bei \(Int(lastGoodTime))s")
        // Start hängt noch in engine.load (Lade-Wächter, Netz): abbrechen; neu gestartet wird unten bzw. nach dem Netz.
        // Auch eine angesetzte, noch nicht begonnene Wiederholung (`startPending`, Wartezeit/frischer Link) zählt.
        let startAborted = stab.loadInFlight || stab.startPending
        if startAborted { loadTask?.cancel(); stabilityLoadEnded() }
        switch step {
        case .nextSource:
            // Task 3.5 (W-A-5): an unclassified transport error is not held against the source (nil = no verdict).
            if let v = SourceVerdict.forNextSource(cls, failure: failure, reachedFirstFrame: stab.firstFrameSeen) { onSourceVerdict(v) }
            saveProgress(); stopBeforeFallback(); leave { onFallback(cls.label) }; return
        case .giveUp(let message):
            if startAborted { stab.startPending = true }   // „Erneut versuchen“ wiederholt dann den ganzen Start
            saveProgress(); failureNotice = message; return
        case .waitForNetwork(let message):
            saveProgress(); stabilityWaitForNetwork(message, startAborted: startAborted); return
        case .retrySame, .reresolve: break
        }
        // Start war nicht fertig: ganzen Start wiederholen (Ton-/UT-Wahl, Platzhalter-Prüfung), nicht nur neu laden.
        // Bei .reresolve zuerst den frischen Link holen, dann mit ihm den ganzen Start wiederholen.
        if stabilityResumes(startAborted: startAborted) {
            failureNotice = nil; loadError = nil
            recoverTask?.cancel()
            // Bis loadAndStart beginnt (Wartezeit, frischer Link) gilt der Start als offen: ein zweiter Fehler in
            // diesem Fenster wiederholt ebenfalls den ganzen Start statt nur neu zu laden.
            stab.startPending = true
            loadTask = Task {
                if case .retrySame(let delay) = step, delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, !leaving else { return }
                retryHint = nil
                if step == .reresolve {
                    let fresh = await reresolve?()
                    guard !Task.isCancelled, !leaving else { return }
                    guard let fresh else {
                        RemoteLog.info("player", "Kein frischer Link → nächste Quelle")
                        onSourceVerdict(.failed(cls))
                        saveProgress(); stopBeforeFallback(); leave { onFallback(cls.label) }; return
                    }
                    var freshPrefs = prefs
                    freshPrefs.headers = fresh.headers
                    resolvedURL = fresh.url; resolvedPrefs = freshPrefs
                    RemoteLog.info("player", "Frischer Link · Start wird wiederholt")
                } else {
                    RemoteLog.info("player", "Start wird wiederholt")
                }
                await loadAndStart()
            }
            return
        }
        failureNotice = nil
        // Neu laden baut die Sitzung ohnehin neu auf.
        restorePending = false
        // Vor dem ersten Bild (Fehler beim Start) gilt die gewünschte Startstelle, nicht 0.
        // Ein Sprung, der noch nicht angekommen ist (auch ein gesammelter), hat Vorrang.
        let openSeek = pendingSeek ?? engine.seekGoal.target
        let pos = openSeek ?? (lastGoodTime > 0 ? lastGoodTime : (start ?? 0))
        seekTask?.cancel(); pendingSeek = nil
        if let openSeek { engine.seekGoal.issued(openSeek) }   // also for a further attempt
        // UT-Wahl VOR dem Abbau merken (danach ist sie weg) und nach dem Neuladen wieder setzen. Eine Addon-Spur
        // zusätzlich nach URL (sonst Name und Sprache): nach dem Ersatz-Laden fehlt sie und bekommt beim
        // Neuanlegen eine neue ID.
        // Nach einem gescheiterten Neuladen ist die Engine leer: dann gilt die Wahl von vor dem ersten Versuch.
        let reload = beginReload(openSeek: openSeek != nil)
        let sub = reload.choice.subtitle, subByUser = reload.choice.subtitleByUser, external = reload.choice.external
        let audioLanguage = reload.choice.audioLanguage, audioBefore = reload.choice.audio
        // The track that was playing, so the fresh load does not start with the engine's choice and load again.
        var reloadPrefs = resolvedPrefs ?? prefs
        reloadPrefs.audioTrack = audioBefore?.audioID ?? startAudioTrack
        recoverTask?.cancel()
        recoverGen &+= 1
        let gen = recoverGen
        recovering = true
        recoverTask = Task {
            defer { if recoverGen == gen { recovering = false } }
            var reloaded = false
            if case .retrySame(let delay) = step, delay > 0 {
                RemoteLog.info("player", "Neu laden in \(Int(delay)) s")
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, !leaving else { return }
                retryHint = nil
            }
            if step == .reresolve {
                let fresh = await reresolve?()
                guard !Task.isCancelled, !leaving else { return }
                guard let fresh else {
                    RemoteLog.info("player", "Kein frischer Link → nächste Quelle")
                    onSourceVerdict(.failed(cls))
                    saveProgress(); stopBeforeFallback(); leave { onFallback(cls.label) }; return
                }
                RemoteLog.info("player", "Frischer Link · load ab \(Int(pos))s")
                var freshPrefs = prefs
                freshPrefs.headers = fresh.headers
                freshPrefs.audioTrack = audioBefore?.audioID ?? startAudioTrack
                do {
                    try await engine.load(fresh.url, start: pos, prefs: freshPrefs)
                    resolvedURL = fresh.url; resolvedPrefs = freshPrefs; reloaded = true
                }
                catch { await escalate(after: error); return }
            } else {
                do {
                    if reload.fromEngine { try await engine.recover() }
                    else {
                        RemoteLog.info("player", "Neu laden mit load ab \(Int(pos))s (\(openSeek != nil ? "offener Sprung" : "voriger Versuch gescheitert"))")
                        try await engine.load(resolvedURL ?? url, start: pos, prefs: reloadPrefs); reloaded = true
                    }
                }
                catch {
                    // Inzwischen verlassen (z. B. Menü): kein Ersatz-Laden und keine nächste Quelle.
                    guard !Task.isCancelled, !leaving else { return }
                    guard reload.fromEngine else { await escalate(after: error); return }
                    RemoteLog.error("player", "reloadAtCurrentPosition fehlgeschlagen: \(error) → load ab \(Int(pos))s")
                    do { try await engine.load(resolvedURL ?? url, start: pos, prefs: reloadPrefs); reloaded = true }
                    catch { await escalate(after: error); return }
                }
            }
            // Player inzwischen verlassen: nichts mehr wählen, keine Addon-Abfrage starten, nicht weiterspielen.
            guard !Task.isCancelled, !leaving else { return }
            loadError = nil
            reloadMemory.loaded()
            subtitleRestoreOpen = false
            // Nach dem Ersatz-Laden sind alle externen Spuren weg, ihre IDs gelten nicht mehr.
            if reloaded { addonTrackURLs = [:] }
            let steps = startSeq.afterSuccessfulLoad(isFirst: false, remembered: audioBefore, pendingFraction: syncFraction)
            // W-A-1: first successful load of this player (the first load failed): run the whole start.
            if steps.contains(.placeholderCheck) { runStartSteps(steps); return }
            // Externe Spur nach dem Ersatz-Laden (oder wenn sie fehlt) nicht per alter ID setzen: das macht
            // loadAddonSubtitles mit `restore` nach dem Neuanlegen.
            let externalGone = external != nil
                && (reloaded || !engine.subtitleTracks.contains(where: { $0.id == sub && $0.isExternal }))
            if engine.activeSubtitleID != sub, !externalGone {
                if subByUser { engine.selectSubtitle(sub) } else { engine.autoSelectSubtitle(sub) }
            }
            // Addon-UT neu holen, wenn keine externe Spur mehr da ist (Fallback-load verliert sie, oder die
            // Abfrage wurde oben abgebrochen, bevor sie fertig war) oder die aktive fehlt; reloadAtCurrentPosition
            // behält sie. Schon vorhandene URLs legt loadAddonSubtitles nicht doppelt an.
            if externalGone || !engine.subtitleTracks.contains(where: \.isExternal) {
                subtitleRestoreOpen = externalGone
                addonSubTask = Task {
                    await loadAddonSubtitles(audioLanguage: audioLanguage, restore: externalGone ? external : nil)
                    if !Task.isCancelled { subtitleRestoreOpen = false }
                }
            }
            runStartSteps(steps, audioBefore: audioBefore)   // Ton wiederherstellen, Sprung (falls offen), weiterspielen
        }
    }

    /// Every reload of a running title starts here (error ladder, return from the background) and ends with
    /// `reloadMemory.loaded()` when it worked.
    func beginReload(openSeek: Bool) -> (choice: ReloadChoice, fromEngine: Bool) {
        let sub = engine.activeSubtitleID, byUser = engine.subtitleChosenByUser
        let language = engine.audioTracks.first { $0.id == engine.activeAudioID }?.language
        return reloadMemory.begin(current: ReloadChoice(
            subtitle: sub, subtitleByUser: byUser,
            external: ExternalSubtitleRestore(track: engine.subtitleTracks.first { $0.id == sub },
                                              url: sub.flatMap { addonTrackURLs[$0] }, byUser: byUser),
            audioLanguage: language,
            // W-A-3: the audio track before the teardown, chosen again after the reload.
            audio: engine.activeAudioID.map { TrackMemory.Entry(audioID: $0, audioLanguage: language) }),
                                  openSeek: openSeek)
    }

    /// Ersatz-Laden schlug fehl: die Engine meldet den Fehler meist selbst (onChange → recover bricht diese
    /// Aufgabe ab). Sonst nach kurzer Pause selbst die nächste Stufe der Leiter nehmen (kein doppelter Schritt).
    func escalate(after error: Error) async {
        guard !Task.isCancelled, !leaving else { return }
        RemoteLog.error("player", "Neu laden fehlgeschlagen: \(error)")
        try? await Task.sleep(for: .milliseconds(1500))
        guard !Task.isCancelled, !leaving else { return }
        recover("Neu laden fehlgeschlagen")
    }

    /// Start bzw. Weiterspielen nach dem Laden, außer das System hat pausiert (TV aus, Home-Taste).
    private func playUnlessHeld() {
        if life.holdsPlayback { engine.pause(); RemoteLog.info("player", "Bleibt pausiert (App war inaktiv)") }
        else { engine.play() }
    }

    /// `afterExit`: the view goes away after `leave`, which has saved what counts (e.g. "watched").
    func saveProgress(afterExit: Bool = false) {
        MainThreadWatchdog.note("Fortschritt speichern")
        // Fix round 1: a pending sync jump holds progress (the start position would overwrite the synced one).
        guard !sideHoldsProgress, !startSeq.holdsProgress,
              let p = ProgressPoint.toSave(engine: .init(engine.currentTime, of: engine.duration),
                                           openSeek: pendingSeek ?? engine.seekGoal.target,
                                           last: .init(lastGoodTime, of: lastGoodDuration),
                                           leaving: afterExit) else { return }
        report(p.position, p.duration)
    }

    /// Intern auch für PlayerScrub.swift (Steuerleiste beim Spulen zeigen).
    func poke() {
        pauseCard.noteInput()   // Wave P-b
        withAnimation(theme.motion.gated(.default)) { showOverlay = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(quick ? 8 : 4))
            if !Task.isCancelled && engine.isPlaying && !scrub.isActive { withAnimation(theme.motion.gated(.default)) { showOverlay = false } }
        }
    }
}
