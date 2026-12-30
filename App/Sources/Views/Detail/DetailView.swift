import SwiftUI
import Combine
import PlayerCore

/// Detailseite: Hintergrund, Beschreibung, Abspielen (Film) bzw. Staffeln/Folgen (Serie).
struct DetailView: View {
    @Environment(AppModel.self) var model
    @Environment(\.navigate) private var navigate
    /// Task 5.3: the detail options (`theme.detail`: layout, description, cast, badges, ratings).
    @Environment(\.theme) private var theme
    let item: MetaPreview
    @State private var meta: MetaDetail?
    @State private var season = 1
    /// W3 (DET-01/02/03): what the page has (ID, type, Cinemeta, TMDB, addon, ratings) and may show; replaces the
    /// old `loading` flag. Reached stages stay when the page is covered and comes back.
    @State private var stages: DetailStages
    /// Stage 0 (memory caches, no network) ran.
    @State private var staged = false
    /// W3-3: „Abspielen“ pressed before the IMDb ID; carried out when the ID comes. Final review F1: dropped when
    /// the focus leaves the button, the full-text sheet opens, or 5 s pass (PlayerCore `PendingPlay`).
    @State private var pendingPlay: PendingPlay?
    /// Why the ID lookup ended without an ID (set with `stages.id = .missing`): TMDB answered without one, or it
    /// was not reachable. Not cached: the next visit asks again.
    @State private var idMiss: DetailIDMiss = .noID
    /// Cinemeta's answer, kept for the merges of stage 1 (TMDB may answer after it).
    @State private var baseHeld: MetaDetail?
    /// Stage 2: the full merge (with the addon) is applied; stage-1 merges no longer overwrite it.
    @State private var fullMerged = false
    /// Stage 0 found the merged meta in the cache (`detail.complete` field `cache`).
    @State private var metaFromCache = false
    @State private var techStarted = false
    /// The season of the next unwatched episode was chosen once the episodes came.
    @State private var seasonChosen = false
    /// Episode texts in the profile language per season; applied again when a later merge replaces `meta`.
    @State private var translated: [Int: [Int: LocalizedEpisode]] = [:]
    /// `markLoad(.usable)` / `detail.ready` and `markLoad(.complete)` / `detail.complete` logged (once per page).
    @State private var usableMarked = false
    @State private var completeMarked = false
    /// The page was left before it was complete, so `detail.complete` would include the time spent elsewhere.
    @State private var leftBeforeComplete = false
    /// W3-4 (fix round 1): the invisible target had the focus, and the user moved it away while it still stood.
    /// The one-time move to the episode happens only while the focus never left the target.
    @State private var quietTargetFocused = false
    @State private var leftQuietTarget = false
    /// `detail.complete` field `bewertung`: `neu` (definitive MDBList answer), `alt` (stored values after a timeout,
    /// error or pause), `keine` (no key, or nothing stored).
    @State private var ratingsKind = "keine"
    @State private var ratings: ExternalRatings?
    /// Beste Technik-Werte über die Quellen (Qualitätszeile nach Einstellungen in `techBadges`, Welle E-a).
    @State private var best: DetailQuality?
    @State private var certification: String?
    @State private var extra: LocalizedMeta?
    @State private var trailer: TrailerPlay?
    @State private var trailerLoading = false
    @State private var trailerNote: String?
    @State private var showFullText = false
    @State private var trailerTask: Task<Void, Never>?
    /// Wave 0: the page was left before loading ended, so `detail.ready` would include the time spent elsewhere.
    @State private var leftBeforeLoaded = false
    /// Startfokus nur einmal setzen, sonst springt er bei der Rückkehr (z. B. von Folge 7 auf Folge 1).
    @State private var didInitialFocus = false
    /// Zeitpunkt des ersten Erscheinens und ob „erste Plaketten“ schon geloggt ist (Gerätemessung Addon-Antwortzeit).
    @State private var appeared: Date?
    /// Task 1.8: the same moment on the monotonic clock (`systemUptime`) for `detail.badges`.
    @State private var appearedUptime: TimeInterval?
    @State private var badgesLogged = false
    /// Wave F-p: arrival times of the page's parts (one log line „Ladezeiten …“).
    @State private var timeline: DetailLoadTimeline?
    /// Welle G-a: „Sofort abspielen / Beste Wahl“ (Film): gewählte Quelle; `choiceChecked` = Quellen bekannt
    /// (dann ohne Wahl der Hinweis „Keine Quelle gefunden“). `entryFocusAt`: Zeit des Eintritts-Fokus.
    @State private var choice: BestChoice.Pick?
    @State private var choiceChecked = false
    @State private var entryFocusAt: Date?
    /// Wave F-n: measured height of the info block (meta line to description); the poster left of it takes it.
    @State private var infoHeight: CGFloat = 0
    /// Startfokus auf der Hauptaktion, nicht auf der (darüber liegenden) Beschreibung.
    /// W3-4: `pending` = the invisible target that holds the focus while a series waits for its episodes.
    /// Fix round 1: `trailer` tagged, so a focus on it is never taken for "nothing focused".
    /// Stage: the round buttons beside the main one (`watchlist`, `seen`, `more`).
    enum Focus: Hashable { case play, best, episode(String), overview, pending, trailer, watchlist, seen, more, retry, season(Int) }
    @FocusState private var focus: Focus?
    /// Next episode and next air date, worked out once per state (several reads per focus step).
    @State private var planCache = EpisodePlanCache()
    /// „Erneut versuchen“ is on its way.
    @State private var retryingEpisodes = false
    /// Running number of the pick for „Sofort abspielen“: an older ranking that ends later is dropped.
    @State private var choiceRun = 0
    @State private var partialRanking = false
    /// Fokusziel mit Staffel (nil = Film bzw. keine Folgen) und Folgen-ID zum Hinscrollen.
    struct FocusTarget {
        var season: Int? = nil
        var focus: Focus = .play
        var video: String? = nil
    }
    /// Welle F-c (§3.2): Quellenliste/Player geöffnet; bei der Rückkehr Fokus auf „Abspielen“ bzw. die nächste
    /// ungesehene Folge (auch über die Staffelgrenze). Zähler startet die Rückkehr-Aufgabe (.task(id:)).
    @State private var openedPlayback = false
    /// Fortschritts-Stand beim Öffnen: nur wenn danach wirklich gespielt wurde (Stand geändert), springt der Fokus
    /// (Review F-c M1); sonst bleibt der System-Fokus auf der gedrückten Zeile.
    @State private var openedPlaybackStamp: Date?
    @State private var returnFocusToken = 0
    /// Rückkehr noch auszuführen; `.task(id:)` läuft bei jedem Erscheinen erneut (Review F-c I1).
    @State private var pendingReturnFocus = false
    /// Folge, zu der die Folgenliste scrollt, bevor sie den Fokus bekommt (LazyVStack legt sie sonst nicht an).
    @State private var scrollTarget: String?
    @State private var scrollRequest = 0
    /// Review W1: a title logo that did not load; the head falls back to poster and text title.
    @State private var failedLogo: String?
    /// Review W3: height of the scroll area (safe area), measured; 0 until the first layout.
    @State private var scrollAreaHeight: CGFloat = 0
    @State private var kinoLogged = false
    /// Review (minor): the return from the player sets the season itself and its focus target; the season
    /// change must not scroll the row to its start over that target.
    @State private var skipRowStart = false
    /// Stage: the episode the short head describes; set while the focus is below the buttons.
    @State private var headEpisode: String?
    /// Stage: top of the scroll area on screen (tab bar or sidebar).
    @State private var scrollAreaTop: CGFloat = 157
    /// Whole text of one episode (long press on it).
    @State private var episodeText: EpisodeText?
    /// This page in the frame meter.
    @State private var meterID = UUID()

    init(item: MetaPreview) {
        self.item = item
        // Stage 0 without the model: an IMDb tile has its ID; a fixed type decides movie or series. A `tmdb:` tile's
        // cached ID is added in `onAppear` (the environment is not there yet).
        let typed = ContentKind.typeDecides(item.type)
        _stages = State(initialValue: DetailStages(id: item.id.hasPrefix("tt") ? .known(item.id) : .pending,
                                                   isSeries: typed ? ContentKind.isEpisodic(type: item.type) : nil))
    }

    /// Wave W-a: "anime" and other episodic addon types count as series (`ContentKind`); an unknown type once
    /// Cinemeta answered (`DetailStages.settleBase`). Until then the page is no series.
    private var isSeries: Bool { stages.isSeries == true }

    /// The IMDb ID once known.
    private var imdb: String? { if case .known(let id) = stages.id { id } else { nil } }

    /// Type for Cinemeta, TMDB and the caches.
    private var metaType: String { isSeries ? "series" : "movie" }

    var body: some View {
        let spec = layoutSpec
        ZStack(alignment: .topLeading) {
            // W3: the meta's images only once they are settled (no second swap); the tile's picture stands in.
            DetailBackdrop(meta: imagesSettled ? meta?.background : nil, tile: item.background, shades: spec.shades)
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: Theme.Space.l) {
                        // Review W2: the head above the backing of `lower`, which reaches up into it.
                        Group { if stage { stageHead } else { head(spec) } }.zIndex(1)
                        lower(spec)
                    }
                    .padding(.vertical, Theme.Space.edgeVertical)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                    guard abs(h - scrollAreaHeight) >= 1 else { return }
                    scrollAreaHeight = h
                    logKinoHead(layoutSpec)
                }
                .onChange(of: scrollRequest) {
                    // Stage: only the row itself scrolls (`stageEpisodes`), the buttons stay in view.
                    guard !stage, let id = scrollTarget else { return }
                    proxy.scrollTo(id)
                }
                .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { y in
                    if stage, scrollAreaHeight == 0 || headEpisode == nil, abs(y - scrollAreaTop) >= 1 { scrollAreaTop = y }
                }
                .onChange(of: focus) { old, f in
                    FrameMeter.pageMoved(id: meterID)
                    if stage { followFocus(f, from: old, proxy) }
                }
                .onScrollPhaseChange { _, phase in if phase != .idle { FrameMeter.pageMoved(id: meterID) } }
            }
            // W3-4: a series (or a title of open type) waits on the invisible target for its episodes.
            .defaultFocus($focus, stages.needsQuietTarget ? .pending : movieMainFocus)
            // Die App-Akzentfarbe (RootView .tint) färbte Knöpfe und Text-Knöpfe hier flächig: normale tvOS-Knöpfe.
            .tint(Color?.none)
        }
        // Task 3.7 (A-A-6): badges (and the „Sofort abspielen“ pick) from the first intermediate result of the
        // search, not only after the slowest addon. Movies only; the cache path above wins when it has a state.
        .streamSearchPartials(id: imdb ?? "", loading: stages.isSeries == false && imdb != nil && best == nil) { applyPartialStreams($0) }
        .onAppear {
            // Return to the page (source list, player): reached stages stay, `.task` loads only what is missing.
            let returning = staged
            FrameMeter.appeared(.detail, id: meterID)
            if returning, openedPlayback {
                openedPlayback = false
                if playbackStamp != openedPlaybackStamp {
                    pendingReturnFocus = true
                    returnFocusToken += 1
                } else {
                    RemoteLog.info("fokus", "Detail: zurück ohne Wiedergabe, Fokus bleibt")
                }
            }
            var headMs: Int?
            if appeared == nil {
                appeared = Date(); appearedUptime = ProcessInfo.processInfo.systemUptime
                // W3: head time from the press (`nav: → detail`) to the first appearance; the stamp is used once.
                headMs = DetailHeadTiming.ms(pushedID: DetailNavStamp.last?.id, pushedUptime: DetailNavStamp.last?.uptime,
                                             itemID: item.id, appearedUptime: appearedUptime ?? 0)
                DetailNavStamp.last = nil
            }
            if !returning { stageZero() }
            // Final review F2: logged after stage 0, which may know the type from the caches; still open: `offen`.
            if let headMs {
                let art = stages.isSeries.map { $0 ? "serie" : "film" } ?? "offen"
                RemoteLog.metric(.detailHead, ms: headMs, fields: ["art": art])
            }
            // Welle G-a: nach dem Player neu wählen (8-h-Gedächtnis, letzte Quelle können sich geändert haben).
            if returning, let id = imdb { updateChoice(id) }
            // Quellen schon im Cache (z. B. zweiter Besuch): Technik-Plaketten gleich, nicht erst nach dem Laden.
            // Task 3.8: one ranked list for the badges and the pick.
            if best == nil, stages.isSeries == false, let id = imdb, model.cachedStreams(id: id) != nil {
                if techStarted { Task { await showCachedTech(id) } } else { startTech(id) }
            }
        }
        .task { await load() }
        // Fix round 1: the entry focus runs beside the loading (its sleeps never hold a request back); it starts when
        // the page has its main action (movie button, or a series' episodes).
        .task(id: entryReady) { await entryFocus() }
        .onChange(of: stages) { noteStages() }
        .onChange(of: focus) { old, new in
            if new == .pending { quietTargetFocused = true }
            // A move while the target still stands is the user's, also onto an untagged card (focus nil, e.g. cast
            // or studios); its removal (episodes came, `needsQuietTarget` already false) is not.
            if old == .pending, new != .pending, stages.needsQuietTarget { leftQuietTarget = true }
            if pendingPlay != nil, new != .play { dropPendingPlay(.focusLeft) }
        }
        .onChange(of: showFullText) { _, open in if open, pendingPlay != nil { dropPendingPlay(.sheetOpened) } }
        // Final review F1: a kept press waits at most 5 s for the ID.
        .task(id: pendingPlay) {
            guard let p = pendingPlay else { return }
            try? await Task.sleep(for: .seconds(PendingPlay.expiry))
            guard !Task.isCancelled, pendingPlay == p else { return }
            dropPendingPlay(.expired)
        }
        // Wave F-p: a part that never arrives (no TMDB key, no sources): the line comes after 10 s with „–“.
        .task {
            try? await Task.sleep(for: .milliseconds(DetailLoadTimeline.giveUpMilliseconds))
            guard !Task.isCancelled, timeline?.logged != true else { return }
            if timeline == nil { timeline = DetailLoadTimeline(title: item.name, expectsTech: !isSeries) }
            if let line = timeline?.takeLine(force: true) { RemoteLog.info("detail", line) }
        }
        .task(id: returnFocusToken) {
            guard pendingReturnFocus else { return }
            // Erst nach dem Zurück-Übergang: sonst setzt die Rückkehr-Animation den Fokus wieder auf den alten Knopf.
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            // Erst hier verbrauchen (Re-Review N1): eine abgebrochene Aufgabe (alte id beim Erscheinen) lässt das
            // Flag für die neu gestartete stehen.
            pendingReturnFocus = false
            let target = playbackFocusTarget()
            if let s = target.season, s != season {
                skipRowStart = true
                season = s
            }
            await applyFocus(target, reason: "nach dem Player")
        }
        .onChange(of: season) {
            scrollRowToStart()
            Task { await translateSeason() }
        }
        // Welle G-a (§3.2): Karte kommt kurz nach dem Eintritt (Quellen liefen noch): Fokus wandert mit, solange er
        // noch auf „Abspielen“ steht und der Eintritt höchstens 2 s her ist.
        .onChange(of: choice != nil) { _, has in
            guard has, DetailPage.lateCardTakesFocus(setting: model.profile.player.instantPlay, isSeries: isSeries,
                                                     focusOnPlay: focus == .play,
                                                     sinceEntry: entryFocusAt.map { Date().timeIntervalSince($0) }) else { return }
            focus = .best
            RemoteLog.info("fokus", "Detail Eintritt: Sofort abspielen (Karte nachgeladen)")
        }
        // Wave F-n: setting changed while the page is open: build or drop the card.
        .onChange(of: model.profile.player.instantPlay) { if let id = imdb { updateChoice(id) } }
        .onDisappear {
            FrameMeter.disappeared(id: meterID)
            trailerTask?.cancel()
            if !stages.usable { leftBeforeLoaded = true }
            if !stages.complete { leftBeforeComplete = true }
            // Wave F-p R1: page left before all parts arrived: log what came so far (missing parts „–“), so a later
            // give-up timer on return does not count time spent elsewhere.
            if timeline == nil, appeared != nil { timeline = DetailLoadTimeline(title: item.name, expectsTech: !isSeries) }
            if let line = timeline?.takeLine(force: true) { RemoteLog.info("detail", line) }
        }
        .sheet(isPresented: $showFullText) { FullTextSheet(title: item.name, text: overview) }
        .sheet(item: $episodeText) { e in FullTextSheet(title: e.title, text: e.text) }
        .fullScreenCover(item: $trailer) { t in
            PlayerScreen(url: t.stream.url,
                         request: PlayRequest(type: item.type, id: "trailer:\(t.key)", title: "Trailer · \(item.name)", item: item),
                         headers: t.stream.headers,
                         onEnded: { _ in trailer = nil },
                         onFallback: { reason in
                             trailer = nil
                             RemoteLog.info("trailer", "\(t.key) Wiedergabe fehlgeschlagen (\(t.stream.client)): \(reason)")
                             // Trailerio-Datei nicht abspielbar → bestehender YouTube-Weg.
                             if t.stream.client == "trailerio", YouTubeResolver.isVideoID(t.key) {
                                 trailerTask = Task { await playTrailer(t.key, useTrailerio: false) }
                             } else {
                                 trailerNote = "Trailer nicht verfügbar"
                             }
                         },
                         isTrailer: true, remoteHLS: t.stream.isHLS)
                .environment(model)
        }
    }

    /// Letzte Änderung am Fortschritt dieses Titels (nil = noch nie gespielt).
    private var playbackStamp: Date? { imdb.flatMap { model.progress.latest(forItem: $0)?.updated } }

    private func markOpenedPlayback() {
        openedPlayback = true
        openedPlaybackStamp = playbackStamp
    }

    // MARK: W3 (DET-01/02): loading stages

    /// Stage 0, without network: the ID a `tmdb:` tile looked up before, and the merged meta and TMDB texts of an
    /// earlier visit (`cache ja`). Runs once per page, in `onAppear`.
    private func stageZero() {
        staged = true
        if stages.id == .pending, let id = model.cachedIMDbID(for: item) { stages.id = .known(id) }
        if let id = imdb {
            markLoad(.id)
            if let series = stages.isSeries {
                if let m = model.cachedMeta(type: series ? "series" : "movie", imdb: id, log: true) {
                    // The cache holds only merges with Cinemeta's and the addon's real answer (DET-04).
                    metaFromCache = true
                    fullMerged = true
                    setMeta(m)
                    stages.settleBase(meta: m, catalogType: item.type)
                    stages.addonSettled = true
                    markLoad(.base)
                    markLoad(.meta)
                }
                if let l = model.cachedLocalized(imdb: id, series: series) {
                    applyLocalized(l)
                    stages.localizedSettled = true
                }
            }
        }
        chooseSeasonIfReady()
        noteStages()
    }

    /// Stages 1 and 2. Runs on every appearance (`.task` is cancelled when the source list covers the page) and
    /// loads only what is still missing; each answer goes into the page at once.
    private func load() async {
        if !staged { stageZero() }
        if stages.id == .pending {
            // Task 6 (NET-02): a `tmdb:` tile's ID and its TMDB texts come from one request.
            let (id, texts, failed) = await model.detailLookup(for: item)
            // A lookup cut off by leaving the page is no "not found"; and a page already popped must not open the
            // source list for a kept press (W3-3). The next appearance asks again (ID cache).
            if Task.isCancelled { return }
            if stages.id == .pending {
                if let id {
                    stages.id = .known(id)
                    markLoad(.id)
                    // The texts were asked for the tile's type; an open type waits for Cinemeta (`loadLocalized`).
                    if let texts, stages.isSeries == (item.type == "series") { settleLocalized(texts) }
                    if let p = pendingPlay {
                        pendingPlay = nil   // at most once
                        if let r = p.dropReason(now: Date(), focusOnPlay: focus == .play, sheetOpen: showFullText) {
                            RemoteLog.info("detail", r.logLine)
                        } else {
                            RemoteLog.info("detail", "Abspielen mit der ID ausgeführt")
                            playMovie(id)
                        }
                    }
                } else {
                    idMiss = DetailIDMiss(lookupFailed: failed)
                    stages.id = .missing
                    if pendingPlay != nil { dropPendingPlay(idMiss.drop) }
                    // No ID, no Cinemeta: the base is settled without meta (decides an open type, completes the page).
                    stages.settleBase(meta: nil, catalogType: item.type)
                    markLoad(.base)
                }
            }
        }
        guard let id = imdb else { return }
        if stages.isSeries == false { startTech(id) }
        if stages.isSeries == nil {
            // Unknown addon type: Cinemeta's episode list decides movie or series first (TMDB asks per type).
            await loadBase(id)
        }
        async let texts: Void = loadLocalized(id)
        async let base: Void = loadBase(id)
        async let merged: Void = loadMerged(id)
        async let rated: Void = loadRatings(id)
        _ = await (texts, base, merged, rated)
        guard !Task.isCancelled else { return }
        await translateSeason()
    }

    /// Stage 1: Cinemeta (shared with the merge, at most 8 s). Settles the base and an open type, shows the
    /// episodes and merges with the TMDB texts already there.
    private func loadBase(_ id: String) async {
        guard !stages.baseSettled else { return }
        let answer = await model.baseMetaResult(type: metaType, imdb: id), b = answer.meta
        guard !stages.baseSettled else { return }
        baseHeld = b
        stages.settleBase(meta: b, catalogType: item.type, failed: !answer.complete)
        if !fullMerged, let m = MetaImageChoice.merge(base: b, addon: nil, localized: extra, preferAddonImages: addonImagesOn) {
            setMeta(m)
        }
        markLoad(.base)
        if stages.isSeries == false { startTech(id) }
        chooseSeasonIfReady()
    }

    /// „Erneut versuchen“ (also when the network is back): asks for the episodes once more.
    private func retryEpisodes() {
        guard let id = imdb, isSeries, !retryingEpisodes else { return }
        RemoteLog.info("detail", "Folgen: erneuter Versuch")
        retryingEpisodes = true
        stages.retryEpisodes()
        model.forgetAddonMetaFailure(type: metaType, imdb: id)
        Task {
            let answer = await model.baseMetaResult(type: metaType, imdb: id)
            let m = await model.meta(type: metaType, imdb: id, log: true)
            let onButton = focus == .retry
            if let b = answer.meta { baseHeld = b }
            if let m = m ?? answer.meta { setMetaKeepingSeason(m) }
            stages.settleBase(meta: meta, catalogType: item.type, failed: !answer.complete)
            stages.addonSettled = true
            retryingEpisodes = false
            guard !seasons.isEmpty else { return }
            // The button is gone: on to the episode that comes next.
            if onButton { await applyFocus(playbackFocusTarget(), reason: "Folgen nachgeladen") }
            await translateSeason()
        }
    }

    /// Stage 1: TMDB texts in the profile language (age rating, cast, trailer); merged with Cinemeta if it is there.
    private func loadLocalized(_ id: String) async {
        guard !stages.localizedSettled else { return }
        let l = await model.localized(imdb: id, series: isSeries)
        if l == nil, Task.isCancelled { return }
        settleLocalized(l)
    }

    /// Shows the TMDB texts once and merges them with Cinemeta if it is there.
    private func settleLocalized(_ l: LocalizedMeta?) {
        guard !stages.localizedSettled else { return }
        applyLocalized(l)
        stages.localizedSettled = true
        if !fullMerged, let b = baseHeld,
           let m = MetaImageChoice.merge(base: b, addon: nil, localized: l, preferAddonImages: addonImagesOn) {
            setMeta(m)
        }
    }

    /// Stage 2: the full merge with the metadata addon (it waits at most 3 s); `model.meta` also keeps it for the
    /// next visit (DET-04). W3-2: an addon answer after that only brings its IMDb rating to the open page.
    private func loadMerged(_ id: String) async {
        guard !fullMerged else { return }
        let type = metaType
        let m = await model.meta(type: type, imdb: id, log: true)
        // Cut off by leaving the page, the merge may lack parts; the next appearance merges again (or from cache).
        guard !Task.isCancelled, !fullMerged else { return }
        fullMerged = true
        if let m { setMetaKeepingSeason(m) }
        stages.addonSettled = true
        markLoad(.meta)
        // Not awaited: the late answer may take the addon's whole limit; the rest of the page does not wait for it.
        Task {
            guard let late = await model.lateAddonMeta(type: type, imdb: id), let current = meta else { return }
            let next = DetailStages.lateAddon(current, addon: late)
            let episodes = (next.videos?.count ?? 0) - (current.videos?.count ?? 0)
            setMetaKeepingSeason(next)
            RemoteLog.info("detail", "Addon nach der Wartezeit: \(episodes > 0 ? "Bewertung und \(episodes) Folgen" : "nur die Bewertung") übernommen")
            if episodes > 0 { await translateSeason() }
        }
    }

    /// Stage 2: MDBList. Any answer settles the ratings; a timeout, error or pause shows the stored values.
    private func loadRatings(_ id: String) async {
        guard !stages.ratingsSettled else { return }
        let a = await model.ratingsAnswer(imdb: id, series: isSeries)
        // Fix round 1 (ruling): every answer not cut off by leaving the page settles the ratings; RatingsStore keeps
        // `definitive` for its own cache. The metric field `bewertung` tells fresh from stored values.
        if Task.isCancelled, a?.definitive != true { return }
        guard !stages.ratingsSettled else { return }
        if let r = a?.ratings { ratings = r }
        markLoad(.ratings)   // Wave 0: ratings answered (or known to be missing)
        if let a, !a.definitive {
            RemoteLog.info("detail", "Bewertungen ohne gültige Antwort (Zeitgrenze, Fehler oder Pause)")
        }
        ratingsKind = a.map { $0.definitive ? "neu" : ($0.ratings != nil ? "alt" : "keine") } ?? "keine"
        stages.ratingsSettled = true
        if certification != nil || ratings?.certification != nil
            || !model.ratingBadges(imdbRating: meta?.imdbRating, mdblist: ratings).isEmpty {
            logFirstBadges("Bewertungen")
        }
    }

    /// The meta into the page, with the episode texts of the seasons translated so far.
    private func setMeta(_ m: MetaDetail) {
        var out = m
        for (s, eps) in translated { out = out.applying(season: s, episodes: eps) }
        meta = out
    }

    private var addonImagesOn: Bool { model.profile.appearance.titles.addonImages }

    /// Series: the season of the next unwatched episode (§3.2 „Weiter: S2 F5“), else of the last watched one; once,
    /// when the episodes come.
    /// Package C (A-3): episodes that come only with the metadata addon arrive after the season was chosen (from an
    /// empty list, whose season bar is hidden); then the season is chosen again.
    private func setMetaKeepingSeason(_ m: MetaDetail) {
        let hadSeasons = !seasons.isEmpty
        setMeta(m)
        if !hadSeasons, seasonChosen, !seasons.isEmpty { seasonChosen = false; chooseSeasonIfReady() }
    }

    private func chooseSeasonIfReady() {
        guard !seasonChosen, stages.showsEpisodes else { return }
        seasonChosen = true
        season = playbackFocusTarget().season ?? imdb.flatMap { model.progress.latest(forItem: $0)?.season } ?? seasons.first ?? 1
    }

    /// The page has its main action: a movie's button, or a series' episodes (`.task(id:)` of the entry focus).
    private var entryReady: Bool { stages.showsEpisodes || (stages.isSeries == false && stages.moviePlay != .none) }

    /// The entry may still move the focus. Fix round 1 (W3-4): once the invisible target had the focus, only while
    /// the user never moved it away (its removal leaves the focus nil or wherever the system put it). Otherwise only
    /// when nothing has the focus, or the default focus sits on a series' first episode; a movie also from the
    /// description (old rule).
    private var focusIsFree: Bool {
        if quietTargetFocused { return !leftQuietTarget }
        return focus == nil || focus == .pending || (isSeries ? focus == .play : focus == .overview)
    }

    /// Entry focus, exactly once per page: a movie from stage 0 (its button is there at once), a series when its
    /// episodes come. Not again on a return.
    private func entryFocus() async {
        guard !didInitialFocus, entryReady else { return }
        didInitialFocus = true
        try? await Task.sleep(for: .milliseconds(50))
        guard !Task.isCancelled else { return }
        entryFocusAt = Date()
        guard focusIsFree else {
            RemoteLog.info("fokus", "Detail Eintritt: Fokus bleibt (vom Nutzer bewegt)")
            return
        }
        if isSeries, seasons.isEmpty {
            // Cinemeta failed: no episode to go to. The invisible target is gone; the description or the empty
            // state's anchor takes the focus.
            if stage { focus = stageFirstAction } else if !overview.isEmpty { focus = .overview }
            RemoteLog.info("fokus", "Detail Eintritt: keine Folgen")
            return
        }
        if stage { scrollRowToStart() }
        await applyFocus(playbackFocusTarget(), reason: "Eintritt")
        // R1 (M6): Karte kam während des Fokus-Setzens (Ziel war noch „Abspielen“).
        if choice != nil, DetailPage.lateCardTakesFocus(setting: model.profile.player.instantPlay, isSeries: isSeries,
                                                        focusOnPlay: focus == .play,
                                                        sinceEntry: entryFocusAt.map { Date().timeIntervalSince($0) }) {
            focus = .best
            RemoteLog.info("fokus", "Detail Eintritt: Sofort abspielen (Karte während des Fokus-Setzens)")
        }
    }

    /// Usable and complete, each logged once per page (`detail.ready`, `detail.complete`; not when the page was left
    /// before, then the time would include the time spent elsewhere).
    private func noteStages() {
        let art = isSeries ? "serie" : "film"
        if stages.usable, !usableMarked {
            usableMarked = true
            markLoad(.usable)
            if !leftBeforeLoaded, let up = StartTiming.ms(appearedUptime, ProcessInfo.processInfo.systemUptime) {
                RemoteLog.metric(.detailReady, ms: up, fields: ["art": art])
            }
            logKinoHead(layoutSpec)
        }
        if stages.complete, !completeMarked {
            completeMarked = true
            markLoad(.complete)
            if !leftBeforeComplete, let up = StartTiming.ms(appearedUptime, ProcessInfo.processInfo.systemUptime) {
                RemoteLog.metric(.detailComplete, ms: up, fields: ["art": art, "cache": metaFromCache ? "ja" : "nein",
                                                                   "bewertung": ratingsKind])
            }
            logLook()
        }
    }

    /// Movies: the sources at once and in parallel (tech badges; AppModel caches them for the source list). Once
    /// per page.
    private func startTech(_ imdb: String) {
        guard !techStarted, stages.isSeries == false else { return }
        techStarted = true
        let opened = appeared ?? Date()
        let id = imdb
        Task {
            if await showCachedTech(id) { return }
            let list = await model.streams(type: "movie", id: id)
            // Phase 0a.2: parse the sources off the main actor (28.11.: 293/389/672 ms hangs right at
            // "Plaketten nach … (618/972 Quellen)"); the pick reuses the parse instead of a second one.
            let cached = model.cachedStreams(id: id)
            let wantsPick = instantPlayOn
            let (final, rankedList) = await Task.detached(priority: .userInitiated) {
                () -> (DetailQuality?, [RankedStream]?) in
                (cached.flatMap { DetailQuality.from(RankedStream.rank($0)) },
                 wantsPick ? RankedStream.rank(list) : nil)
            }.value
            // Task 3.7: the final state only adds to a row built from an intermediate result (no jump).
            best = best.map { $0.adding(final) } ?? final
            updateChoice(id, list: list, ranked: rankedList)
            if !techBadges.isEmpty { logFirstBadges("Technik") }
            markLoad(.tech, source: "neu, \(list.count) Quellen")
            RemoteLog.info("detail", "Plaketten nach \(Int(Date().timeIntervalSince(opened) * 1000)) ms (\(list.count) Quellen)")
        }
    }

    /// Fokusziel (§3.2): Film „Abspielen“; Serie die nächste ungesehene Folge nach der zuletzt gespielten
    /// (PlayerCore `EpisodeFocus`), auch in der nächsten Staffel. Die erste Folge einer Staffel trägt `.play`.
    private func playbackFocusTarget() -> FocusTarget {
        guard isSeries, imdb != nil else { return FocusTarget(focus: movieMainFocus) }
        guard let v = nextEpisode else { return FocusTarget(focus: stage ? stageFirstAction : .play) }
        // Stage: the main button plays that episode, the focus goes there.
        if stage { return FocusTarget(season: v.season) }
        let first = seasonEpisodes(v.season ?? 1).first?.id
        return FocusTarget(season: v.season, focus: v.id == first ? .play : .episode(v.id), video: v.id)
    }

    /// The next unwatched episode after the one played last (PlayerCore `EpisodeFocus`), also in the next season.
    private var nextEpisode: MetaVideo? { episodePlan.next }

    /// The next episode still to come, once every aired one is seen (or none has aired yet).
    private var nextAir: NextAir? { episodePlan.nextAir }

    /// Stage: with everything watched, the main button starts the series over.
    private var episodePlan: EpisodePlan {
        guard isSeries, let imdb, let videos = meta?.videos else { return EpisodePlan() }
        return planCache.plan(videos: videos, book: model.progress, itemID: imdb, restarts: stage)
    }

    private func isWatched(_ v: MetaVideo, _ imdb: String) -> Bool {
        model.progress.isEpisodeWatched(series: imdb, season: v.season ?? 1, episode: v.episode ?? 0, released: v.released)
    }

    /// Fokus setzen; die Folge liegt evtl. außerhalb des angelegten Bereichs: erst hinscrollen, dann bis zu
    /// viermal nachfassen, bis der Fokus sitzt (Log „fokus“ für den Gerätetest).
    private func applyFocus(_ target: FocusTarget, reason: String) async {
        for attempt in 1...4 {
            if let id = target.video {
                scrollTarget = id
                scrollRequest += 1
                try? await Task.sleep(for: .milliseconds(100))
            }
            guard !Task.isCancelled else { return }
            focus = target.focus
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            if focus == target.focus {
                RemoteLog.info("fokus", "Detail \(reason): \(Self.focusName(target)) (Versuch \(attempt))")
                return
            }
        }
        RemoteLog.info("fokus", "Detail \(reason): \(Self.focusName(target)) nicht gesetzt (jetzt \(focus.map { "\($0)" } ?? "nichts"))")
    }

    private static func focusName(_ t: FocusTarget) -> String {
        guard let s = t.season else { return t.focus == .best ? "Sofort abspielen" : "Abspielen" }
        return "Staffel \(s), \(t.video ?? "erste Folge")"
    }

    /// Wave F-p: TMDB answer in the page (also when the meta is still loading).
    private func applyLocalized(_ l: LocalizedMeta?) {
        extra = l
        certification = l?.certification
        if certification != nil { logFirstBadges("Altersfreigabe") }
        markLoad(.tmdb)
    }

    /// Wave F-p: one arrival time of the page; logs „Ladezeiten …“ once all parts arrived.
    private func markLoad(_ part: DetailLoadTimeline.Part, source: String? = nil) {
        guard let at = appeared else { return }
        if timeline == nil { timeline = DetailLoadTimeline(title: item.name, expectsTech: !isSeries) }
        timeline?.mark(part, ms: Int(Date().timeIntervalSince(at) * 1000), source: source)
        if let line = timeline?.takeLine() { RemoteLog.info("detail", line) }
    }

    /// Wave F-p: tech badges from the source cache: filled by the focus prefetch or by an earlier visit.
    private func cacheSource(_ id: String) -> String {
        StreamPrefetcher.shared.wasPrefetched(id) ? "Cache, vorgeladen" : "Cache"
    }

    /// Einmal je Seite: Zeit vom Erscheinen bis zur ersten sichtbaren Plakette und deren Quelle.
    private func logFirstBadges(_ source: String) {
        guard !badgesLogged else { return }
        badgesLogged = true
        let ms = appeared.map { Int(Date().timeIntervalSince($0) * 1000) } ?? -1
        RemoteLog.info("detail", "erste Plaketten nach \(ms) ms (\(source))")
        if let up = StartTiming.ms(appearedUptime, ProcessInfo.processInfo.systemUptime) {   // Task 1.8
            RemoteLog.metric(.detailBadges, ms: up, fields: ["quelle": source])
        }
    }

    /// Wave F-p: the TMDB text fills in while the meta loads (catalogue entries without a description), so the
    /// block reaches its height and the poster shows early.
    private var overview: String { meta?.description ?? item.description ?? extra?.overview ?? "" }

    /// Meta line, badges, tagline and description (wave F-n: measured for the poster to its left).
    /// Task 5.3: width, alignment and description lines from `detail.layout` / `detail.descriptionLines`, the
    /// ratings in `detail.ratingStyle`.
    @ViewBuilder private func infoBlock(_ spec: DetailLayoutSpec) -> some View {
        let width = CGFloat(spec.infoWidth)
        let centred = spec.alignment == .center
        VStack(alignment: centred ? .center : .leading, spacing: Theme.Space.l) {
            // Welle E-a: FSK steht in der Textzeile („2018 · 97 min · FSK 0 · Genre“), nicht als Plakette.
            TimelineView(.everyMinute) { clock in
                MetaLine(parts: [meta?.releaseInfo ?? item.releaseInfo, meta?.runtime, certification ?? ratings?.certification,
                                 meta?.genres?.prefix(3).joined(separator: ", "), endTime(at: clock.date)])
            }
            DetailBadges(ratings: model.ratingBadges(imdbRating: meta?.imdbRating, mdblist: ratings), tech: techBadges,
                         ratingStyle: DetailLook.ratingStyle(theme.detail.ratingStyle, layout: spec.variant),
                         centred: centred, expectsRatingTiles: !(model.profile.apiKeys["mdblist"] ?? "").isEmpty)
            if let air = nextAir {
                VStack(alignment: centred ? .center : .leading, spacing: 4) {
                    Text(air.line).textRole(.rowTitle)
                    Text(air.episode).textRole(.rowDetail).lineLimit(1)
                }
                .frame(maxWidth: width, alignment: centred ? .center : .leading)
            }
            // Review M3: same width cap as the description, so the poster does not change its line breaks.
            if let t = extra?.tagline {
                Text(t).italic().textRole(.rowDetail)
                    .multilineTextAlignment(centred ? .center : .leading)
                    .frame(maxWidth: width, alignment: centred ? .center : .leading)
            }
            if !overview.isEmpty { overviewButton(spec) }
        }
    }

    /// Short description; a press opens the whole text (`FullTextSheet`).
    private func overviewButton(_ spec: DetailLayoutSpec) -> some View {
        let centred = spec.alignment == .center
        let lines = DetailLook.descriptionLineLimit(theme.detail.descriptionLines, layout: spec.variant)
        return Button { showFullText = true } label: {
            FocusHighlight {
                Text(overview).font(.callout).foregroundStyle(.white).lineLimit(lines)
                    .multilineTextAlignment(centred ? .center : .leading)
            }
        }
        // Not `.plain`: its focus plate is white, like the text.
        .buttonStyle(QuietFocusStyle())
        .focused($focus, equals: .overview)
        .frame(maxWidth: CGFloat(spec.infoWidth), alignment: centred ? .center : .leading)
        // The text lines up with the title and the buttons; the focus plate stands out to the left.
        .padding(.leading, centred ? 0 : -FocusHighlightMetrics.horizontalPadding)
    }

    /// Wave F-n: the page's item with the meta poster as fallback when the catalogue entry has none (the tile
    /// choice addon poster, then this poster, runs in `TilePosterImage`).
    private var posterItem: MetaPreview {
        var p = item
        if imagesSettled, p.poster?.trimmingCharacters(in: .whitespaces).isEmpty ?? true { p.poster = meta?.poster }
        return p
    }

    /// Wave F-n: „Sofort abspielen“ card shown (setting, movies only).
    private var instantPlayOn: Bool {
        DetailPage.showsInstantPlay(setting: model.profile.player.instantPlay, isSeries: isSeries)
    }

    /// Wave F-n: entry and return focus of a movie page (card only with the setting and a pick).
    private var movieMainFocus: Focus {
        DetailPage.mainAction(setting: model.profile.player.instantPlay, isSeries: isSeries, hasPick: choice != nil) == .instantPlay ? .best : .play
    }

    /// Welle E-a: eine Zeile, höchstens 5 (Auflösung, DV/HDR, Atmos, Ton + Kanäle, Remux).
    private var techBadges: [QualityBadge] {
        best.map { QualityBadges.detailRow($0, settings: model.profile.appearance.badges) } ?? []
    }

    /// Task 3.7 (A-A-6): first intermediate result of this page's search: badges right away; the pick of
    /// „Sofort abspielen“ too, if there is one (no „Keine Quelle gefunden“ before the search is through).
    private func applyPartialStreams(_ list: [(addon: String, stream: StreamItem)]) {
        // One ranking at a time: a later, longer list comes again soon.
        guard stages.isSeries == false, best == nil, !partialRanking, let id = imdb else { return }
        partialRanking = true
        Task {
            // Task 3.8: parsed once for the badges and the pick.
            let (ranked, quality) = await Self.ranked(list)
            partialRanking = false
            guard best == nil, let quality else { return }
            showPartial(quality, ranked: ranked, count: list.count, id: id)
        }
    }

    private func showPartial(_ q: DetailQuality, ranked: [RankedStream], count: Int, id: String) {
        best = q
        let ms = appeared.map { Int(Date().timeIntervalSince($0) * 1000) } ?? -1
        RemoteLog.info("detail", "Plaketten aus Zwischenstand nach \(ms) ms (\(count) Quellen)")
        logFirstBadges("Technik, Zwischenstand")
        markLoad(.tech, source: "Zwischenstand, \(count) Quellen")
        if instantPlayOn, choice == nil, let pick = model.bestChoice(ranked: ranked, title: id) {
            RemoteLog.info("play", "Beste Wahl aus Zwischenstand: \(pick.reason.rawValue) · \(pick.addon)")
            choice = pick
        }
    }

    /// Badges and pick from the cached sources, parsed once and off the main actor (hundreds of sources). False when
    /// the cache has nothing to show, the search then has to run.
    @discardableResult
    private func showCachedTech(_ id: String) async -> Bool {
        if best == nil {
            guard let list = model.cachedStreams(id: id) else { return false }
            let (ranked, quality) = await Self.ranked(list)
            guard best == nil else { return true }
            guard let quality else { return false }
            best = quality
            logFirstBadges("Technik aus Cache")
            updateChoice(id, ranked: ranked)
        }
        markLoad(.tech, source: cacheSource(id))
        return true
    }

    private static func ranked(_ list: [(addon: String, stream: StreamItem)]) async -> ([RankedStream], DetailQuality?) {
        await Task.detached(priority: .userInitiated) {
            let ranked = RankedStream.rank(list)
            return (ranked, DetailQuality.from(ranked))
        }.value
    }

    /// Welle G-a: Beste Wahl neu bilden (Film). `list` = eben geholte Quellen; sonst aus dem Quellen-Cache
    /// (ohne Cache bleibt der Stand, bis die Quellen da sind).
    /// Wave F-n: only with the setting „Sofort abspielen anzeigen“ (default off); off drops any earlier pick.
    /// Task 3.8: `ranked` = a list already ranked for the badges (no second parse).
    private func updateChoice(_ id: String, list: [(addon: String, stream: StreamItem)]? = nil, ranked: [RankedStream]? = nil) {
        choiceRun += 1
        guard instantPlayOn else {
            choice = nil
            choiceChecked = false
            return
        }
        if let ranked { return takeChoice(id, from: ranked) }
        guard let list = list ?? model.cachedStreams(id: id) else { return }
        let run = choiceRun
        Task {
            let all = await Self.ranked(list).0
            if run == choiceRun { takeChoice(id, from: all) }
        }
    }

    private func takeChoice(_ id: String, from all: [RankedStream]) {
        let pick = model.bestChoice(ranked: all, title: id)
        if pick?.stream.id != choice?.stream.id || !choiceChecked {
            RemoteLog.info("play", pick.map { "Beste Wahl bereit: \($0.reason.rawValue) · \(BestChoice.detail($0.stream, primaryLanguage: model.sourceRankContext.primaryLanguage)) · \($0.addon)" }
                ?? "Beste Wahl: keine abspielbare Quelle (\(all.count) Quellen)")
        }
        choice = pick
        choiceChecked = true
    }

    /// Welle G-a: Karte „Sofort abspielen“ (bzw. „Weiter mit letzter Quelle“) mit dem, was spielen wird; ein Druck
    /// startet die Quelle über die Quellenliste (Fehlerleiter dort unverändert), ohne Auswahl.
    /// Ohne abspielbare Quelle: „Keine Quelle gefunden – Quellen ansehen“ öffnet die Liste.
    @ViewBuilder
    private func bestChoiceCard(_ imdb: String, resume: Double?) -> some View {
        if !instantPlayOn {
            EmptyView()
        } else if let c = choice {
            let detail = BestChoice.detail(c.stream, primaryLanguage: model.sourceRankContext.primaryLanguage)
            Button {
                markOpenedPlayback()
                var r = model.moviePlayRequest(item, imdb: imdb, meta: meta, resumeLastSource: false)
                r.bestChoice = LastSource(stream: c.stream, addon: c.addon, contentID: imdb)
                RemoteLog.info("play", "Beste Wahl: \(c.reason.rawValue) · \(detail) · \(c.addon) · \(c.stream.name ?? "")")
                navigate(.streams(r))
            } label: {
                VStack(alignment: .leading, spacing: Theme.Space.xs) {
                    ThemeButtonLabel(BestChoice.title(c.reason, resumeText: resume.map(timeText)), symbol: "play.fill")
                    Text(detail).textRoleInRow(.rowDetail).lineLimit(1)
                }
                .frame(maxWidth: 620, alignment: .leading)
            }
            .buttonStyle(ThemeButton(.secondary))
            .focused($focus, equals: .best)
        } else if choiceChecked {
            Button(BestChoice.noSourceText) {
                markOpenedPlayback()
                RemoteLog.info("play", "Beste Wahl: keine Quelle → Quellenliste")
                navigate(.streams(model.moviePlayRequest(item, imdb: imdb, meta: meta, resumeLastSource: false)))
            }
            .buttonStyle(ThemeButton(.secondary))
        }
    }

    /// Task 5.3: a secondary button with an SF Symbol (no Unicode sign).
    @ViewBuilder private func trailerButton(_ key: String) -> some View {
        let button = Button {
            // Doppeldruck: laufende Auflösung behalten, sonst ginge der Abbruch-Griff verloren.
            guard !trailerLoading else { return }
            trailerTask = Task { await playTrailer(key) }
        } label: {
            ThemeButtonLabel(trailerLoading ? "Trailer wird geladen …" : "Trailer", symbol: ActionSymbol.trailer)
        }
        .focused($focus, equals: .trailer)
        if stage {
            button.buttonStyle(StageButtonStyle(kind: .tall))
        } else {
            button.buttonStyle(ThemeButton(.secondary))
        }
    }

    /// Trailer im eigenen Player: zuerst trailerio.cc (direkte Datei in Profilsprache), sonst YouTube-Adresse über Innertube;
    /// kein Wechsel in die YouTube-App.
    private func playTrailer(_ key: String, useTrailerio: Bool = true) async {
        guard !trailerLoading else { return }
        trailerLoading = true
        trailerNote = nil
        if useTrailerio, let imdb {
            let lang = model.profile.language.rawValue
            let list = await TrailerioClient().trailers(imdb: imdb, series: isSeries, language: lang, log: { line in
                Task { @MainActor in RemoteLog.info("trailer", "trailerio \(imdb) (\(lang)): \(line)") }
            })
            if Task.isCancelled { trailerLoading = false; RemoteLog.info("trailer", "\(imdb): abgebrochen"); return }
            // Profilsprache zuerst: erkennbar fremdsprachige Trailerio-Treffer hinter dem YouTube-Trailer in Profilsprache.
            if let pick = TrailerioClient.choose(list, profileLanguage: lang, youtubeKey: extra?.trailerYouTube,
                                                 youtubeLanguage: extra?.trailerYouTubeLanguage) {
                trailerLoading = false
                RemoteLog.info("trailer", "\(imdb) → trailerio · \(pick.provider) · \(pick.languageHint ?? "?") · \(pick.isHLS ? "HLS" : "MP4")")
                trailer = TrailerPlay(key: key, stream: pick.stream)
                return
            } else if !list.isEmpty {
                RemoteLog.info("trailer", "\(imdb): trailerio ohne Treffer in \(lang) → YouTube (\(extra?.trailerYouTubeLanguage ?? "?"))")
            }
        }
        RemoteLog.info("trailer", "\(key) wird aufgelöst")
        let s = await YouTubeResolver().resolve(videoID: key, log: { line in
            Task { @MainActor in RemoteLog.info("trailer", line) }
        })
        trailerLoading = false
        if Task.isCancelled { RemoteLog.info("trailer", "\(key): abgebrochen"); return }
        guard let s else {
            trailerNote = "Trailer nicht verfügbar"
            RemoteLog.info("trailer", "\(key): keine abspielbare Adresse")
            return
        }
        RemoteLog.info("trailer", "\(key) → \(s.client) · \(s.isHLS ? "HLS" : "MP4 \(s.height ?? 0)p")")
        trailer = TrailerPlay(key: key, stream: s)
    }

    private func translateSeason() async {
        guard isSeries, let imdb, meta != nil else { return }
        let s = season
        let eps = await model.localizedSeason(imdb: imdb, season: s)
        if !eps.isEmpty {
            translated[s] = eps
            meta = meta?.applying(season: s, episodes: eps)
        }
    }

    /// Eintrag mit IMDb-ID, damit Weiterschauen direkt Cinemeta/Streams nutzen kann.
    private func progressItem(_ imdb: String) -> MetaPreview { model.progressItem(item, imdb: imdb, meta: meta) }

    private var seasons: [Int] {
        Array(Set((meta?.videos ?? []).compactMap(\.season).filter { $0 > 0 })).sorted()
    }

    /// The episodes of season `s` in order.
    private func seasonEpisodes(_ s: Int) -> [MetaVideo] {
        (meta?.videos ?? []).filter { $0.season == s }.sorted { ($0.episode ?? 0) < ($1.episode ?? 0) }
    }

    private var episodesAsRow: Bool { model.profile.detailExtras.episodes == .reihe }

    @ViewBuilder private func episodes(_ imdb: String) -> some View {
        if seasons.isEmpty {
            // An addon failure counts too: Cinemeta may just not know the series.
            let failed = retryingEpisodes || stages.episodeGap == .failed
                || stages.episodeGap == .empty && model.addonMetaFailed(type: metaType, imdb: imdb)
            VStack(alignment: .leading, spacing: Theme.Space.m) {
                Text(retryingEpisodes || stages.episodeGap == .loading ? "Folgen werden geladen …"
                     : failed ? "Die Folgen konnten nicht geladen werden." : "Keine Folgen gefunden.").textRole(.rowDetail)
                if failed { retryButton }
            }
            .onReceive(NetworkReturn.shared.$generation.dropFirst()) { _ in if failed { retryEpisodes() } }
            .padding(.top, stage ? 40 : 0)   // clears the name under the focused round button
            if !failed, !stage, overview.isEmpty && extra?.trailerYouTube == nil { FocusAnchor(kind: .back) }   // N6
        } else if stage {
            stageEpisodes(imdb)
        } else {
            seasonBar
            let eps = seasonEpisodes(season)
            if episodesAsRow {
                episodeRow(eps, imdb: imdb)
            } else {
                episodeList(eps, imdb: imdb)
            }
        }
    }

    /// Stays while the retry runs, so the focus has its place.
    @ViewBuilder private var retryButton: some View {
        let button = Button { retryEpisodes() } label: { ThemeButtonLabel("Erneut versuchen", symbol: "arrow.clockwise") }
            .focused($focus, equals: .retry)
        if stage { button.buttonStyle(StageButtonStyle(kind: .tall)) } else { button.buttonStyle(ThemeButton(.secondary)) }
    }

    private var seasonBar: some View {
        // Fokus-Anheben (tileScale) plus Schatten (Radius + Versatz ≈ 25 pt) passt in Space.l; nichts wird abgeschnitten.
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.m) {
                ForEach(seasons, id: \.self) { s in
                    Button { season = s } label: {
                        // Gewählte Staffel: Haken, erbt die Vordergrundfarbe und bleibt so auch im Fokus sichtbar.
                        ThemeButtonLabel("Staffel \(s)", symbol: s == season ? "checkmark" : nil)
                    }
                    .buttonStyle(ThemeButton(.secondary, selected: s == season))
                    .accessibilityAddTraits(s == season ? .isSelected : [])
                    .hiddenOutsideRow()
                }
            }
            .padding(.vertical, Theme.Space.l)
        }
        .scrollClipDisabled()
        .focusRow()
    }

    /// Task 5.3 (`episodes = liste`): today's list.
    private func episodeList(_ eps: [MetaVideo], imdb: String) -> some View {
        LazyVStack(alignment: .leading, spacing: Theme.Space.m) {
            ForEach(eps) { v in
                episodeButton(v, imdb: imdb, isFirst: v.id == eps.first?.id) { EpisodeListLabel(data: $0) }
            }
        }
        .buttonStyle(ThemeRowButtonStyle(maxWidth: .infinity))
    }

    /// Task 5.3 (`episodes = reihe`, default): a horizontal row of 16:9 cards; entry and a season change scroll it
    /// to the first unwatched episode (`DetailLook.episodeRowStart`).
    private func episodeRow(_ eps: [MetaVideo], imdb: String) -> some View {
        WholeCardRow(alignment: .top, gap: Theme.Space.l, padding: Theme.Focus.tileRowPadding) {
            ForEach(eps) { v in
                episodeButton(v, imdb: imdb, isFirst: v.id == eps.first?.id) { EpisodeCardLabel(data: $0) }
                    .wholeCard()
            }
        }
        .buttonStyle(ThemeTileButtonStyle())
    }

    /// One episode: opens its source list; the first episode of a season carries `.play` (entry focus).
    private func episodeButton<L: View>(_ v: MetaVideo, imdb: String, isFirst: Bool,
                                        @ViewBuilder label: @escaping (EpisodeLabelData) -> L) -> some View {
        let data = episodeData(v, imdb: imdb)
        return Button { openEpisode(v, imdb: imdb) } label: { label(data) }
            .modifier(episodeMenu(v, data, imdb: imdb))
            .focused($focus, equals: isFirst && !stage ? .play : .episode(v.id))
            .id(v.id)
    }

    private func episodeMenu(_ v: MetaVideo, _ data: EpisodeLabelData, imdb: String) -> EpisodeMenu {
        let s = v.season ?? season
        return EpisodeMenu(data: data, season: s, offersUpTo: episodePlan.offersUpTo(EpisodeRef(season: s, episode: data.number)),
                           mark: { markEpisode(v, $0, imdb: imdb) }, show: { episodeText = $0 })
    }

    private func markEpisode(_ v: MetaVideo, _ action: EpisodeMenuAction, imdb: String) {
        let videos = meta?.videos ?? [], ref = EpisodeRef(season: v.season ?? season, episode: v.episode ?? 0)
        let released = Dictionary(videos.map { (EpisodeRef(season: $0.season ?? 0, episode: $0.episode ?? 0), $0.released) }) { a, _ in a }
        let refs = action == .watchedUpTo ? EpisodeMarks.upTo(ref, in: EpisodeRef.list(from: videos)) { r in
            model.progress.isEpisodeWatched(series: imdb, season: r.season, episode: r.episode,
                                            released: released[EpisodeRef(season: r.season, episode: r.episode)] ?? nil)
        } : [ref]
        let item = progressItem(imdb), meta = meta
        Task { await model.markEpisodes(refs, watched: action != .unwatched, item: item, meta: meta) }
    }

    private func openEpisode(_ v: MetaVideo, imdb: String, resumeLastSource: Bool = false) {
        let e = v.episode ?? 0
        let season = v.season ?? season
        markOpenedPlayback()
        let list = EpisodeRef.list(from: meta?.videos ?? [], includeSpecials: EpisodeRef.includesSpecials(playingSeason: season))
        navigate(.streams(PlayRequest(type: "series", id: "\(imdb):\(season):\(e)", title: EpisodeTitle.text(name: item.name, season: season, episode: e),
                                      item: progressItem(imdb), season: season, episode: e, episodes: list,
                                      resumeLastSource: resumeLastSource)))
    }

    private func episodeData(_ v: MetaVideo, imdb: String) -> EpisodeLabelData {
        let key = "\(imdb):\(v.season ?? season):\(v.episode ?? 0)"
        let watched = isWatched(v, imdb)
        let entry = model.progress.entries[key]
        let started = !watched && (entry?.position ?? 0) >= 60
        return EpisodeLabelData(number: v.episode ?? 0, title: v.name ?? v.title ?? "Folge", overview: v.overview,
                                thumbnail: v.thumbnail, watched: watched, progress: started ? entry?.fraction : nil,
                                spoiler: model.profile.sources.blurUnwatchedStills && !watched)
    }

    /// Task 5.3: on a season change the row scrolls to the season's first unwatched episode (the focus stays on
    /// the season button; entry and return set their own target through `applyFocus`).
    private func scrollRowToStart() {
        if skipRowStart {
            skipRowStart = false
            return
        }
        guard isSeries, episodesAsRow, let imdb else { return }
        let s = season
        let eps = seasonEpisodes(s)
        let refs = eps.compactMap { v in v.episode.map { EpisodeRef(season: s, episode: $0) } }
        guard let start = DetailLook.episodeRowStart(refs, isWatched: { r in eps.first { $0.episode == r.episode }.map { isWatched($0, imdb) } ?? false }),
              let v = eps.first(where: { $0.episode == start.episode }) else { return }
        scrollTarget = v.id
        scrollRequest += 1
        RemoteLog.info("detail", "Folgenreihe Staffel \(s): Start bei Folge \(start.episode)")
    }

    // MARK: Task 5.3 layout

    /// The measures of `detail.layout` (PlayerCore `DetailLook.layout`).
    private var layoutSpec: DetailLayoutSpec {
        DetailLook.layout(theme.detail.layout, contentLeading: Double(contentLeading))
    }

    private var contentLeading: CGFloat { LookMetrics.contentLeading(model.profile.themeLook.global.navigation) }

    /// What the head shows: title logo or text, and whether the poster stands next to the info block.
    /// Review W1/W4: with `titleArt = logo` the poster waits for the meta (no poster → logo jump), and a logo that
    /// fails brings poster and text title back.
    /// W3 (DET-03): `metaKnown` = the head's images are settled (`DetailStages.imagesSettled`); until then the
    /// logo slot shows the title as text and no image from an early, partial merge.
    private var titleArt: DetailTitleArt {
        let logo = imagesSettled ? meta?.logo : nil
        return DetailLook.titleArt(model.profile.detailExtras.titleArt, logo: logo, metaKnown: imagesSettled,
                                   logoFailed: logo != nil && logo == failedLogo)
    }

    /// W3: the head's images may be drawn (Cinemeta and TMDB settled; with preferred addon images, the addon too).
    private var imagesSettled: Bool {
        stages.imagesSettled(preferAddonImages: model.profile.appearance.titles.addonImages,
                             hasAddon: MetaImageChoice.metadataAddon(in: model.profile.addons, type: metaType,
                                                                     id: imdb ?? item.id) != nil)
    }

    /// Kino: the head fills the first screen and its info sits at the bottom (movies). A series keeps room for the
    /// season bar so the episodes (entry focus) peek in below.
    /// Review W3: from the measured scroll area (safe area, tab bar), not from the screen height.
    private var kinoHeadHeight: CGFloat? {
        DetailLook.kinoHeadHeight(area: Double(scrollAreaHeight), topPadding: Double(Theme.Space.edgeVertical),
                                  bottomInset: layoutSpec.bottomInset, series: isSeries).map { CGFloat($0) }
    }

    /// One line per page with the measured kino head (device check of W3).
    private func logKinoHead(_ spec: DetailLayoutSpec) {
        guard spec.anchorsBottom, !kinoLogged, stages.usable, scrollAreaHeight > 0 else { return }
        kinoLogged = true
        let head = kinoHeadHeight.map { "\(Int($0))" } ?? "–"
        RemoteLog.info("detail", "Kino-Kopf: Fläche \(Int(scrollAreaHeight)) pt, Kopf \(head) pt, Serie \(isSeries ? "ja" : "nein")")
    }

    /// Title, poster with info block, and the main actions.
    @ViewBuilder private func head(_ spec: DetailLayoutSpec) -> some View {
        let centred = spec.alignment == .center
        let art = titleArt
        VStack(alignment: centred ? .center : .leading, spacing: Theme.Space.l) {
            titleView(art, spec: spec)
                .animation(theme.motion.gated(.easeOut(duration: 0.25)), value: art)
            // Wave F-n: the title's poster left of the info block, exactly as tall as it (PlayerCore `DetailPage`).
            HStack(alignment: .top, spacing: CGFloat(DetailPage.posterGap)) {
                if art.showsPoster, let size = DetailPage.posterSize(blockHeight: Double(infoHeight), bottomInset: overview.isEmpty ? 0 : Double(FocusHighlightMetrics.verticalPadding)) {
                    DetailPoster(item: posterItem)
                        .frame(width: CGFloat(size.width), height: CGFloat(size.height))
                        .transition(.opacity)
                        .onAppear { markLoad(.poster) }
                }
                infoBlock(spec)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { h in
                        guard DetailPage.shouldUpdate(measured: Double(h), stored: Double(infoHeight)) else { return }
                        // Review M2: animated, so the poster fades in and resizes smoothly.
                        withAnimation(theme.motion.gated(.easeOut(duration: 0.2))) { infoHeight = h }
                    }
            }
            actions
        }
        .frame(maxWidth: .infinity, minHeight: headMinHeight(spec), alignment: headAlignment(spec))
        .padding(.leading, CGFloat(spec.leadingInset))
        .padding(.trailing, CGFloat(spec.trailingInset))
    }

    private func headMinHeight(_ spec: DetailLayoutSpec) -> CGFloat? {
        spec.anchorsBottom ? kinoHeadHeight : nil
    }

    private func headAlignment(_ spec: DetailLayoutSpec) -> Alignment {
        if spec.alignment == .center { return spec.anchorsBottom ? .bottom : .top }
        return spec.anchorsBottom ? .bottomLeading : .topLeading
    }

    @ViewBuilder private func titleView(_ art: DetailTitleArt, spec: DetailLayoutSpec) -> some View {
        let centred = spec.alignment == .center
        // Without the poster the logo takes its room (`titleArt = logo`).
        let height: CGFloat = art.showsPoster ? 200 : 260
        let width = min(CGFloat(700), CGFloat(spec.infoWidth))
        if let logo = art.logo {
            RemoteImage(url: logo, maxPixels: 1400, fit: true,
                        onFailure: { url in
                            failedLogo = url
                            RemoteLog.info("detail", "Titel-Logo nicht geladen: Poster und Titeltext")
                        })
                .frame(maxWidth: width, maxHeight: height, alignment: centred ? .center : .leading)
                .frame(height: art.reservesLogoSlot ? height : nil, alignment: centred ? .bottom : .bottomLeading)
                .accessibilityLabel(item.name)
                .transition(.opacity)
        } else if art.reservesLogoSlot, art.textInSlot {
            // W3 (DET-03): images not settled: the title as text at the bottom of the kept logo slot; the logo
            // replaces it with a fade, the info block below does not move.
            Text(item.name).textRole(.display).accessibilityAddTraits(.isHeader)
                .lineLimit(2)
                .multilineTextAlignment(centred ? .center : .leading)
                .frame(maxWidth: width, alignment: centred ? .center : .leading)
                .frame(height: height, alignment: centred ? .bottom : .bottomLeading)
                .transition(.opacity)
        } else if art.reservesLogoSlot {
            // Review W4: meta still loading: keep the logo's room so the info block does not move when it comes.
            Color.clear.frame(width: width, height: height)
        } else {
            Text(item.name).textRole(.display).accessibilityAddTraits(.isHeader)
                .multilineTextAlignment(centred ? .center : .leading)
        }
    }

    /// The movie buttons (from the first frame, W3-3), the series trailer button, and the invisible focus target
    /// while a series waits for its episodes (W3-4).
    @ViewBuilder private var actions: some View {
        if stages.id == .missing {
            Text(idMiss.pageText).textRole(.rowDetail)
            if overview.isEmpty { FocusAnchor(kind: .back) }   // N6
        } else if isSeries {
            if stages.showsExtras, let k = extra?.trailerYouTube { trailerButton(k) }
        } else if stages.moviePlay != .none {
            movieButtons(imdb)
        }
        if stages.needsQuietTarget {
            Color.clear.frame(height: 1).quietFocusTarget().focused($focus, equals: .pending)
        }
    }

    /// W3-3: a press before the IMDb ID is kept (the button looks normal and stays focusable, never `.disabled`)
    /// and carried out when the ID comes (`load`).
    private func pressPlay() {
        if let id = imdb {
            playMovie(id)
        } else if stages.moviePlay == .waitingForID, pendingPlay == nil {
            pendingPlay = PendingPlay(pressedAt: Date())
            RemoteLog.info("detail", "Abspielen vor der ID gedrückt")
        }
    }

    private func dropPendingPlay(_ reason: PendingPlay.Drop) {
        guard pendingPlay != nil else { return }
        pendingPlay = nil
        RemoteLog.info("detail", reason.logLine)
    }

    private func playMovie(_ id: String) {
        let resume = model.progress.resumePosition(for: id)
        markOpenedPlayback()
        navigate(.streams(model.moviePlayRequest(item, imdb: id, meta: meta, resumeLastSource: resume != nil)))
    }

    /// Build 8: „Abspielen“ looks exactly like the trailer button (secondary style); the user asked for one look.
    /// W3-3: `imdb` nil while a `tmdb:` tile's ID is looked up.
    private func movieButtons(_ imdb: String?) -> some View {
        let resume = imdb.flatMap { model.progress.resumePosition(for: $0) }
        let title = resume.map { "Fortsetzen ab \(timeText($0))" } ?? "Abspielen"
        return HStack(spacing: Theme.Space.l) {
            if let imdb { bestChoiceCard(imdb, resume: resume) }
            Button {
                pressPlay()
            } label: {
                ThemeButtonLabel(title, symbol: "play.fill")
            }
            .buttonStyle(ThemeButton(.secondary))
            .focused($focus, equals: .play)
            if let k = extra?.trailerYouTube { trailerButton(k) }
        }
    }

    // MARK: „Stille Bühne“

    /// The stage head replaces the layout „links“ with „Titel oben: Logo“; the other choices keep their own head.
    private var stage: Bool {
        theme.stage && theme.detail.layout == .links && model.profile.detailExtras.titleArt == .logo
    }

    /// Fills the screen down to the button row (bottom edge at 840), so the parts keep their place while they load.
    private var stageHeadHeight: CGFloat { max(520, 840 - scrollAreaTop - Theme.Space.edgeVertical) }

    private var stageHead: some View {
        let next = nextEpisode
        let started = next.flatMap { v in imdb.flatMap { model.progress.latest(forItem: $0) }.map { _ in v } }
        let short = headEpisode.flatMap { id in meta?.videos?.first { $0.id == id } }
        return VStack(alignment: .leading, spacing: 0) {
            Group {
                stageTitle(CGSize(width: 680, height: 170))
                stageInfo(started).padding(.top, 32)
            }
            .opacity(short == nil ? 1 : 0)
            HStack(alignment: .top, spacing: StageMetrics.gap) { stageActions(next, started: started != nil) }
                .padding(.top, 40)
                .focusSection()
                // Down from the menu bar: the main button, not the round one that lies below the tab.
                .defaultFocus($focus, isSeries && next == nil ? stageFirstAction : .play, priority: .userInitiated)
                // Not fully clear: the focus engine skips a transparent button.
                .opacity(short == nil ? 1 : WholeCards.hidden)
        }
        .frame(maxWidth: .infinity, minHeight: stageHeadHeight, alignment: .bottomLeading)
        .overlay(alignment: .bottomLeading) {
            if let short { stageShortHead(short).transition(.opacity) }
        }
        .animation(theme.motion.gated(.easeInOut(duration: 0.25)), value: short?.id)
        .id("stage.head")
        .padding(.leading, contentLeading)
        .padding(.trailing, Theme.Space.edge)
    }

    @ViewBuilder private func stageTitle(_ field: CGSize) -> some View {
        let logo = imagesSettled ? meta?.logo : nil
        Group {
            if let logo, logo != failedLogo {
                StageLogo(url: logo, field: field) { failedLogo = $0 }.accessibilityLabel(item.name)
            } else {
                Text(item.name).textRole(.display).lineLimit(2).minimumScaleFactor(0.5)
                    .frame(width: field.width, height: field.height, alignment: .bottomLeading)
            }
        }
        .accessibilityAddTraits(.isHeader)
    }

    /// Meta line and badges, then the description; a started series shows where it goes on instead.
    @ViewBuilder private func stageInfo(_ next: MetaVideo?) -> some View {
        let width = CGFloat(layoutSpec.infoWidth)
        let badges = DetailBadges(ratings: model.ratingBadges(imdbRating: meta?.imdbRating, mdblist: ratings), tech: techBadges,
                                  ratingStyle: theme.detail.ratingStyle,
                                  expectsRatingTiles: !(model.profile.apiKeys["mdblist"] ?? "").isEmpty)
        VStack(alignment: .leading, spacing: 16) {
            TimelineView(.everyMinute) { clock in
                MetaLine(parts: [meta?.releaseInfo ?? item.releaseInfo, HeroInfo.runtimeText(meta?.runtime),
                                 certification ?? ratings?.certification, meta?.genres?.prefix(2).joined(separator: ", "),
                                 endTime(at: clock.date)], strong: true)
            }
            badges
            if let air = nextAir {
                // Everything aired is seen: the date stands where the next episode would.
                Text(air.line).font(theme.type.stage(34, .semibold)).lineLimit(1).frame(maxWidth: width, alignment: .leading)
                Text(air.episode).font(theme.type.stage(29, .regular)).lineLimit(1).frame(maxWidth: width, alignment: .leading)
                if !overview.isEmpty { stageText(overview, lines: 2, width: width) }
            } else if let next, let imdb {
                let data = episodeData(next, imdb: imdb)
                Text("S\(next.season ?? 1) F\(data.number) · \(data.title)").font(theme.type.stage(34, .semibold)).lineLimit(1)
                    .frame(maxWidth: width, alignment: .leading)
                stageText(data.overview ?? overview, lines: 2, width: width)
            } else {
                // Room for text only while it may still come; a film has room for four lines.
                if !overview.isEmpty {
                    Text(overview).font(theme.type.stage(29, .regular)).lineLimit(4).frame(maxWidth: width, alignment: .leading)
                } else if !stages.complete {
                    stageText("", lines: 2, width: width)
                }
            }
            if let p = stageProgress(next) {
                HStack(spacing: Theme.Space.m) {
                    StageBar(fraction: p.fraction).frame(width: 300)
                    if let rest = p.rest { Text(rest).font(theme.type.stage(29, .regular)).monospacedDigit() }
                }
            }
        }
        .foregroundStyle(.white)
    }

    private func stageText(_ text: String, lines: Int, width: CGFloat) -> some View {
        Text(text).font(theme.type.stage(29, .regular)).lineLimit(lines, reservesSpace: true)
            .frame(maxWidth: width, alignment: .leading)
    }

    /// „Endet um 22:41“ for a film that would start (or go on) now; not for a series.
    private func endTime(at now: Date) -> String? {
        guard stages.isSeries == false, stages.moviePlay != .none else { return nil }
        let rest = imdb.flatMap { id in
            model.progress.isWatched(id) ? nil : model.progress.entries[id].flatMap { $0.position >= 60 ? $0.duration - $0.position : nil }
        }
        return MediaLabels.endTime(runtime: meta?.runtime, remaining: rest, now: now)
    }

    private func stageProgress(_ next: MetaVideo?) -> (fraction: Double, rest: String?)? {
        guard let imdb else { return nil }
        let key = next.map { "\(imdb):\($0.season ?? 1):\($0.episode ?? 0)" } ?? imdb
        guard !isSeries || next != nil, !model.progress.isWatched(key), let e = model.progress.entries[key],
              e.position >= 60 else { return nil }
        return (e.fraction, StagePage.remaining(e.duration - e.position))
    }

    /// Main capsule, watchlist, trailer, watched (films) and „Mehr“.
    @ViewBuilder private func stageActions(_ next: MetaVideo?, started: Bool) -> some View {
        if stages.id == .missing {
            Text(idMiss.pageText).textRole(.rowDetail)
            FocusAnchor(kind: .back)
        } else if isSeries, next == nil {
            // No episode to play (none listed, or only announced ones): everything else stays.
            if stages.showsEpisodes {
                if stages.showsExtras, let k = extra?.trailerYouTube { trailerButton(k) }
                StageWatchlistButton(item: item).focused($focus, equals: .watchlist)
                stageMore(nil)
            } else {
                Color.clear.frame(width: 1, height: StageMetrics.height)
            }
        } else if isSeries || stages.moviePlay != .none {
            let resume = isSeries ? nil : imdb.flatMap { model.progress.resumePosition(for: $0) }
            if !isSeries, let imdb { bestChoiceCard(imdb, resume: resume) }
            Button {
                if let next, let imdb {
                    openEpisode(next, imdb: imdb, resumeLastSource: started && !isWatched(next, imdb))
                } else { pressPlay() }
            } label: {
                StageLabel(next.map { v in StagePage.seriesLabel(season: v.season ?? 1, episode: v.episode ?? 0, started: started,
                                                                 watched: imdb.map { isWatched(v, $0) } ?? false) }
                           ?? (resume == nil ? "Abspielen" : "Weiter"), symbol: "play.fill")
            }
            .buttonStyle(StageButtonStyle(kind: .main))
            .focused($focus, equals: .play)
            StageWatchlistButton(item: item).focused($focus, equals: .watchlist)
            if stages.showsExtras, let k = extra?.trailerYouTube { trailerButton(k) }
            if !isSeries { StageSeenButton(item: item).focused($focus, equals: .seen) }
            stageMore(next)
        }
        if stages.needsQuietTarget {
            Color.clear.frame(width: 1, height: 1).quietFocusTarget().focused($focus, equals: .pending)
        }
    }

    /// The first button of a series without an episode to play.
    private var stageFirstAction: Focus {
        if stages.showsExtras, extra?.trailerYouTube != nil { return .trailer }
        let menu = model.tileMenu(for: item, inContinueRow: false)
        return menu.contains(.watchlistAdd) || menu.contains(.watchlistRemove) ? .watchlist : .more
    }

    private func stageMore(_ next: MetaVideo?) -> some View {
        Menu {
            if let imdb, !isSeries || next != nil {
                Button {
                    if let next { openEpisode(next, imdb: imdb) } else {
                        markOpenedPlayback()
                        navigate(.streams(model.moviePlayRequest(item, imdb: imdb, meta: meta, resumeLastSource: false)))
                    }
                } label: { Label("Quelle wählen", systemImage: ActionSymbol.otherSource) }
            }
            if !overview.isEmpty {
                Button { showFullText = true } label: { Label("Ganze Beschreibung", systemImage: "text.alignleft") }
            }
            if isSeries {
                let seen = model.tileMenu(for: item, inContinueRow: false).contains(.markUnwatched)
                Button { Task { await model.perform(seen ? .markUnwatched : .markWatched, on: item) } } label: {
                    Label(seen ? "Ganze Serie als ungesehen markieren" : "Ganze Serie als gesehen markieren",
                          systemImage: seen ? ActionSymbol.markUnwatched : ActionSymbol.seriesSeen(false))
                }
            }
        } label: {
            Label("Mehr", systemImage: ActionSymbol.more)
        }
        .menuStyle(.button)
        .buttonStyle(StageButtonStyle(kind: .circle, name: "Mehr"))
        .accessibilityLabel("Mehr")
        .focused($focus, equals: .more)
    }

    /// While the focus is in the episodes: small logo and what the focused episode is about.
    private func stageShortHead(_ v: MetaVideo) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            stageTitle(CGSize(width: 360, height: 80))
            Text("S\(v.season ?? 1) F\(v.episode ?? 0) · \(v.name ?? v.title ?? "Folge")")
                .font(theme.type.stage(34, .semibold)).lineLimit(1).padding(.top, 24)
            stageText(v.overview ?? "", lines: 2, width: CGFloat(layoutSpec.infoWidth)).padding(.top, 10)
        }
        .foregroundStyle(.white)
        .accessibilityHidden(true)
    }

    private func stageEpisodes(_ imdb: String) -> some View {
        let eps = seasonEpisodes(season)
        let seen = eps.filter { isWatched($0, imdb) }.count
        return VStack(alignment: .leading, spacing: 0) {
            ScrollView(.horizontal) {
                HStack(spacing: StageMetrics.capsuleGap) {
                    if StagePage.seasonsAsMenu(seasons.count) {
                        seasonMenu(imdb)
                    } else {
                        ForEach(seasons, id: \.self) { s in
                            let state = seasonProgress(s, imdb)
                            Button { season = s } label: { SeasonChipLabel(title: "Staffel \(s)", progress: state.progress) }
                                .buttonStyle(StageTabStyle(selected: s == season))
                                .accessibilityLabel(["Staffel \(s)", state.text].compactMap { $0 }.joined(separator: ", "))
                                .focused($focus, equals: .season(s))
                                .accessibilityAddTraits(s == season ? .isSelected : [])
                                .hiddenOutsideRow()
                        }
                    }
                    // A soft shade without an edge: readable on any picture, and no button.
                    Text("\(seen) von \(eps.count) gesehen").font(theme.type.stage(29, .regular)).monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 4)
                        .background(Theme.Stage.caption.color.opacity(0.65), in: Capsule())
                        .hiddenOutsideRow()
                }
                .padding(.top, 22).padding(.bottom, 4)
            }
            .scrollClipDisabled()
            .focusRow()
            .defaultFocus($focus, .season(StagePage.seasonsAsMenu(seasons.count) ? 0 : season), priority: .userInitiated)
            .id("stage.seasons")
            if episodesAsRow {
                ScrollViewReader { row in
                    WholeCardRow(alignment: .top, gap: CardLayout.stageGap, padding: 36, lift: CardLayout.stageGap) {
                        ForEach(eps) { v in
                            let data = episodeData(v, imdb: imdb)
                            VStack(alignment: .leading, spacing: 16) {
                                Button { openEpisode(v, imdb: imdb) } label: { StageEpisodeStill(data: data) }
                                    .modifier(CardButtonStyleModifier())
                                    .focused($focus, equals: .episode(v.id))
                                    .accessibilityLabel(data.heading)
                                    .accessibilityValue(data.watched ? "Gesehen" : "")
                                    .modifier(episodeMenu(v, data, imdb: imdb))
                                StageEpisodeCaption(title: data.heading, detail: [v.runtime, v.released.map(ISODate.germanDay)],
                                                    lowered: focus == .episode(v.id))
                            }
                            .frame(width: StageMetrics.episode.width, alignment: .leading)
                            .wholeCard()
                            .id(v.id)
                        }
                    }
                    // Four whole pictures: the row ends at the safe area, like the home rows.
                    .padding(.trailing, -Theme.Space.edge)
                    // Down from the buttons: the episode that comes next; back into the row: the one left.
                    .defaultFocus($focus, rowEntry(eps), priority: .userInitiated)
                    .onChange(of: scrollRequest, initial: true) {
                        if let id = scrollTarget { row.scrollTo(id, anchor: .leading) }
                    }
                }
            } else {
                episodeList(eps, imdb: imdb).padding(.top, Theme.Space.l)
            }
        }
    }

    /// Many seasons: one button with the chosen season, its menu lists all. Focus value `.season(0)`.
    private func seasonMenu(_ imdb: String) -> some View {
        Menu {
            Picker("Staffel", selection: $season) {
                ForEach(seasons, id: \.self) { s in
                    Text(["Staffel \(s)", seasonProgress(s, imdb).text].compactMap { $0 }.joined(separator: " · ")).tag(s)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 12) {
                SeasonChipLabel(title: "Staffel \(season)", progress: seasonProgress(season, imdb).progress)
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .menuStyle(.button)
        .buttonStyle(StageTabStyle(selected: true))
        .accessibilityLabel("Staffel \(season), Staffel wählen")
        .focused($focus, equals: .season(0))
    }

    /// How far a season is watched: its chip, and the words for VoiceOver and the menu.
    private func seasonProgress(_ s: Int, _ imdb: String) -> (progress: SeasonProgress, text: String?) {
        let parts = seasonEpisodes(s).map { v in
            isWatched(v, imdb) ? 1 : min(0.99, episodeData(v, imdb: imdb).progress ?? 0)
        }
        let p = SeasonProgress(parts)
        return (p, p.text(seen: parts.filter { $0 >= 1 }.count, of: parts.count))
    }

    private func rowEntry(_ eps: [MetaVideo]) -> Focus? {
        let id = [headEpisode, nextEpisode?.id].compactMap { $0 }.first { id in eps.contains { $0.id == id } }
        return (id ?? eps.first?.id).map { .episode($0) }
    }

    /// Into the episodes: the short head, and the season line moves up so the row stands whole on screen. Back on the
    /// buttons: the page's top again, with the menu bar.
    private func followFocus(_ f: Focus?, from old: Focus?, _ proxy: ScrollViewProxy) {
        let slide = theme.motion.gated(.easeInOut(duration: 0.3))
        switch f {
        case .episode(let id):
            headEpisode = id
            if case .episode = old { return }   // along the row: the page stands
            showSeasons(proxy, slide)
        case .season where headEpisode != nil:
            showSeasons(proxy, slide)
        case .play, .best, .trailer, .watchlist, .seen, .more:
            headEpisode = nil
            DispatchQueue.main.async { withAnimation(slide) { proxy.scrollTo("stage.head", anchor: .bottom) } }
        default: break
        }
    }

    private func showSeasons(_ proxy: ScrollViewProxy, _ slide: Animation?) {
        guard scrollAreaHeight > 0 else { return }
        DispatchQueue.main.async {
            withAnimation(slide) {
                proxy.scrollTo("stage.seasons", anchor: UnitPoint(x: 0, y: Self.seasonsTop / scrollAreaHeight))
            }
        }
    }

    /// Season line below the top of the scroll area while the focus is in the episodes.
    private static let seasonsTop: CGFloat = 300

    /// Episodes, trailer note and the TMDB extras below the head, on a backing in the background tone so text
    /// stays readable over any picture.
    @ViewBuilder private func lower(_ spec: DetailLayoutSpec) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            if stages.showsEpisodes, let imdb { episodes(imdb) }
            if let trailerNote { Text(trailerNote).textRole(.rowDetail) }
            if stages.showsExtras, let x = extra {
                DetailExtras(info: x, isSeries: isSeries, castWidth: spec.castWidth.map { CGFloat($0) })
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, contentLeading)
        .padding(.trailing, Theme.Space.edge)
        // Stage: room for the name of a focused round button.
        .padding(.top, stage && !stages.showsEpisodes ? 44 : 0)
        .background(alignment: .top) { if hasLower { DetailLowerBacking() } }
    }

    /// Review W2: whether `lower` shows anything (no veil over the head when it is empty).
    private var hasLower: Bool {
        stages.showsEpisodes || (stages.showsExtras && extra != nil) || trailerNote != nil
    }

    /// Task 5.3: one line per page with the detail options in effect (device check of the variants).
    private func logLook() {
        let d = theme.detail
        let x = model.profile.detailExtras
        let logo = meta?.logo == nil ? "ohne Logo" : "mit Logo"
        let line = "Look: \(d.layout.rawValue) · Text \(d.descriptionLines.rawValue) Zeilen · Besetzung \(d.cast.rawValue)"
            + " · Plaketten \(d.badgeStyle.rawValue) · Bewertungen \(d.ratingStyle.rawValue)"
            + " · Folgen \(x.episodes.rawValue) · Titel \(x.titleArt.rawValue) (\(logo))"
        RemoteLog.info("detail", line)
    }
}

/// Aufgelöster Trailer für den Player.
struct TrailerPlay: Identifiable {
    let id = UUID()
    let key: String
    let stream: YouTubeStream
}
