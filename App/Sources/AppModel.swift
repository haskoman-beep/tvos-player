import SwiftUI
import Combine
import PlayerCore

/// App-Zustand: Profile (persistiert), Clients, Katalog-Cache.
@MainActor
@Observable
final class AppModel {
    /// Phase 0b: the model is `@Observable`, a view re-renders only for the properties its body read. `stored` and
    /// `lastError` are computed over an observed value so their side effects do not depend on the macro.
    private(set) var stored: StoredProfiles {
        get { storedValue }
        set {
            storedValue = newValue
            profileRevision &+= 1
            syncRemoteLog()
            FusionKitStore.shared.storedChanged()
        }
    }
    private var storedValue: StoredProfiles
    /// Zählt Profiländerungen (Merker der Paket-Kachelbilder, Welle F-g).
    @ObservationIgnored private var profileRevision = 0
    @ObservationIgnored private var packageArt = PackageArtMemo()
    var lastError: String? {
        get { lastErrorValue }
        set { lastErrorValue = newValue; if let e = newValue { RemoteLog.error("fehler", e) } }
    }
    private var lastErrorValue: String?
    /// Phase 0b: counts changes of the kit and link stores (their state is not observed); `collection(_:)` reads
    /// it, so every view that shows a collection follows. Replaces `objectWillChange.send()`.
    private(set) var collectionsRevision = 0
    /// Phase 0b: counts changes of the watchlist state (`isOnWatchlist` reads it: the tile menu follows).
    private(set) var watchlistRevision = 0
    func collectionsChanged() { collectionsRevision &+= 1 }
    func watchlistChanged() { watchlistRevision &+= 1 }
    var notice: String?
    let store: ProfileStore
    /// Task 2.2 (SEC-14), wave 2 task 6 (SEC-04): keys and sync logins in the Keychain under v2 names; the profiles
    /// in memory hold them (hydrated at load), `profiles.json` only while the Keychain cannot confirm them all.
    /// Stage-1 names are left to build 346 (read only on recovery).
    let secrets: SecretStore = KeychainSecretStore()
    /// What the Keychain holds per profile under v2 names (wave 2 task 6); `save()` writes only the differences.
    @ObservationIgnored private var secretSnapshot: SecretSnapshot = [:]
    /// Wave 2 task 6 gate: the Keychain confirmed every secret of every profile under v2 names (at start and with
    /// every save), so `profiles.json` may be written without them. False: the plain text stays.
    @ObservationIgnored private var secretsInKeychain = false
    /// Build 5 device test 1: bytes per profile part at the last load or save (`noteProfileSizes`).
    @ObservationIgnored private var profileSizes: [UUID: [String: Int]] = [:]
    /// Review N7: the running size check (encoding off the main thread; saves during an encode collapse into one).
    @ObservationIgnored private var profileSizeTask: Task<Void, Never>?
    @ObservationIgnored private var profileSizeTaskIsSave = false
    /// Task 1.3: `.unreadable` while the stored profiles cannot be read; RootView then shows ProfileRecoveryView and
    /// `save()` writes nothing until the user restores a version or starts again.
    private(set) var storeState: StoreState = .ready
    enum StoreState: Equatable {
        case ready
        case unreadable(reason: String, candidates: [RecoveryCandidate])
    }
    /// Wave S round 2: „Bild & Ton“ per device (TV, HDMI, sound system); profile export and sync leave it out.
    private(set) var device: DeviceSettings
    let deviceStore: DeviceSettingsStore
    let progressStore: ProgressStore
    /// Phase 0b: encoding and writing of the profiles and the progress book run on its background thread
    /// (`SaveQueue`); saves of the same block during a slow write become one. Direct writes of these two blocks go
    /// through `saver.runNow`, reads of a progress block through `load(profile:settling:)`.
    let saver = SaveQueue(onError: { key, error in
        Task { @MainActor in RemoteLog.error("speicher", "Hintergrund-Speichern fehlgeschlagen (\(key)): \(error)") }
    })
    /// Phase 0b: number of the last profile save (queued or direct). The result of an older queued save no longer
    /// touches the Keychain: a newer save, a restore or a profile delete came after it.
    @ObservationIgnored private var profileSaveSerial = 0
    /// True between "entered background" and "will enter foreground".
    @ObservationIgnored private var savesInBackground = false
    /// Serial of the last direct profile write (delete, restore): queued saves from before it never mirror.
    @ObservationIgnored private var profileDirectSerial = 0
    /// Serial of the newest queued save whose secrets were mirrored.
    @ObservationIgnored private var profileMirroredSerial = 0
    /// Fortschritt des aktiven Profils.
    private(set) var progress = ProgressBook()
    /// Task 1.3 (S-11): the progress file was unreadable (kept as .bak). The sync pull then merges in memory only;
    /// the book is saved again with the next real progress (play, tile action, chosen source).
    @ObservationIgnored private var progressSaveHeld = false
    /// Wave W-a: PlayerCore reports skipped catalog items, addon notices and error subtitles through `log`.
    let addons = AddonClient(log: { cat, msg in Task { @MainActor in RemoteLog.info(cat, msg) } })
    /// Katalog-Cache: 24 h frisch, danach alter Stand sichtbar + Erneuerung im Hintergrund (AppModel+CatalogCache).
    @ObservationIgnored var cache = TimedCache<[MetaPreview]>()
    @ObservationIgnored var catalogRefreshing: Set<String> = []
    /// Zähler je Quelle nach einer Hintergrund-Erneuerung; Reihen laden dann neu.
    var catalogRevisions: [String: Int] = [:]
    /// Erhöht beim Zurückkehren in die App, wenn Kataloge abgelaufen sind.
    var catalogWake = 0
    /// Welle C-b: Plattenstand der Kataloge (AppModel+CatalogDisk).
    let catalogDisk = CatalogDiskStore()
    /// Welle F-f: laufende Reihen-Ladungen je Profil und Quelle (AppModel+HomeRows); Reihe und Vorladen teilen sie.
    @ObservationIgnored var homeRowLoads: [String: Task<CatalogLoad, Never>] = [:]
    /// Titles of the lists of the home page as last loaded, per profile and source: a title stands in the topmost row only
    /// (`RowItems.once`).
    @ObservationIgnored var homeRowTitles: [String: [MetaPreview]] = [:]
    /// Lists that answered without a title (same key); the home page leaves these rows out.
    var emptyHomeRows: Set<String> = []
    /// Build 7 (folder): folder id → sources started ahead when its tile rested in focus (page log line) and when
    /// (at most one warm-up per folder a minute, so a failing catalog is not asked on every rest).
    @ObservationIgnored var folderPrefetches: [String: (count: Int, at: Date)] = [:]
    /// Build 7 review (L4): sources whose last row load failed (30 s, `homeRowItems`).
    @ObservationIgnored var recentLoadFailures = RecentLoadFailures()
    /// Build 7 review (M3): every finished row load and background refresh (source id, result), for the folder page.
    /// A subject, not `@Published`: no view of the model re-renders for it.
    let homeRowLoadDone = PassthroughSubject<(id: String, load: CatalogLoad), Never>()
    /// Task 3.1: profile epoch. `advance` on a profile switch or backup import, `bump` on a language or addon set
    /// change. A task that awaits and then writes profile data remembers `scopes.current` and checks it afterwards.
    private(set) var scopes = ScopeClock(profile: UUID())

    /// Cinemeta liefert Metadaten/Folgenlisten für IMDb-IDs (kostenlos, ohne Key).
    static let cinemeta = InstalledAddon(
        manifestURL: "https://v3-cinemeta.strem.io/manifest.json",
        manifest: AddonManifest(id: "com.linvo.cinemeta", name: "Cinemeta", version: "3",
                                resources: [AddonResource(name: "meta")], types: ["movie", "series"], idPrefixes: ["tt"]))

    init() {
        RemoteLog.launch = ContinuousClock.now   // Task 1.8: origin of the start.* measuring points
        // Wave 0: kernel process start until here; a start time older than 60 s (prewarmed process) is not logged.
        if let started = ProcessStart.date() {
            let age = Date().timeIntervalSince(started)
            if age >= 0, age <= 60 { RemoteLog.metric(.startProcess, ms: Int((age * 1000).rounded()), once: true) }
        }
        let storage = DefaultsStorage()
        // Before anything saves the profiles: the one-time move reads the old fields from profiles.json.
        let flag = DeviceSettingsStore.migratedFlagKey
        deviceStore = DeviceSettingsStore(storage: storage, isMigrated: { UserDefaults.standard.bool(forKey: flag) },
                                          markMigrated: { UserDefaults.standard.set(true, forKey: flag) })
        let dev = deviceStore.loadOrMigrate()
        device = dev.settings
        switch dev.outcome {
        case .loaded: break
        case .migrated(fromProfiles: true):
            RemoteLog.info("speicher", "Bild & Ton jetzt je Gerät: aus aktivem Profil übernommen (Ton \(dev.settings.audioShaping.logText), Bild \(dev.settings.displayMode.logText))")
        case .migrated(fromProfiles: false): RemoteLog.info("speicher", "Bild & Ton je Gerät: neu, Standardwerte")
        case .blockMissing: RemoteLog.error("speicher", "Bild & Ton: Gerätewerte fehlen, Standardwerte")
        case .blockUnreadable: RemoteLog.error("speicher", "Bild & Ton: Gerätewerte unlesbar, Standardwerte")
        }
        if let e = dev.writeError { RemoteLog.error("speicher", "Bild & Ton: Gerätewerte nicht gespeichert: \(e)") }
        store = ProfileStore(storage: storage)
        let profilesStart = ContinuousClock.now
        let loaded = store.loadResult()
        switch loaded {
        case .loaded(let s, _), .fresh(let s): storedValue = s
        case .unreadable: storedValue = .makeDefault()   // only shown behind ProfileRecoveryView, never saved
        }
        progressStore = ProgressStore(storage: storage, onPruned: { n in
            Task { @MainActor in RemoteLog.info("fortschritt", "beschnitten \(n)") }
        })
        adoptProfileLoad(loaded)
        adoptSecrets(recovery: loaded.needsSecretRecovery)   // file lost or a secret field unreadable: the Keychain fills gaps
        scopes = ScopeClock(profile: profile.id)
        let progressStart = ContinuousClock.now
        progress = loadProgress(profile.id)
        RemoteLog.metric(.startProfiles, ms: Metric.ms(profilesStart.duration(to: progressStart)),
                         fields: ["profile": "\(stored.profiles.count)",
                                  "fortschritt": "\(Metric.ms(progressStart.duration(to: ContinuousClock.now)))"], once: true)
        CollectionLinkStore.shared.attach(storage)   // wave F-o round 4: import blobs in the size-bounded storage
        FusionKitStore.shared.attach(self, storage: storage)   // Welle A e: Kit-Reihen der Startseite (AppModel+FusionKit)
        PlaybackStability.shared.attach(storage)   // Welle C-a: Netz, Ton-Route, fehlgeschlagene Quellen
        PlayerMemory.shared.attach(storage)   // Welle D-a: Spur-Wahl je Serie, TorBox-Fortschritt
        let build = AppBuildInfo(info: Bundle.main.infoDictionary)
        RemoteLog.info("start", "App \(build.version) (\(build.buildLabel)) · \(stored.profiles.count) Profil(e) · Addons \(profile.addons.map(\.manifest.name)) · Reihen \(profile.home.rows.count) · Quelle \(profile.progressSource.rawValue)")
        observeCatalogWake()
        restoreCatalogSnapshot()
        AddonMetaCache.loadPosterMap()   // Build 8 (poster): tile poster addresses from disk
        syncRemoteLog()
        observeSaveDrain()
        observeNuvio()   // plan_nuvio_konto T9: session from the Keychain, foreground trigger (AppModel+Nuvio)
        // Wave 2 task 2: the progress book lives only as a cache file (once per run): tell the user, not just the log.
        DefaultsStorage.onProgressFileOnlyFirst = { [weak self] in
            self?.lastError = "Weiterschauen liegt nur im Zwischenspeicher und kann bei Platzmangel verloren gehen. Bitte eine Sicherung exportieren."
        }
    }

    /// Phase 0b: tvOS may end a suspended app without notice. On the way into the background (and at the end) the
    /// main thread waits until the queued saves are on disk, at most 3 s.
    private func observeSaveDrain() {
        let saver = self.saver
        _ = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.savesInBackground = false }
        }
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willTerminateNotification] {
            _ = NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // From here on a save waits for its write (see `settleIfInBackground`).
                MainActor.assumeIsolated { self?.savesInBackground = true }
                // Review of Phase 0b: without a background task tvOS may suspend the app while writes still wait.
                let task = MainActor.assumeIsolated {
                    UIApplication.shared.beginBackgroundTask(withName: "save-drain", expirationHandler: nil)
                }
                let start = ContinuousClock.now
                let waiting = saver.waitingKeys.count
                let done = saver.drain(timeout: 3)
                MainActor.assumeIsolated {
                    let ms = Metric.ms(start.duration(to: ContinuousClock.now))
                    if !done { RemoteLog.error("speicher", "Hintergrund-Speichern nach 3 s nicht fertig · wartend \(saver.waitingKeys)") }
                    else if waiting > 0 { RemoteLog.info("speicher", "Hintergrund-Speichern abgeschlossen · \(waiting) wartend · \(ms) ms") }
                    // The log's own background observer ran before this one: these lines need their own write.
                    if !done || waiting > 0 { RemoteLog.shared.persistNow() }
                    if done { UIApplication.shared.endBackgroundTask(task) }
                }
                // Not done in 3 s: the main thread is released, the writes get the rest of the background time.
                if !done {
                    DispatchQueue.global(qos: .userInitiated).async {
                        _ = saver.drain(timeout: 20)
                        DispatchQueue.main.async { UIApplication.shared.endBackgroundTask(task) }
                    }
                }
            }
        }
    }

    // MARK: Fortschritt

    func recordProgress(_ r: PlayRequest, position: Double, duration: Double) {
        progressSaveHeld = false
        // Build 2 (2.5): same watched rule as the scrobble stop, so a close-time save cannot undo the stop's mark.
        let threshold = ProgressBook.finishedThreshold(syncConnected: Self.syncServices.contains(where: isConnected))
        let took = progress.record(id: r.id, item: r.item, season: r.season, episode: r.episode, position: position,
                                   duration: duration, finishedAt: threshold)
        if progress.isWatched(r.id), let n = r.nextRequest, let s = n.season, let e = n.episode {
            progress.recordNextUp(id: n.id, item: n.item, season: s, episode: e)
        } else if progress.isWatched(r.id), !r.episodes.isEmpty, r.nextRequest == nil {
            progress.markLastEpisode(id: r.id)
        }
        do { try saveProgressBook() } catch { lastError = "Fortschritt nicht gespeichert: \(error)" }
        // T9: local play into the Nuvio outbox (pushed when due). A refused report left the entry as it was, which
        // may be one pulled from the account: nothing is queued then (review 3, finding 9c).
        if took { nuvioNoteProgress(r.id) }
        scrobbleProgress(r, fraction: duration > 0 ? position / duration : 0)
    }

    /// Wave L: local change from a tile action (AppModel+SyncQueue), saved at once.
    func editProgress(_ change: (inout ProgressBook) -> Void) {
        change(&progress)
        progressSaveHeld = false
        do { try saveProgressBook() } catch { lastError = "Fortschritt nicht gespeichert: \(error)" }
    }

    /// Gewählte Quelle merken, damit Weiterschauen sie direkt startet.
    func rememberSource(_ r: PlayRequest, stream: StreamItem, addon: String) {
        progress.rememberSource(stream, addon: addon, for: r.id)
        progressSaveHeld = false
        do { try saveProgressBook() } catch { lastError = "Quelle nicht gespeichert: \(error)" }
    }

    /// Player wird verlassen: Trakt/Simkl bekommen den letzten Stand.
    func endPlayback(_ r: PlayRequest) {
        sendScrobble(scrobbler.end(id: r.id))
        // A login refused during playback is told now, unless the next episode opens right away.
        Task { try? await Task.sleep(for: .seconds(2)); showLoginNotice() }
        nuvioAfterPlayback()   // T9: push at once; a full pass at most once per minute
    }

    /// Player pausiert: Trakt/Simkl bekommen `pause`; der nächste Fortschritt schickt wieder `start`.
    func scrobblePause(_ r: PlayRequest) {
        nuvioPushNow(reason: "pause")   // T9: Nuvio does not depend on Trakt/Simkl being connected
        guard Self.syncServices.contains(where: isConnected) else { return }
        sendScrobble(scrobbler.pause(id: r.id))
    }

    // MARK: Trakt / Simkl

    static let syncServices = ["trakt", "simkl"]
    @ObservationIgnored private var scrobbler = ScrobbleTracker<PlayRequest>(finishedAt: ProgressBook.finishedAt)
    /// Scrobbles laufen nacheinander, damit stop/start/pause in der richtigen Reihenfolge ankommen.
    /// Wave 2, task 4 (N-8 A): each event carries the profile it was enqueued for.
    @ObservationIgnored private lazy var scrobbleChain = ScrobbleChain<ScrobbleEvent<PlayRequest>> { [weak self] e, s, owner in
        await self?.deliverScrobble(e, service: s, owner: owner)
    }
    /// Laufende Trakt-Erneuerung; gleichzeitige Aufrufer warten auf dieselbe.
    @ObservationIgnored private var traktRefresh = TaskSlots<SyncToken?>()   // Task 3.1: key = profile ID
    /// Logins a service refused (settings show "Neu verbinden"); a new login ends it by itself.
    private var loginHealth = SyncLoginHealth()
    @ObservationIgnored private var trackerGate = TrackerPullGate()
    @ObservationIgnored private var trackerPulled = false
    /// Start of the last complete history pull per profile, this app run.
    @ObservationIgnored private var historyPulled: [UUID: Date] = [:]

    var trakt: TraktClient? { traktClient(for: profile) }

    /// Task 3.1 (S-4): a 401 renews the token of the profile the client was made for, never of the active one.
    func traktClient(for p: Profile) -> TraktClient? {
        guard let id = p.apiKeys["trakt_id"], let sec = p.apiKeys["trakt_secret"], !id.isEmpty, !sec.isEmpty else { return nil }
        let owner = p.id
        return TraktClient(clientID: id, clientSecret: sec, onUnauthorized: { [weak self] old in await self?.refreshTrakt(after: old, profile: owner) })
    }

    var simkl: SimklClient? { simklClient(for: profile) }

    /// Wave 2, task 4: the Simkl client of a given profile (a late scrobble goes out with its owner's keys).
    func simklClient(for p: Profile) -> SimklClient? {
        guard let id = p.apiKeys["simkl_id"], !id.isEmpty else { return nil }
        return SimklClient(clientID: id)
    }

    func hasClient(_ s: String) -> Bool { hasClient(s, for: profile) }
    private func hasClient(_ s: String, for p: Profile) -> Bool { s == "trakt" ? traktClient(for: p) != nil : simklClient(for: p) != nil }
    func isConnected(_ s: String) -> Bool { profile.syncTokens[s] != nil && hasClient(s) }

    /// The stored login was refused by the service.
    func loginExpired(_ s: String) -> Bool { loginHealth.isExpired(s, profile: profile.id, token: profile.syncTokens[s]) }

    /// The service refused the login of `owner`. Told once per login, under that profile, never over the player.
    func noteLoginRefused(_ s: String, token: SyncToken, owner: UUID) {
        guard loginHealth.refused(s, profile: owner, token: token, now: Date()) else { return }
        RemoteLog.error("sync", "\(s): Anmeldung abgelehnt, neue Anmeldung nötig")
        showLoginNotice()
    }

    /// Simkl has no renewal: a 401 is the refusal, any other answer to a call with the login ends an earlier one.
    func noteSimklAnswer(_ s: String, error: Error? = nil, token: SyncToken, owner: UUID) {
        guard s == "simkl" else { return }
        if let error {
            if case APIError.status(401) = error { noteLoginRefused(s, token: token, owner: owner) }
        } else if loginHealth.isExpired(s, profile: owner, token: token) {
            loginHealth.accepted(s, profile: owner, token: token)
        }
    }

    private func showLoginNotice() {
        guard !StreamPrefetcher.shared.playerActive else { return }
        let names = loginHealth.takeNotices(profile: profile.id, tokens: profile.syncTokens).map { $0 == "trakt" ? "Trakt" : "Simkl" }
        guard !names.isEmpty else { return }
        lastError = "Die Anmeldung bei \(names.joined(separator: " und ")) ist abgelaufen. Bitte unter Einstellungen › Profil & Konten neu verbinden. Noch nicht gesendete Änderungen bleiben bis zu 30 Tage gemerkt."
    }

    func disconnect(_ s: String) { update { $0.syncTokens[s] = nil }; clearCatalogCache() }

    func startLogin(_ s: String) async throws -> DeviceCode {
        if s == "trakt", let trakt { return try await trakt.deviceCode() }
        if s == "simkl", let simkl { return try await simkl.deviceCode() }
        throw APIError.notConnected
    }

    /// Einmal nachfragen; bei Erfolg wird die Anmeldung im Profil gespeichert.
    func pollLogin(_ s: String, _ code: DeviceCode) async -> DevicePoll {
        let scope = scopes.current
        let r: DevicePoll
        do {
            if s == "trakt", let trakt { r = try await trakt.poll(code) }
            else if s == "simkl", let simkl { r = try await simkl.poll(code) }
            else { return .failed(0) }
        } catch { return .pending }
        // Nur den Fall loggen (success/pending/…), nie das SyncToken mit Zugangs-/Erneuerungsschlüssel.
        RemoteLog.info("sync", "\(s) Login: \(String(describing: r).prefix(while: { $0 != "(" }))")
        if case .success(let t) = r {
            // Task 3.1: the login belongs to the profile it was started in, even after a switch.
            update(profile: scope.profile) { $0.syncTokens[s] = t }
            guard scopeStillCurrent(scope, "\(s) Login") else { return r }
            clearCatalogCache()
            await syncRemoteProgress()
        }
        return r
    }

    /// Gültige Anmeldung, Trakt-Token wird rechtzeitig erneuert.
    func token(_ s: String) async -> SyncToken? { await token(s, owner: profile.id) }

    /// Wave 2, task 4: valid login of the profile `owner` (read by ID, active or not); renewal bound to that profile.
    func token(_ s: String, owner: UUID) async -> SyncToken? {
        guard let p = stored.profiles.first(where: { $0.id == owner }), hasClient(s, for: p), let t = p.syncTokens[s] else { return nil }
        if s == "trakt", t.needsRefresh() { return await refreshTrakt(after: t, profile: owner) ?? t }
        return t
    }

    /// Trakt-Token erneuern; nur eine Erneuerung zur Zeit je Profil (der Refresh-Token rotiert).
    /// Hat ein anderer Aufrufer `old` schon ersetzt, wird das neue Token zurückgegeben.
    /// Task 3.1 (S-4): the running renewal is bound to `scope.profile`; only callers of that profile join it, and
    /// the new token is always written into that profile by ID (active or not), as long as it still holds `cur`.
    func refreshTrakt(after old: SyncToken, profile id: UUID? = nil) async -> SyncToken? {
        let owner = id ?? profile.id, key = owner.uuidString
        if let running = traktRefresh[key] { return await running.value }
        guard let p = stored.profiles.first(where: { $0.id == owner }), let trakt = traktClient(for: p),
              let cur = p.syncTokens["trakt"] else { return nil }
        if cur != old, !cur.needsRefresh() { return cur }
        guard loginHealth.mayRenew("trakt", profile: owner, token: cur, now: Date()) else { return nil }
        let task = Task { [weak self] () -> SyncToken? in
            do {
                let n = try await trakt.refresh(cur)
                self?.writeRenewedToken(n, replacing: cur, service: "trakt", profile: owner)
                return n
            } catch {
                RemoteLog.error("sync", "Trakt-Erneuerung fehlgeschlagen: \(error)")
                // The device may hold a newer login by now (signed in again meanwhile): that one was not refused.
                if SyncLoginHealth.isRefusal(error), let self,
                   self.stored.profiles.first(where: { $0.id == owner })?.syncTokens["trakt"] == cur {
                    self.noteLoginRefused("trakt", token: cur, owner: owner)
                }
                return nil
            }
        }
        let ticket = traktRefresh.begin(key, task)
        let n = await task.value
        traktRefresh.finish(key, ticket)
        return n
    }

    /// Task 3.1 (S-4): renewed token into the profile with `id`, also when another profile is active now.
    private func writeRenewedToken(_ n: SyncToken, replacing cur: SyncToken, service: String, profile id: UUID) {
        var list = stored.profiles
        guard SyncTokenWriteBack.apply(n, replacing: cur, service: service, profile: id, in: &list) else {
            RemoteLog.info("sync", "\(service): erneuertes Token nicht übernommen (abgemeldet, neu angemeldet oder Profil fort)")
            return
        }
        stored.profiles = list
        save()
        if id != profile.id { RemoteLog.info("profil", "\(service): erneuertes Token im vorigen Profil gespeichert") }
    }

    /// Task 3.1: false (and one log line) when `s` is no longer the current scope; the late result is dropped.
    func scopeStillCurrent(_ s: ProfileScope, _ what: String) -> Bool {
        guard !scopes.isCurrent(s) else { return true }
        RemoteLog.info("profil", "Ergebnis verworfen (Epoche) · \(what)")
        return false
    }

    /// App start and coming back to the app: pull from Trakt/Simkl at most every 5 min (`TrackerPullGate`); while
    /// something plays only the queue goes out. A failed pull after the first one is only logged, no alert.
    func trackerForegroundPass() async {
        guard trackerGate.admit(profile: profile.id, now: Date(), playing: StreamPrefetcher.shared.playerActive) else {
            showLoginNotice()
            await processSyncQueue()
            return
        }
        await syncRemoteProgress(onReturn: true)
    }

    /// Angefangenes aus dem gewählten Dienst holen und mit dem lokalen Stand zusammenführen.
    func syncRemoteProgress(onReturn: Bool = false) async {
        let quiet = onReturn && trackerPulled
        trackerPulled = true
        showLoginNotice()   // also after a profile switch: a refusal noted while the profile was not active
        trackerGate.note(profile: profile.id, now: Date())
        await processSyncQueue()   // Wave L: send pending tile changes before pulling
        // T9: app start, profile switch, replaced profiles: a Nuvio pass of its own, independent of the source below.
        nuvioForegroundPass(reason: "abgleich")   // review 3, finding 9a: the same gate as the foreground trigger
        let scope = scopes.current   // Task 3.1 (S-3): the pull belongs to this profile and epoch
        let s: String
        switch profile.progressSource { case .local: return; case .trakt: s = "trakt"; case .simkl: s = "simkl" }
        guard let t = await token(s), scopeStillCurrent(scope, "\(s) Abgleich") else { return }
        let owner = profile.id
        // A film started while the queue went out: its own reports count now, the pull waits for the next return.
        if onReturn, StreamPrefetcher.shared.playerActive { trackerGate.failed(profile: owner); return }
        do {
            let remote = s == "trakt" ? try await trakt?.playback(token: t) : try await simkl?.playback(token: t)
            noteSimklAnswer(s, token: t, owner: owner)
            guard scopeStillCurrent(scope, "\(s) Abgleich") else { return }
            let mergeStart = ContinuousClock.now
            let before = progress
            progress.merge(remote: applySyncQueue(remote ?? []))
            RemoteLog.metric(.syncMerged, ms: Metric.ms(mergeStart.duration(to: ContinuousClock.now)),
                             fields: ["eintraege": "\(remote?.count ?? 0)", "geaendert": progress == before ? "nein" : "ja"])
            RemoteLog.info("sync", "\(s): \(remote?.count ?? 0) angefangene Titel geholt")
            if progressSaveHeld { RemoteLog.info("speicher", "Fortschritt nach Abgleich nicht gespeichert: Datei war unlesbar, wartet auf nächsten Fortschritt") }
            else { try saveProgressBook() }
            if s == "trakt" { await pullTraktHistory(token: t, scope: scope) }
        } catch {
            trackerGate.failed(profile: owner)
            guard scopeStillCurrent(scope, "\(s) Abgleich") else { return }
            RemoteLog.error("sync", "\(s) Abgleich fehlgeschlagen: \(error)")
            noteSimklAnswer(s, error: error, token: t, owner: owner)
            // An expired login has its own message; a pull in the background of other things stays silent.
            guard !quiet, !loginExpired(s) else { return }
            lastError = "\(s == "trakt" ? "Trakt" : "Simkl") nicht erreichbar: \(error)"
        }
    }

    private func scrobbleProgress(_ r: PlayRequest, fraction: Double) {
        // Phase 0a.1: a stream without a known length reports an infinite duration (inf / inf = NaN). A non-finite
        // percent must never reach the sync clients (JSONSerialization raises on it); beyond the end counts as the end.
        guard fraction.isFinite else { return }
        sendScrobble(scrobbler.progress(r, id: r.id, fraction: min(1, max(0, fraction))))
    }

    private func sendScrobble(_ events: [ScrobbleEvent<PlayRequest>]) {
        let events = events.filter { $0.item.item.id.hasPrefix("tt") }
        let services = Self.syncServices.filter(isConnected)
        guard !events.isEmpty, !services.isEmpty else { return }
        // Build 2 (2.5): a stop from 80 % on counts as watched at the services, so locally too.
        for e in events where e.watched {
            let r = e.item
            editProgress { b in
                b.markFinished(id: r.id)
                if let n = r.nextRequest, let s = n.season, let ep = n.episode { b.recordNextUp(id: n.id, item: n.item, season: s, episode: ep) }
                else if !r.episodes.isEmpty, r.nextRequest == nil { b.markLastEpisode(id: r.id) }
            }
            nuvioNoteWatched(r.id)   // A8: the app's own "watched" goes to Nuvio as watched (never a whole series)
        }
        let owner = profile.id   // Wave 2, task 4: captured now, not when the event finally goes out
        scrobbleChain.enqueue(events, services: services, owner: owner)
    }

    /// Wave 2, task 4 (CONC-01/BUG-01): one scrobble for `owner`, with that profile's token and client, also when
    /// another profile became active while earlier scrobbles still hung in the network.
    private func deliverScrobble(_ e: ScrobbleEvent<PlayRequest>, service s: String, owner: UUID) async {
        let r = e.item, imdb = r.item.id, pct = e.fraction * 100
        let stopID = [imdb, r.season.map(String.init), r.episode.map(String.init)].compactMap { $0 }.joined(separator: ":")
        guard let t = await token(s, owner: owner) else {
            // No token (e.g. refresh failed offline): a watched stop still must not get lost.
            if e.watched { queueScrobbleStop(id: stopID, progress: e.fraction, service: s, owner: owner) }
            return
        }
        // Built after the await: the profile may have been edited meanwhile (keys, renewed token).
        guard let p = stored.profiles.first(where: { $0.id == owner }) else { return }
        do {
            if s == "trakt" { try await traktClient(for: p)?.scrobble(e.action, imdb: imdb, season: r.season, episode: r.episode, percent: pct, token: t) }
            else { try await simklClient(for: p)?.scrobble(e.action, imdb: imdb, season: r.season, episode: r.episode, percent: pct, token: t) }
            noteSimklAnswer(s, token: t, owner: owner)
            // The service answers again: what an earlier failure left in the queue goes out now, not at the next launch.
            if e.action == .stop, owner == profile.id, !syncQueue.due(for: s).isEmpty || !syncQueue.dueActions(for: s).isEmpty {
                Task { await processSyncQueue() }
            }
        } catch {
            RemoteLog.error("sync", "\(s) \(e.action.rawValue): \(error)")
            noteSimklAnswer(s, error: error, token: t, owner: owner)
            // Build 2 (2.5): a lost watched stop goes to the queue and is sent later as a history entry.
            if e.watched { queueScrobbleStop(id: stopID, progress: e.fraction, service: s, owner: owner) }
        }
    }

    private func watchlistItems() async throws -> [MetaPreview] {
        var order = Self.syncServices
        if profile.progressSource == .simkl { order.reverse() }
        for s in order {
            guard let t = await token(s) else { continue }
            if s == "trakt", let trakt { return try await trakt.watchlist(token: t) }
            if s == "simkl", let simkl {
                let owner = profile.id
                do {
                    let items = try await simkl.watchlist(token: t)
                    noteSimklAnswer(s, token: t, owner: owner)
                    return items
                } catch { noteSimklAnswer(s, error: error, token: t, owner: owner); throw error }
            }
        }
        return []
    }

    var profile: Profile { stored.active ?? Profile.makeDefault() }
    var hasMultipleProfiles: Bool { stored.profiles.count > 1 }

    func update(_ change: (inout Profile) -> Void) {
        update(profile: profile.id, change)
    }

    /// Task 3.1: change one profile by ID (a late result goes into the profile it was started for). In the active
    /// profile a new language or addon set starts a new epoch.
    func update(profile id: UUID, _ change: (inout Profile) -> Void) {
        guard let i = stored.profiles.firstIndex(where: { $0.id == id }) else { return }
        let before = stored.profiles[i]
        change(&stored.profiles[i])
        save()
        guard id == profile.id else { return }
        let after = stored.profiles[i]
        if before.addons != after.addons { addonSetChanged() }
        if before.language != after.language { languageChanged() }
        // DET-04: a new or changed TMDB key changes the texts of a merged page (no scope bump: nothing else depends on it).
        if before.apiKeys["tmdb"] != after.apiKeys["tmdb"] { mergedMetaCache.removeAll() }
    }

    /// Task 3.1 (A-A-8): addon installed, removed, moved or replaced: sources, running searches, empty pauses and
    /// addon metadata of the old set go; running tasks of the old epoch drop their results.
    func addonSetChanged() {
        scopes.bump()
        resetStreamState()
        HeroDetailsCache.all.removeAll(); AddonMetaCache.reset(); HomePosterPrefetcher.shared.reset()
        RemoteLog.info("profil", "Addon-Satz geändert · Quellen und Metadaten verworfen")
    }

    /// Task 3.1 (A-A-12, A-B-2): texts, catalog rows and hero data in the old language go.
    private func languageChanged() {
        scopes.bump()
        clearCatalogCache()
        HeroDetailsCache.all.removeAll()
        RemoteLog.info("profil", "Sprache geändert · Texte und Kataloge neu")
    }

    /// Source cache, running searches, empty pauses and gap marks (profile switch, addon set change).
    private func resetStreamState() {
        // Quellen des vorigen Profils (andere Addons) nicht ungefiltert als Cache-Treffer liefern.
        streamCache.removeAll(); streamAddonFetchedAt.removeAll()
        // Welle D-b (M1): laufende Suchen des alten Profils vergessen (sie legen nichts mehr ab, niemand wartet neu
        // auf sie), Leer-Pausen und Lückenmerker gelten nur für das Profil, in dem sie entstanden.
        streamTasks.reset(); streamEmptyUntil.removeAll(); emptyPause = EmptyPause(); streamPartial.removeAll()
        streamTiers.removeAll()   // Wave F-k R2
        StreamSearchStatus.shared.reset(); StreamPrefetcher.shared.reset()
    }

    func save() {
        guard storeState == .ready else {
            RemoteLog.info("speicher", "Speichern übersprungen: Profile nicht lesbar, Auswahl offen")
            return
        }
        // In the background the app may be suspended right after this call: written and mirrored at once, as
        // before Phase 0b (a late scrobble answer, a renewed token).
        let snapshot = stored, store = self.store
        // Wave 2 task 6: the Keychain (v2 names) first; the file goes without secrets only when it holds all of them.
        let strip = mirrorSecrets(snapshot.profiles)
        if savesInBackground {
            do {
                try saver.runNow(SaveQueue.profilesKey) { try store.save(snapshot, stripSecrets: strip) }
                noteDirectProfileWrite()
            } catch { lastError = "Speichern fehlgeschlagen: \(error)" }
            return
        }
        // Phase 0b: a snapshot goes to the save queue; encoding, rotation and writing leave the main thread.
        profileSaveSerial &+= 1
        let serial = profileSaveSerial
        saver.submit(SaveQueue.profilesKey, { try store.save(snapshot, stripSecrets: strip) }, done: { [weak self] result in
            Task { @MainActor in self?.profilesSaved(snapshot, serial: serial, result) }
        })
    }

    /// Phase 0b: the profiles were written directly (not through a queued save); completions of older queued saves
    /// are stale from here on.
    private func noteDirectProfileWrite() {
        profileSaveSerial &+= 1
        profileDirectSerial = profileSaveSerial
    }

    /// Phase 0b: a progress save that comes after the app went to the background (a late scrobble answer) is
    /// written before the call returns, as before Phase 0b: the app may be suspended right after it.
    private func settleIfInBackground(_ key: String) {
        if savesInBackground { saver.settle(key) }
    }

    /// Phase 0b: back on the main thread after a queued profile save.
    private func profilesSaved(_ saved: StoredProfiles, serial: Int, _ result: Result<Void, Error>) {
        if case .failure(let error) = result {
            // An older save that failed while a newer one is on its way: the newer one reports.
            if serial == profileSaveSerial { lastError = "Speichern fehlgeschlagen: \(error)" }
            return
        }
        // Stale: a restore or delete wrote the profiles directly after it, or a newer save completed already.
        // Wave 2 task 6: the Keychain was written before the save was queued (`save()`), not here.
        guard serial > profileDirectSerial, serial > profileMirroredSerial else { return }
        profileMirroredSerial = serial
        if serial == profileSaveSerial { noteProfileSizes(load: false) }
    }

    /// Build 5 device test 1 (profiles.json 24.0 → 19.4 KB): bytes per profile part. On load one summary line per
    /// profile; after a save a line only when a part lost at least `ProfileSizeReport.minimumDelta` bytes.
    /// Review N7: the encode runs off the main thread, one check after the other (a load check is never dropped).
    /// b6 review 4: saves collapse only while an encode is running: a save that waited behind it is dropped when a
    /// newer save came in meanwhile (the newer one compares against the last checked state, so a shrink over
    /// several saves is still named). No delay, so a quick save in a quiet phase is always checked on its own.
    func noteProfileSizes(load: Bool) {
        let profiles = stored.profiles
        let previous = profileSizeTask
        if !load, profileSizeTaskIsSave { previous?.cancel() }   // only stops a save still waiting for `previous`
        profileSizeTaskIsSave = !load
        profileSizeTask = Task { [weak self] in
            await previous?.value
            if !load { guard !Task.isCancelled else { return } }
            let sizes = await Task.detached(priority: .utility) {
                profiles.map { ($0.id, ProfileSizeReport.sections($0)) }
            }.value
            self?.adoptProfileSizes(sizes, load: load)
        }
    }

    private func adoptProfileSizes(_ sizes: [(UUID, [String: Int])], load: Bool) {
        var next: [UUID: [String: Int]] = [:]
        for (i, (id, s)) in sizes.enumerated() {
            next[id] = s
            if load {
                RemoteLog.info("speicher", "Profil \(i + 1): \(ProfileSizeReport.summary(s))")
            } else if let before = profileSizes[id],
                      let line = ProfileSizeReport.shrinkLine(name: "\(i + 1)", before: before, after: s) {
                RemoteLog.info("speicher", line)
            }
        }
        profileSizes = next
    }

    // MARK: Task 2.2: Keychain

    /// After a load or a replacement of the profiles. Wave 2 task 6: the secrets come from the Keychain's v2 names
    /// (`hydrate`; a value the file holds in plain text wins, e.g. one entered under build 346 after a downgrade).
    /// `recovery` (older version restored, profile file lost or reset, profiles read leniently with a report that
    /// names `apiKeys` or `syncTokens`, Task 3.9): gaps left after that are filled from the stage-1 names, only
    /// for a profile without any v2 entry (read only: those belong to build 346 now and are frozen copies). Then v2 is aligned with the profiles and the gate checked; a file that
    /// still holds secrets is saved stripped at once. Nothing while the profiles are unreadable.
    private func adoptSecrets(recovery: Bool) {
        guard storeState == .ready else { return }
        let plainInFile = stored.profiles.contains { !SecretMigration.v2Entries(of: $0).isEmpty }
        var list = stored.profiles
        let hydrated = SecretMigration.hydrate(&list, store: secrets)
        let filled = recovery ? SecretMigration.fillMissingFromStageOne(&list, store: secrets) : 0
        if hydrated + filled > 0 { stored.profiles = list }
        secretsInKeychain = SecretMigration.alignV2(stored.profiles, snapshot: &secretSnapshot, store: secrets)
        RemoteLog.info("speicher", "Schlüsselbund: \(hydrated) Wert(e) aus v2 geladen" + (recovery ? ", \(filled) fehlende Wert(e) ergänzt" : ""))
        if secretsInKeychain {
            let n = secretSnapshot.values.reduce(0) { $0 + $1.count }
            RemoteLog.info("speicher", "Schlüsselbund v2: \(n) Einträge, profiles.json ohne Schlüssel")
        } else {
            RemoteLog.error("speicher", "Schlüsselbund v2 unvollständig: profiles.json behält die Schlüssel im Klartext")
        }
        if filled > 0 || (secretsInKeychain && plainInFile) { save() }
    }

    /// Write rule (wave 2 task 6): changed secrets of every profile into the Keychain under v2 names, removed ones
    /// and deleted profiles out. Returns whether the Keychain holds every secret (the gate for a stripped save); a
    /// change of the gate is logged once.
    @discardableResult
    private func mirrorSecrets(_ profiles: [Profile]? = nil) -> Bool {
        let ok = SecretMigration.mirrorV2(&secretSnapshot, to: profiles ?? stored.profiles, store: secrets)
        if ok != secretsInKeychain {
            if ok { RemoteLog.info("speicher", "Schlüsselbund v2 wieder vollständig: profiles.json ohne Schlüssel") }
            else { RemoteLog.error("speicher", "Schlüsselbund nicht aktualisiert · profiles.json behält die Schlüssel im Klartext") }
        }
        secretsInKeychain = ok
        return ok
    }

    // MARK: Task 1.3: unreadable profiles

    /// Task 2.6: the only place the app saves progress. Prunes first and keeps the pruned book in memory, so the
    /// same entries are never pruned or logged again on the next save.
    func saveProgressBook() throws {
        MainThreadWatchdog.note("Fortschrittsbuch speichern")
        let small = progressStore.prune(progress)
        if small.entries.count != progress.entries.count { progress = small }
        // Phase 0b: the book goes to the save queue as a snapshot (every 10 s while playing); a failure comes back
        // later. The function still `throws` for its callers, it no longer does.
        progressStore.save(progress, profile: profile.id, on: saver) { [weak self] error in
            Task { @MainActor in self?.lastError = "Fortschritt nicht gespeichert: \(error)" }
        }
        settleIfInBackground(SaveQueue.progressKey(profile.id))
    }

    /// plan_nuvio_konto T9: replays a Nuvio pass onto the live book and `state` (both may have changed during the
    /// pass) and saves the book. `bookSaved` false: the book file is held (unreadable at load), so the caller must not
    /// store the state either (its cursors would point past rows that are not on disk).
    func replayNuvio(_ changes: NuvioSyncChanges, state: inout NuvioState) -> (applied: NuvioSyncApplied, bookSaved: Bool) {
        MainThreadWatchdog.note("Nuvio Wiedergabe-Abgleich")
        var book = progress
        let a = changes.apply(to: &book, state: &state)
        guard a.applied else { return (a, false) }
        guard book != progress else { return (a, true) }
        progress = book
        if progressSaveHeld {
            RemoteLog.info("speicher", "Fortschritt nach Nuvio-Abgleich nicht gespeichert: Datei war unlesbar, wartet auf nächsten Fortschritt")
            return (a, false)
        }
        do { try saveProgressBook() } catch {
            lastError = "Fortschritt nicht gespeichert: \(error)"
            return (a, false)
        }
        return (a, true)
    }

    /// Progress of a profile; an unreadable file is kept as `.bak` by ProgressStore and the book starts empty
    /// (saved only with the next progress).
    func loadProgress(_ id: UUID) -> ProgressBook {
        progressSaveHeld = false
        // Task 2.6: pruned (and logged) by the same step as every save, so the in-memory book matches the file.
        if let b = progressStore.load(profile: id, settling: saver) {
            if b.entries.isEmpty, progressStore.isMissing(profile: id), restartNuvioAfterBookLoss(id, why: "fehlt") {
                // The empty book stands for "nothing lost" from here on, so this happens once per loss.
                saveEmptyBook(id)
            }
            return progressStore.prune(b)
        }
        // The account has the history and the unreadable bytes are safe as .bak: start a new file at once, so what the
        // pull brings is stored with its cursors (held back, every pass would pull everything again).
        if progressStore.hasBackup(profile: id), restartNuvioAfterBookLoss(id, why: "unlesbar"), saveEmptyBook(id) {
            RemoteLog.error("speicher", "Fortschritt unlesbar, als .bak beiseitegelegt · neues Buch angelegt")
            return ProgressBook()
        }
        progressSaveHeld = true
        RemoteLog.error("speicher", "Fortschritt unlesbar, als .bak beiseitegelegt · leeres Buch bis zum nächsten Fortschritt")
        return ProgressBook()
    }

    /// What was finished on another device: open entries become watched, ticks appear. Runs after the playback pull;
    /// a failure is only logged and the same time span is asked for at the next pull.
    private func pullTraktHistory(token t: SyncToken, scope: ProfileScope) async {
        guard let trakt else { return }
        let owner = profile.id, started = Date()
        let since = TraktHistoryWindow.start(book: progress, lastPull: historyPulled[owner], now: started)
        do {
            // A renewal during the playback pull left `t` behind.
            let rows = try await trakt.history(since: since, token: profile.syncTokens["trakt"] ?? t)
            guard scopeStillCurrent(scope, "trakt Verlauf") else { return }
            let n = progress.merge(history: applySyncQueue(rows))
            RemoteLog.info("sync", "trakt: \(rows.count) gesehene Titel seit \(Int(started.timeIntervalSince(since) / 86400)) Tagen geholt, \(n) neu")
            if n > 0, !progressSaveHeld { try saveProgressBook() }
            historyPulled[owner] = started
            await noteNextEpisodes(scope: scope)
        } catch {
            trackerGate.failed(profile: owner)
            RemoteLog.error("sync", "trakt Verlauf fehlgeschlagen: \(error)")
        }
    }

    /// After a pull (Trakt or Nuvio): series whose episode was finished on another device get their next episode, so
    /// they stay in "continue watching".
    func noteNextEpisodes(scope: ProfileScope) async {
        for waiting in progress.pendingNextEpisodes(now: Date()) {
            let episodes = EpisodeRef.list(from: await meta(type: "series", imdb: waiting.item.id)?.videos ?? [])
            guard scopeStillCurrent(scope, "nächste Folge") else { return }
            // Judged again: played, removed, marked or noted by the other pull meanwhile.
            guard let e = progress.pendingNextEpisodes(now: Date()).first(where: { $0.id == waiting.id }) else { continue }
            guard !episodes.isEmpty else {
                RemoteLog.info("sync", "nächste Folge offen: \(e.id), Folgenliste nicht geladen")
                continue
            }
            var b = progress
            b.recordNext(after: e, episodes: episodes)
            progress = b
            if !progressSaveHeld {
                do { try saveProgressBook() } catch { RemoteLog.error("speicher", "Nächste Folge nicht gespeichert: \(error)") }
            }
        }
    }

    @discardableResult
    private func saveEmptyBook(_ id: UUID) -> Bool {
        do { try saver.runNow(SaveQueue.progressKey(id)) { _ = try progressStore.save(ProgressBook(), profile: id) }; return true }
        catch { RemoteLog.error("speicher", "Leeres Fortschrittsbuch nicht gespeichert: \(error)"); return false }
    }

    /// Applies a load result to `storeState` and logs it.
    private func adoptProfileLoad(_ l: ProfileLoad) {
        switch l {
        case .loaded(_, let report):
            storeState = .ready
            RemoteLog.info("speicher", report.isEmpty ? "Profile geladen · Bericht leer"
                                                      : "Profile geladen · ignoriert: \(report.ignored.joined(separator: ", "))")
            noteProfileSizes(load: true)
        case .fresh:
            storeState = .ready
            RemoteLog.info("speicher", "Profile neu angelegt")
        case .unreadable(let reason, let candidates):
            storeState = .unreadable(reason: reason, candidates: candidates)
            RemoteLog.error("speicher", "Profile nicht lesbar: \(reason) · \(candidates.count) ältere Fassung(en) · Speichern gesperrt")
        }
    }

    /// „Erneut versuchen“. Final review: false when the profiles are still unreadable (the recovery view says so).
    @discardableResult
    func retryProfileLoad() -> Bool {
        let l = store.loadResult()
        switch l {
        case .loaded(let s, _), .fresh(let s):
            adoptProfileLoad(l)
            profilesReplaced(s, recovery: l.needsSecretRecovery)
            return true
        case .unreadable:
            adoptProfileLoad(l)
            return false
        }
    }

    /// „Diese Fassung laden“.
    func restoreProfiles(_ id: String) {
        do {
            let s = try saver.runNow(SaveQueue.profilesKey) { try store.restore(id) }
            noteDirectProfileWrite()
            storeState = .ready
            RemoteLog.info("speicher", "Profile wiederhergestellt aus \(id) · \(s.profiles.count) Profil(e)")
            profilesReplaced(s, recovery: true)
        } catch { lastError = "Fassung nicht geladen: \(error)" }
    }

    /// „Neu anfangen“ (after the confirmation).
    func startFreshProfiles() {
        do {
            let s = try saver.runNow(SaveQueue.profilesKey) { try store.startFresh() }
            noteDirectProfileWrite()
            storeState = .ready
            RemoteLog.info("speicher", "Profile neu angefangen · unlesbarer Stand bleibt als profiles.json.unreadable.bak")
            profilesReplaced(s, recovery: true)
        } catch { lastError = "Neu anfangen fehlgeschlagen: \(error)" }
    }

    /// After the profiles were replaced while the app runs: state of the old (default) profile goes.
    private func profilesReplaced(_ s: StoredProfiles, recovery: Bool) {
        clearCatalogCache()   // memory cache and snapshot of the stand-in default profile
        stored = s
        scopes.advance(to: profile.id)   // Task 3.1
        adoptSecrets(recovery: recovery)   // Task 2.2: a restored version gets missing keys and logins from the Keychain
        progress = loadProgress(profile.id)
        restoreCatalogSnapshot()
        Task { await syncRemoteProgress() }
    }

    /// Wave S round 2: changes a device setting (Bild & Ton) and stores it at once.
    func updateDevice(_ change: (inout DeviceSettings) -> Void) {
        change(&device)
        do { try deviceStore.save(device) } catch { lastError = "Speichern fehlgeschlagen: \(error)" }
        syncRemoteLog()
    }

    /// Task 1.5: remote log switch and receiver (device) plus the shared secret (phone page, key `playerlog`; like
    /// the atvloadly address: active profile first, else any profile) to `RemoteLog`.
    func syncRemoteLog() {
        let k = LogSignature.secretKey
        let secret = profile.apiKeys[k] ?? stored.profiles.lazy.compactMap { $0.apiKeys[k] }.first
        RemoteLog.shared.configure(enabled: device.remoteLogEnabled, receiver: device.remoteLogReceiver, secret: secret)
    }

    // MARK: Profile

    func switchProfile(_ id: UUID) {
        // Welle D-b (Mi3): das schon aktive Profil erneut wählen ändert nichts (laufende Suchen bleiben gültig).
        guard id != stored.activeProfileID else { return }
        stored.activeProfileID = id; cache.removeAll(); save()
        folderPrefetches.removeAll(); recentLoadFailures.removeAll()   // Build 7 review (L6)
        // Task 3.1: new epoch; late results of the old profile are dropped, its token renewal still lands in it.
        scopes.advance(to: id)
        resetStreamState()
        // Welle E-a (I3): Addon-Bilder/-Bewertungen des alten Profils nicht weiter zeigen.
        HeroDetailsCache.all.removeAll(); AddonMetaCache.reset(); HomePosterPrefetcher.shared.reset()
        restoreCatalogSnapshot()
        progress = loadProgress(id)
        Task { await syncRemoteProgress() }
    }

    /// Task 2.4 (S-9): everything stored for a profile that is gone (deleted, or not in a restored backup): catalog
    /// files, sync queue, every block `*-<profile>.json` (progress, trackmemory, fileprogress, link packs, import-media,
    /// …) and the per-profile UserDefaults entries. Sync logins live in the profile itself (no Keychain entries yet).
    func removeProfileData(_ id: UUID) {
        removeCatalogFile(profile: id)
        removeSyncQueue(profile: id)   // Welle L
        saver.settle(SaveQueue.progressKey(id))   // Phase 0b: no queued write may bring the block back
        let removed = ProfileBlocks.remove(profile: id, from: progressStore.storage)
        FusionKitStore.setStoredSettings(nil, for: id)
        CollectionLinkStore.setStoredLinks(nil, for: id)
        SearchHistoryStore.save(SearchHistory(), for: id)
        forgetNuvioProfile(id)   // plan_nuvio_konto T8: nuvio-<profile>.json and the in-memory state
        RemoteLog.info("speicher", "Profildaten entfernt · \(removed.count) Block/Blöcke")
    }

    func addProfile(name: String) {
        let p = Profile.makeDefault(name: name)
        stored.profiles.append(p)
        switchProfile(p.id)
    }

    func deleteProfile(_ id: UUID) {
        guard stored.profiles.count > 1, stored.profiles.contains(where: { $0.id == id }) else { return }
        guard storeState == .ready else {
            RemoteLog.info("speicher", "Profil nicht gelöscht: Profile nicht lesbar, Auswahl offen")
            return
        }
        // Phase 0a (finding 5): the profiles without it are saved first; its data goes only after that went through.
        // A failed save leaves the profile and its data as they were.
        let remaining: [Profile]
        // Phase 0b: its queued progress write lands first (else it would bring the block back); the delete writes
        // the profiles directly, in the queue's order, and replaces a queued profile save that is older.
        // If it fails, the queue brings the dropped save back; the serial moves only after the write went through.
        saver.settle(SaveQueue.progressKey(id))
        // Wave 2 task 6: every profile (the deleted one too, its entries go only after the write) is in the Keychain
        // before the remaining ones are written without secrets.
        let strip = mirrorSecrets()
        do {
            remaining = try saver.runNow(SaveQueue.profilesKey) {
                try store.delete(profile: id, from: stored, blocks: progressStore.storage, stripSecrets: strip).profiles.profiles
            }
            noteDirectProfileWrite()
        }
        catch { lastError = "Profil nicht gelöscht, Speichern fehlgeschlagen: \(error)"; return }
        stored.profiles = remaining
        removeProfileData(id)
        // Aktives Profil gelöscht: über den Profilwechsel (Cache leeren, Stand des neuen Profils lesen).
        // Review of Phase 0b: the keychain mirror follows the direct write at once in both cases. The profile switch
        // only queues its save; killed before that lands, the deleted profile's keys would stay in the keychain.
        mirrorSecrets()
        if stored.activeProfileID == id, let next = stored.profiles.first?.id { switchProfile(next) } else {
            noteProfileSizes(load: false)
        }
    }

    // MARK: Addons

    func installAddon(_ url: String) async {
        let scope = scopes.current
        do {
            let a = try await addons.install(manifestURL: url)
            // Task 3.1: into the profile it was asked for, even if another one is active by now.
            if scope.profile != profile.id { RemoteLog.info("profil", "Addon nach Profilwechsel ins vorige Profil übernommen") }
            update(profile: scope.profile) { p in
                p.addons.removeAll { $0.manifestURL == a.manifestURL }
                p.addons.append(a)
            }
            if scope.profile == profile.id { clearCatalogCache() } else { removeCatalogFile(profile: scope.profile) }
        } catch { lastError = "Addon nicht geladen: \(error)" }
    }

    // MARK: Import

    func importNuvio(from urlString: String) async {
        let scope = scopes.current   // Task 3.1: the import belongs to the profile it was asked for
        do {
            guard let url = URL(string: urlString) else { throw AddonError.invalidManifestURL(urlString) }
            let data = try await URLSessionFetcher().data(from: url)
            if scope.profile != profile.id { RemoteLog.info("profil", "Import nach Profilwechsel ins vorige Profil übernommen") }
            importNuvio(data: data, profile: scope.profile)
        } catch { lastError = "Import fehlgeschlagen: \(error)" }
    }

    /// `profile`: target profile by ID (Task 3.1); nil = the active one.
    func importNuvio(data: Data, profile id: UUID? = nil) {
        do { importNuvio(result: try NuvioImport.parse(data), profile: id) } catch { lastError = "Import fehlgeschlagen: \(error)" }
    }

    /// Wave F-o round 3: `refresh` (media of the last import of a stored link) → the fresh media addresses win, the
    /// user's own changes stay (`NuvioImport.refreshFolders`); nil → first import, only gaps are filled.
    func importNuvio(result r: NuvioImportResult, refresh previous: [String: FolderMedia]? = nil, profile id: UUID? = nil) {
        update(profile: id ?? profile.id) { p in
            for c in r.collections {
                if let i = p.collections.firstIndex(where: { $0.title == c.title }) {
                    p.collections[i].folders = previous.map {
                        NuvioImport.refreshFolders(p.collections[i].folders, fresh: c.folders, collection: c.title, previous: $0)
                    } ?? NuvioImport.mergeFolders(p.collections[i].folders, c.folders)
                } else { p.collections.append(c) }
            }
        }
    }

    /// Fertiges Paket oder anderes Collection-Objekt ins Profil übernehmen (falls noch nicht da).
    func addCollection(_ c: MediaCollection) {
        update { p in if !p.collections.contains(where: { $0.id == c.id }) { p.collections.append(c) } }
    }

    /// Welle F-l: Paket-Kacheln zeigen Standbild und Fokus-GIF aus einem Import des Nutzers (Nuvio/Fusion), sonst aus
    /// den Kachel-Dateien des Startseiten-Kits (zur Laufzeit geladen); Zuordnung nach Anbieter/Genre bzw. Name
    /// (`ReadyPackages.withArt`). Ohne Treffer bleibt die Symbol-Kachel. Keine Bilder aus dem Repo.
    func collection(_ id: String) -> MediaCollection? {
        _ = collectionsRevision   // observed: kit and link stores report their changes through it
        guard let c = profile.collections.first(where: { $0.id == id }) else { return FusionKitStore.shared.collection(id) }
        // Wave F-o round 2: imported preview packs fill video and still of imported tiles with the same title.
        guard id.hasPrefix("pkg.") else { return CollectionLinkStore.shared.enriched(c, profileRevision: profileRevision) }
        let kit = FusionKitStore.shared
        let stamp = PackageArtMemo.Stamp(profile: profileRevision, kit: kit.revision)
        let art = packageArt.collection(c, stamp: stamp) { PackageArtSource.userImports(profile.collections) + kit.artSources }
        // Build 5 device test 1 (item 6): an imported preview pack also gives the package tiles their focus videos.
        // Review M4: the pack fills only an empty video slot, but a video plays before a GIF (`TileMotion`), so on
        // a built-in tile the pack video beats a kit GIF. Intended: the user imports a pack to get videos on these
        // tiles. Imported kit/user tiles keep their own order (their own video or GIF is never replaced).
        return CollectionLinkStore.shared.enriched(art, profileRevision: profileRevision, kitRevision: kit.revision)
    }

    // MARK: Kataloge

    var tmdb: TMDBClient? {
        guard let k = profile.apiKeys["tmdb"], !k.isEmpty else { return nil }
        return TMDBClient(apiKey: k, language: profile.language == .de ? "de-DE" : "en-US")
    }

    /// `refresh`: Cache überspringen (Hintergrund-Erneuerung, AppModel+CatalogCache).
    func items(_ source: CatalogSource, refresh: Bool = false) async -> [MetaPreview] {
        await loadItems(source, refresh: refresh).items
    }

    /// Wie `items`, sagt aber zusätzlich, ob die Abfrage fehlschlug und ob der Stand aus dem Cache kam
    /// (Welle F-f: Reihe zeigt „Laden fehlgeschlagen – erneut versuchen“, Log je Reihe).
    func loadItems(_ source: CatalogSource, refresh: Bool = false) async -> CatalogLoad {
        if case .continueWatching = source.kind { return CatalogLoad(items: progress.continueWatching().map(\.item), fromCache: true) }
        if case .upcoming = source.kind { return CatalogLoad(items: await upcomingToday()) }   // eigener 6-h-Cache (AppModel+Upcoming)
        if !refresh { await awaitCatalogSnapshot() }   // Welle C-b: Plattenstand zuerst
        if !refresh, let c = cache[source.id] { refreshCatalogIfStale(source); return CatalogLoad(items: applySyncQueue(source, c), fromCache: true) }
        let generation = cache.generation
        let started = Date()   // Welle L: ab wann dieser Abruf den bestätigten Stand der Dienste sieht
        var out: [MetaPreview] = []
        do {
            switch source.kind {
            case .tmdbDiscover, .tmdbList, .tmdbCompany, .tmdbCollection:
                guard let tmdb else { return CatalogLoad(items: []) }
                out = try await tmdb.items(for: source)
            case .addon(let addonId, let catalogId, let type):
                // b5f: manifest id, or (widget exports) the addon on the stored host / any addon declaring the catalog.
                guard let hit = AddonCatalogResolver.resolve(profile.addons, addonId: addonId, catalogId: catalogId, type: type) else {
                    RemoteLog.info("katalog", "\(source.title): kein installiertes Addon mit Katalog \(type)/\(catalogId)")
                    return CatalogLoad(items: [])
                }
                out = try await addons.catalog(hit.addon, type: hit.type, id: catalogId)
            case .trakt(let user, let list):
                guard let trakt = trakt ?? traktPublic else { return CatalogLoad(items: []) }   // öffentliche Listen: Client ID reicht
                out = try await trakt.list(user: user, slug: list, token: await token("trakt"), limit: source.limit)
            case .watchlist:
                out = try await watchlistItems()
            case .continueWatching, .upcoming:
                out = []
            }
        } catch { RemoteLog.error("katalog", "\(source.title): \(error)"); return CatalogLoad(items: [], failed: true) }
        out = source.applyingLimit(out)
        RemoteLog.info("katalog", "\(source.title): \(out.count) Einträge")
        // Nach Profilwechsel/Leeren nicht mehr ablegen; leere Erneuerung überschreibt keine gefüllte Liste.
        // Welle L: eine leere Merkliste ist echt (letzter Titel entfernt) und überschreibt den alten Stand.
        var isWatchlist = false
        if case .watchlist = source.kind { isWatchlist = true }
        let keepFilled = refresh && !isWatchlist
        let stored = keepFilled ? cache.storeRefreshed(out, for: source.id, generation: generation)
                             : cache.store(out, for: source.id, generation: generation)
        if source.id == CatalogSource.watchlist.id { watchlistChanged() }
        scheduleCatalogSave()
        if stored, isWatchlist { noteWatchlistPull(startedAt: started) }   // Welle L
        return CatalogLoad(items: applySyncQueue(source, out))
    }

    /// Streams brauchen IMDb-IDs; TMDB-Einträge werden übersetzt.
    func imdbID(for m: MetaPreview) async -> String? {
        if m.id.hasPrefix("tt") { return m.id }
        guard m.id.hasPrefix("tmdb:"), let n = Int(m.id.dropFirst(5)), let tmdb else { return nil }
        let key = "\(m.type):\(n)"
        if let c = imdbCache[key] { return c }
        let id = try? await tmdb.imdbID(tmdbID: n, type: m.type == "series" ? .series : .movie)
        if let id { imdbCache[key] = id }
        return id
    }

    /// W3 task 6 (NET-02): the detail page's ID lookup. A `tmdb:` tile not looked up before asks TMDB once
    /// (`localized(tmdbID:)` carries the IMDb ID) and keeps both the ID and the texts (scope-checked); without an ID
    /// in that answer it falls back to the `external_ids` request. `imdbID(for:)` stays for prefetch and Nuvio.
    /// No ID: no texts either (the page shows no TMDB texts without an IMDb ID, as before). `failed`: TMDB could
    /// not be asked (error or timeout), so "no ID" is unknown rather than an answer; it is not cached (the next
    /// visit asks again). A cut-off request (page left) is no failure.
    func detailLookup(for m: MetaPreview) async -> (imdb: String?, localized: LocalizedMeta?, failed: Bool) {
        if m.id.hasPrefix("tt") { return (m.id, nil, false) }
        guard m.id.hasPrefix("tmdb:"), let n = Int(m.id.dropFirst(5)), let tmdb else { return (nil, nil, false) }
        let key = "\(m.type):\(n)"
        if let c = imdbCache[key] { return (c, nil, false) }
        let series = m.type == "series", scope = scopes.current
        var l: LocalizedMeta?
        do { l = try await tmdb.localized(tmdbID: n, series: series) } catch {
            // Final review F1: a failed or timed-out request gets no second one (it would double the wait for a
            // kept „Abspielen“ press); a cut-off one (page left) is no error.
            if AddonMetaFetch.isCancellation(error) || Task.isCancelled {
                RemoteLog.info("tmdb", "Übersetzung \(m.id): abgebrochen")
                return (nil, nil, false)
            }
            RemoteLog.error("tmdb", "Übersetzung \(m.id): \(error)")
            return (nil, nil, true)
        }
        var id = l?.imdbID
        // Only an answer without an IMDb ID falls back to the `external_ids` request.
        if id == nil {
            do { id = try await tmdb.imdbID(tmdbID: n, type: series ? .series : .movie) } catch {
                if AddonMetaFetch.isCancellation(error) || Task.isCancelled { return (nil, nil, false) }
                RemoteLog.error("tmdb", "external_ids \(m.id): \(error)")
                return (nil, nil, true)
            }
        }
        guard let id else { return (nil, nil, false) }
        imdbCache[key] = id
        guard let l else { return (id, nil, false) }
        RemoteLog.info("tmdb", "\(m.id) → \(id) · \(tmdb.language) · Titel \(l.name ?? "-") · Text \(l.overview == nil ? "nein" : "ja") · Logo \(l.logo == nil ? "nein" : "ja") · Freigabe \(l.certification ?? "-")")
        if !localizedCache.store(l, for: TextCacheKey(imdb: id, language: tmdb.language), from: scope, current: scopes.current) {
            RemoteLog.info("profil", "Ergebnis verworfen (Epoche) · tmdb \(id)")
            return (id, nil, false)
        }
        return (id, l, false)
    }

    /// plan_nuvio_konto T9: like `imdbID(for:)`, but tells "no IMDb id" (counted, given up after a few answers)
    /// from "could not ask" (offline, no TMDB key: tried again next pass) for the Nuvio pass.
    func nuvioIMDbLookup(for m: MetaPreview) async -> NuvioIDLookup {
        if m.id.hasPrefix("tt") { return .found(m.id) }
        guard m.id.hasPrefix("tmdb:"), let n = Int(m.id.dropFirst(5)) else { return .notFound }
        guard let tmdb else { return .unavailable }
        let key = "\(m.type):\(n)"
        if let c = imdbCache[key] { return .found(c) }
        do {
            guard let id = try await tmdb.imdbID(tmdbID: n, type: m.type == "series" ? .series : .movie),
                  id.hasPrefix("tt") else { return .notFound }
            imdbCache[key] = id
            return .found(id)
        } catch {
            // Review 3, finding 4: TMDB answers through `HTTPClientFetcher` (`AddonError.http(404)`), not `APIError`.
            return NuvioIDLookup.of(error: error)
        }
    }

    /// TMDB-ID → IMDb-ID (ändert sich nicht; spart die Nachfrage bei jedem Vorladen/Öffnen).
    @ObservationIgnored private var imdbCache: [String: String] = [:]

    /// Welle E-a: IMDb-ID ohne Netzabfrage (IMDb-ID selbst oder schon nachgeschlagen), sonst nil.
    func cachedIMDbID(for m: MetaPreview) -> String? {
        if m.id.hasPrefix("tt") { return m.id }
        guard m.id.hasPrefix("tmdb:"), let n = Int(m.id.dropFirst(5)) else { return nil }
        return imdbCache["\(m.type):\(n)"]
    }

    /// Welle E-a: Cinemeta + Metadaten-Addon (Bilder, Bewertung) + TMDB-Texte, zusammengeführt in AppModel+MetaAddon.
    /// DET-04: a title already merged in this scope comes from `mergedMetaCache` without network (hero, source list
    /// and track panel share it); otherwise the merge runs and a complete result is remembered.
    /// `log`: the cache hit line (`Meta aus Cache`); only the detail page asks for it (final review F3).
    func meta(type: String, imdb: String, log: Bool = false) async -> MetaDetail? {
        if let c = cachedMeta(type: type, imdb: imdb, log: log) { return c }
        return await mergedMetaRemembering(type: type, imdb: imdb)
    }

    /// DET-04: merged metadata per profile scope, language and "Addon-Bilder" setting (6 h, 100 titles, memory only).
    @ObservationIgnored var mergedMetaCache = MergedMetaCache()
    /// W3 (DET-01): running Cinemeta requests per type, ID and scope epoch; the detail page's base stage and the
    /// merge share one request.
    @ObservationIgnored var baseMetaFlights: [String: Task<AddonMetaFetch.Base, Never>] = [:]

    /// Task 3.1 (A-A-12, A-B-2): keyed by (IMDb ID, language), bounded, bound to the scope (a profile switch,
    /// language or addon change starts empty; a late answer of an older scope is not stored).
    @ObservationIgnored private var localizedCache = ScopedCache<TextCacheKey, LocalizedMeta>(limit: 300)
    @ObservationIgnored private var localizedFlights: [String: Task<SharedLookup<LocalizedMeta>, Never>] = [:]
    @ObservationIgnored private var seasonCache = ScopedCache<TextCacheKey, [Int: LocalizedEpisode]>(limit: 100)

    /// W3 (DET-01): the TMDB texts of an earlier request in this scope and language, without network; nil = ask.
    /// The key does not depend on `series` (same as `localized`).
    func cachedLocalized(imdb: String, series: Bool) -> LocalizedMeta? {
        guard let tmdb else { return nil }
        return localizedCache.value(for: TextCacheKey(imdb: imdb, language: tmdb.language), in: scopes.current)
    }

    /// TMDB in Profilsprache (Titel, Text, Poster, Logo, FSK); nil ohne TMDB-Key.
    func localized(imdb: String, series: Bool) async -> LocalizedMeta? {
        guard let tmdb else { RemoteLog.info("tmdb", "kein TMDB-Key – keine Übersetzung"); return nil }
        let scope = scopes.current
        if let c = localizedCache.value(for: TextCacheKey(imdb: imdb, language: tmdb.language), in: scope) { return c }
        // Wave F-p: the detail page asks in parallel to the meta, which asks too: one request, both wait for it.
        // Task 3.1: a request of an older epoch or another language is never joined.
        let key = "\(series ? "s" : "m"):\(imdb):\(tmdb.language):\(scope.epoch)"
        if let t = localizedFlights[key] {
            // R1/R2: joined a request that failed (timeout, network): ask once more, as the former second call did.
            // No match, no key or an unreadable answer stay as they are (no second lookup, no second log line).
            let o = await t.value
            return o.retriesOnJoin ? await fetchLocalized(imdb: imdb, series: series, tmdb: tmdb, scope: scope).value : o.value
        }
        let t = Task { await fetchLocalized(imdb: imdb, series: series, tmdb: tmdb, scope: scope) }
        localizedFlights[key] = t
        let o = await t.value
        localizedFlights[key] = nil
        return o.value
    }

    private func fetchLocalized(imdb: String, series: Bool, tmdb: TMDBClient, scope: ProfileScope) async -> SharedLookup<LocalizedMeta> {
        do {
            guard let id = try await tmdb.tmdbID(imdb: imdb, series: series) else {
                RemoteLog.info("tmdb", "\(imdb): kein TMDB-Treffer (\(series ? "tv" : "movie"))"); return .none
            }
            guard let l = try await tmdb.localized(tmdbID: id, series: series) else {
                RemoteLog.info("tmdb", "\(imdb) → \(id): Antwort unlesbar"); return .none
            }
            RemoteLog.info("tmdb", "\(imdb) → \(id) · \(tmdb.language) · Titel \(l.name ?? "-") · Text \(l.overview == nil ? "nein" : "ja") · Logo \(l.logo == nil ? "nein" : "ja") · Freigabe \(l.certification ?? "-")")
            if !localizedCache.store(l, for: TextCacheKey(imdb: imdb, language: tmdb.language), from: scope, current: scopes.current) {
                RemoteLog.info("profil", "Ergebnis verworfen (Epoche) · tmdb \(imdb)")
            }
            return .found(l)
        } catch { RemoteLog.error("tmdb", "Übersetzung \(imdb): \(error)"); return .failed }
    }

    /// Folgennamen/-texte einer Staffel in Profilsprache.
    func localizedSeason(imdb: String, season: Int) async -> [Int: LocalizedEpisode] {
        guard let tmdb else { return [:] }
        let scope = scopes.current, key = TextCacheKey(imdb: imdb, language: tmdb.language, season: season)
        if let c = seasonCache.value(for: key, in: scope) { return c }
        guard let id = await localized(imdb: imdb, series: true)?.tmdbID,
              let eps = try? await tmdb.season(tmdbID: id, season: season) else { return [:] }
        if !seasonCache.store(eps, for: key, from: scope, current: scopes.current) {
            RemoteLog.info("profil", "Ergebnis verworfen (Epoche) · Staffel \(imdb):\(season)")
        }
        return eps
    }

    /// Wave F-k R2: who asks. `.page` = detail page, source list, player, background renewal.
    enum StreamCaller { case page, focusPrefetch, visiblePrefetch }

    /// `revalidate`: Cache überspringen (Hintergrund-Erneuerung, AppModel+StreamRevalidate).
    /// Wave F-k R2 `caller`: results of the visible-tile prefetch are the weak cache tier (`StreamCacheTiers`, go
    /// first, until a page or the focus prefetch uses them); a page's own search pauses new visible-tile starts.
    func streams(type: String, id: String, revalidate: Bool = false,
                 caller: StreamCaller = .page) async -> [(addon: String, stream: StreamItem)] {
        // Detailseite holt vorab (für die Technik-Plaketten), die Quellenliste nutzt das Ergebnis.
        // Welle C-b: frisch → direkt; veraltet → sofort zeigen + im Hintergrund erneuern; abgelaufen → neu laden.
        if !revalidate, let c = streamCache[id], case let list = usableStreams(id: id, c), !list.isEmpty,
           let fresh = streamCacheHit(type: type, id: id, at: c.at, caller: caller) {
            RemoteLog.info("streams", "\(id): Cache-Treffer\(fresh ? "" : " (veraltet, Erneuerung läuft)")\(StreamPrefetcher.shared.wasPrefetched(id) ? " (vorgeladen)" : "") · \(list.count) Quellen")
            if caller != .visiblePrefetch { streamTiers.keep(id) }
            return list
        }
        // Welle D-b (M1): Profil und Stand beim Start merken; nach einem Profilwechsel kein Ergebnis des alten Profils
        // ablegen oder an einen Aufrufer geben.
        let owner = profile.id, epoch = streamTasks.currentEpoch
        if caller == .page { StreamPrefetcher.shared.pageSearchBegan() }
        defer { if caller == .page { StreamPrefetcher.shared.pageSearchEnded(self) } }
        if let t = streamTasks[id] {
            RemoteLog.info("streams", "\(id): wartet auf laufende Abfrage\(StreamPrefetcher.shared.isRunning(id) ? " (Vorladen)" : "")")
            if caller != .visiblePrefetch { streamTiers.keep(id) }
            let list = await t.value
            if caller != .visiblePrefetch { streamTiers.keep(id) }
            return profile.id == owner ? list : []
        }
        // Weak only if there is no usable strong entry to renew (R3, m-R2-1: an expired one does not count).
        streamTiers.searchStarted(id, visiblePrefetch: caller == .visiblePrefetch,
                                  hasUsableEntry: streamCache[id].map { RevalidationPolicy.streams.isUsable(storedAt: $0.at) } ?? false)
        let task = Task { () -> [(addon: String, stream: StreamItem)] in
            // Welle C-a: Zeitgrenze und Status je Addon; `failed` = Addons mit Fehler oder Zeitüberschreitung.
            let search = await searchAddons(type: type, id: id, owner: owner, epoch: epoch)
            let all = search.results
            RemoteLog.info("streams", "\(type) \(id): " + all.map { "\($0.addon.manifest.name)=\($0.streams.count)" }.joined(separator: ", "))
            guard searchStillCurrent(owner: owner, epoch: epoch) else {
                RemoteLog.info("streams", "\(id): Profil gewechselt, Ergebnis der alten Suche verworfen")
                return []
            }
            // Rohergebnis aller Addons leer (fehlgeschlagene fehlen in `all`, zählen also als leer). Bewusst vor dem
            // Filtern auf abspielbare Quellen. Task 3.7 (A-A-4): one title without sources is normal; only several
            // different titles in a row pause the prefetch (`EmptyPause`). No addon asked: does not count.
            noteSearchOutcome(id: id, raw: all, failed: search.failed)
            // Task 3.6 (A-A-9): entries, answered and failed carry the unique label per installation (`AddonIdentity`).
            let labels = AddonIdentity.labels(profile.addons)
            let label = { (a: InstalledAddon) in labels[a.instanceID] ?? a.manifest.name }
            let labelled = all.map { (addon: label($0.addon), streams: $0.streams) }
            // Build 4 follow-up S3: filter the playable entries, parse them and compute the badge values off the main
            // thread (the home page stuttered while sources of visible tiles arrived). The main thread only merges.
            let prepared = await Task.detached(priority: Task.currentPriority) { PreparedStreams(labelled) }.value
            // The hop above is a suspension point: a profile switch in between drops the result like the check above.
            guard searchStillCurrent(owner: owner, epoch: epoch) else {
                RemoteLog.info("streams", "\(id): Profil gewechselt, Ergebnis der alten Suche verworfen")
                return []
            }
            // Welle C-b: Addons ohne Antwort behalten ihre alten Einträge; leer ersetzt keinen Stand.
            return storeStreams(id: id, prepared: prepared, answered: Set(all.map { label($0.addon) }), failed: search.failed)
        }
        let ticket = streamTasks.begin(id, task)
        let list = await task.value
        streamTasks.finish(id, ticket)
        return profile.id == owner ? list : []
    }

    /// Nur der Cache, ohne Abfrage: erlaubt Technik-Plaketten schon im ersten Bild der Detailseite.
    func cachedStreams(id: String) -> [(addon: String, stream: StreamItem)]? {
        guard let c = streamCache[id], RevalidationPolicy.streams.isUsable(storedAt: c.at) else { return nil }
        let list = usableStreams(id: id, c)
        return list.isEmpty ? nil : list
    }

    /// Welle C-b M-A: behaltene Einträge auch beim Lesen nach der letzten Antwort ihres Addons begrenzen.
    func usableStreams(id: String, _ c: (at: Date, list: [(addon: String, stream: StreamItem)])) -> [(addon: String, stream: StreamItem)] {
        StreamListMerge.usable(c.list, fetchedAt: streamAddonFetchedAt[id] ?? [:], storedAt: c.at,
                               maxAge: RevalidationPolicy.streams.usableFor)
    }

    /// Welle C-b: nicht privat, damit AppModel+StreamRevalidate den Stand lesen kann.
    @ObservationIgnored var streamCache: [String: (at: Date, list: [(addon: String, stream: StreamItem)])] = [:]
    /// Welle D-b (M1): laufende Abfragen je ID; `reset()` beim Profilwechsel.
    @ObservationIgnored var streamTasks = TaskSlots<[(addon: String, stream: StreamItem)]>()
    /// Welle D-b (M3): IDs, deren Stand lückenhaft abgelegt wurde (ein Addon ohne Antwort).
    @ObservationIgnored var streamPartial: Set<String> = []
    /// Welle C-b: Abrufzeitpunkt je Addon im Stand von `streamCache[id]` (behaltene Einträge laufen nach ihm ab).
    @ObservationIgnored var streamAddonFetchedAt: [String: [String: Date]] = [:]
    /// Build 4 follow-up S3: rate-limited log line for slow stores of a search result on the main thread.
    @ObservationIgnored private var streamStoreCost = StreamStoreCost()
    /// Wave F-k R2: cache entries from the visible-tile prefetch (weak tier, evicted first) and running searches
    /// started by it that no page or focus prefetch has joined yet (`StreamCacheTierMarks`).
    @ObservationIgnored private(set) var streamTiers = StreamCacheTierMarks()
    /// Leeres/fehlgeschlagenes Ergebnis: bis dahin kein Vorladen dieser ID (die Detailseite fragt trotzdem).
    @ObservationIgnored private(set) var streamEmptyUntil: [String: Date] = [:]
    /// Task 3.7 (A-A-4): empty searches of different titles in a row; from 3 in 60 s the prefetch pauses.
    @ObservationIgnored private(set) var emptyPause = EmptyPause()
    /// Start of the prefetch pause after „alle Addons leer“ (vermutlich Ratenbegrenzung), nil = none. Only the
    /// prefetch consults it (`StreamPrefetcher.allowed`, renewals started by it), never the search of an open page.
    var streamsAllEmptyAt: Date? { emptyPause.pausedAt }

    /// Task 3.7 (A-A-4): count the raw result of a finished search (before the filter on playable sources).
    /// Hits end the streak and a running pause; every asked addon empty or failed counts as one empty title;
    /// no addon asked (none serves type/ID) counts as nothing.
    func noteSearchOutcome(id: String, raw: [(addon: InstalledAddon, streams: [StreamItem])], failed: Set<String>) {
        let now = Date()
        if raw.contains(where: { !$0.streams.isEmpty }) {
            if emptyPause.recordHit(now: now) { RemoteLog.info("prefetch", "Pause aufgehoben: \(id) hat Quellen") }
            return
        }
        guard !raw.isEmpty || !failed.isEmpty else { return }
        if emptyPause.recordEmpty(id: id, now: now) {
            RemoteLog.info("prefetch", "Vorladen pausiert \(Int(StreamPrefetcher.allEmptyPause)) s: \(EmptyPause.titles) Titel ohne Quellen in \(Int(EmptyPause.window)) s (zuletzt \(id))")
        }
    }

    /// MDBList-Bewertungen (nil ohne Key oder ohne Treffer).
    func ratings(imdb: String, series: Bool) async -> ExternalRatings? {
        await ratingsAnswer(imdb: imdb, series: series)?.ratings
    }

    /// Wie `ratings`, mit `definitive == false` bei Zeitüberschreitung/Fehler/Pause; nil ohne Key.
    func ratingsAnswer(imdb: String, series: Bool) async -> MDBList.Answer? {
        guard let k = profile.apiKeys["mdblist"], !k.isEmpty else { return nil }
        return await RatingsStore.shared.answer(imdb: imdb, series: series, apiKey: k)
    }

    // MARK: Handy-Eingabe

    /// Task 1.4: `GET /export` – all profiles without keys, sync logins and the access part of addon addresses.
    /// Task 2.4: backup version 2 (profiles, progress, kit settings, collection links, device settings). The profile
    /// keys stay at the top level, so build 249/250 and Build 1 still restore the profiles from it.
    func backupData() -> Data { (try? makeBackup(includeSecrets: false)) ?? Data() }

    /// Task 2.4: the complete backup; without secrets the profiles go through `withoutSecrets` (Task 1.4).
    func makeBackup(includeSecrets: Bool) throws -> Data {
        // Fix round 1: the plain export goes through `Backup.withoutSecrets` (profiles, URLs in progress, custom kit
        // sources and links scrubbed or left out, no remote log receiver); the sealed backup keeps everything.
        let s = stored
        var b = Backup(profiles: s, device: device)
        for p in s.profiles {
            let book: ProgressBook? = p.id == profile.id ? progress : progressStore.load(profile: p.id, settling: saver)
            if let book, !book.entries.isEmpty {
                b.progress[p.id] = book
            }
            if let k = FusionKitStore.storedSettings(p.id) { b.fusionKits[p.id] = k }
            if let l = CollectionLinkStore.storedLinks(p.id) { b.collectionLinks[p.id] = l }
        }
        return try (includeSecrets ? b : b.withoutSecrets()).encoded()
    }

    /// Task 2.4: everything cached for the old profile set is dropped after a restore: catalog caches, the kit and
    /// link state of the active profile. Task 3.1: a new epoch (texts, hero data, late results of running tasks),
    /// the source state of the old addon set goes (A-A-8). A running token renewal is forgotten but not cancelled:
    /// it writes its token by ID only into a profile that still holds the renewed one (S-4).
    func profileScopeChanged() {
        clearCatalogCache()
        if scopes.current.profile == profile.id { scopes.bump() } else { scopes.advance(to: profile.id) }
        resetStreamState()
        HeroDetailsCache.all.removeAll(); AddonMetaCache.reset(); HomePosterPrefetcher.shared.reset()
        traktRefresh.reset()
        FusionKitStore.shared.profileScopeChanged()
        CollectionLinkStore.shared.profileScopeChanged(self)
    }

    /// Task 1.4: the full backup sealed under a fresh 12-character code (only after „Erlauben“ on the TV); the code is shown
    /// on the TV and never sent to the phone.
    func sealedBackup() -> (file: Data, code: String)? {
        guard storeState == .ready else { lastError = Self.backupLockedText; return nil }
        let code = BackupCrypto.makeCode()
        do {
            let plain = try makeBackup(includeSecrets: true)
            let file = try BackupCrypto(cipher: CryptoKitBackupCipher()).seal(plain, code: code)
            return (file, code)
        } catch { lastError = "Sicherung nicht verschlüsselt: \(error)"; return nil }
    }

    /// Task 1.4: opens a sealed backup with the code typed on the TV; nil (and a message) for a wrong code.
    /// Final review: on failure `data` is nil and `problem` the German reason; the phone card shows it and stays open.
    func openSealedBackup(_ file: Data, code: String) -> (data: Data?, problem: String?) {
        do { return (try BackupCrypto(cipher: CryptoKitBackupCipher()).open(file, code: code), nil) } catch {
            let problem: String
            switch error as? BackupCryptoError {
            case .some(.invalidCode): problem = "Sicherung nicht geöffnet: Der Code hat 12 Zeichen in drei Vierergruppen, zum Beispiel K7QM-2XPA-9DRT."
            case .some(.unsupportedVersion(_)): problem = "Sicherung nicht geöffnet: Sie stammt aus einer neueren Version der App."
            case .some(.unsupportedCode(_)): problem = "Sicherung nicht geöffnet: Diese Datei nutzt ein Code-Verfahren, das diese Version nicht liest. Bitte eine neue Sicherung anlegen."
            default: problem = "Sicherung nicht geöffnet: Code falsch oder Datei beschädigt. Code prüfen und erneut „Erlauben“."
            }
            return (nil, problem)
        }
    }

    static let backupLockedText = "Die Profile sind gerade nicht lesbar. Sichern und Wiederherstellen über das Handy gehen erst wieder, wenn hier eine Fassung geladen oder neu angefangen wurde."

    func apply(_ commands: [PhoneCommand]) async {
        RemoteLog.info("handy", "Befehle: " + commands.map { c -> String in
            switch c {
            case .addAddon(let u): return "addon \(URL(string: u)?.host ?? "?")"
            case .setKey(let s, _): return "key \(s)"
            case .importNuvioURL: return "nuvio-url"
            case .importNuvioJSON: return "nuvio-json"
            case .addTMDBLink(let l): return "link \(l)"
            case .importBackup: return "backup"
            case .importFusionURL: return "kit-url"
            case .moveRow, .removeRow, .deleteRow, .restoreRow, .addRow: return "startseite"
            case .setRatingIconSet: return "icon-satz"   // Welle F-a
            case .importCollectionLink(let u): return "collection-link \(URL(string: u)?.host ?? "?")"   // wave F-o round 2
            case .importCollectionCode: return "collection-code"
            case .exportSecrets: return "sicherung-verschlüsselt"
            case .look(let l): return "aussehen \(l.overrides.count) abweichungen"   // Task 4.3
            case .nuvioSignIn: return "nuvio-anmeldung"   // kind only, never the e-mail or password
            }
        }.joined(separator: ", "))
        let noticeBefore = notice
        for c in commands {
            switch c {
            case .addAddon(let u): await installAddon(u)
            case .setKey(let s, let v):
                update { $0.apiKeys[s] = v }
                // Pi-Adresse für „App aktualisieren“ und Fern-Log-Geheimnis betreffen keine Katalog-/Quellendaten.
                if s != AtvloadlyAddress.key && s != LogSignature.secretKey { clearCatalogCache() }
            case .importNuvioURL(let u): await importNuvio(from: u)
            case .importNuvioJSON(let d): importNuvio(data: d)
            case .addTMDBLink(let l):
                if let s = TMDBLink.source(from: l) ?? TraktLink.source(from: l) { addHomeRow(.list(s), style: .poster, via: "Handy-Link") }
                else { lastError = "Link nicht erkannt: \(l)" }
            case .importBackup(let d):
                // Task 1.4: while the stored profiles are unreadable the phone restores nothing (ProfileRecoveryView decides);
                // a sealed file arrives here already opened (PhoneServer.answer).
                guard storeState == .ready else { lastError = Self.backupLockedText; continue }
                guard !BackupCrypto.isSealed(d) else { lastError = "Verschlüsselte Sicherung: bitte den Code am Fernseher eingeben."; continue }
                do {
                    let before = stored.profiles.map(\.id)
                    // Task 2.4: version 2 (with progress, kits, links, device) or an old plain profile backup.
                    let (read, report) = try Backup.decodeReporting(d)
                    // Phase 0a (finding 3): a plain export restored on this TV gets back what it could not carry
                    // (pictures and last sources of progress entries, custom kit sources, links that are not public).
                    var localBooks: [UUID: ProgressBook] = [:], localKits: [UUID: Data] = [:], localLinks: [UUID: Data] = [:]
                    for p in stored.profiles {
                        localBooks[p.id] = p.id == profile.id ? progress : progressStore.load(profile: p.id, settling: saver)
                        localKits[p.id] = FusionKitStore.storedSettings(p.id)
                        localLinks[p.id] = CollectionLinkStore.storedLinks(p.id)
                    }
                    let backup = read.keepingLocalDetail(progress: localBooks, fusionKits: localKits, collectionLinks: localLinks)
                    // Final review: like the load line, paths only (a backup from a newer build).
                    if !report.isEmpty { RemoteLog.info("speicher", "Import · ignoriert: \(report.ignored.joined(separator: ", "))") }
                    // Task 3.9 (user decision 24.11.): a backup without keys keeps the keys, logins and remote-log
                    // secret of profiles that already exist here (same ID; Keychain fills gaps); a new ID gets none.
                    // A backup that carries keys keeps its own values.
                    let (withKeys, keptKeys) = backup.profiles.keepingSecrets(from: stored.profiles, store: secrets)
                    let (restored, expired) = withKeys.droppingExpiredTokens()
                    // Phase 0a (finding 4): profiles of this TV the backup does not contain (created later, or
                    // unreadable in it) stay with their data; only an untouched default profile gives way.
                    let imported = restored.keepingLocalProfiles(from: stored) { id in
                        !(localBooks[id]?.entries.isEmpty ?? true) || localKits[id] != nil || localLinks[id] != nil
                    }
                    let keptProfiles = imported.profiles.count - restored.profiles.count
                    // Fix round 2: saved directly, so the cleanup below runs only after the restored profiles are
                    // stored (a failed save ends in the catch: nothing is removed).
                    // Phase 0b: directly, in the save queue's order; a queued profile save is older and is dropped.
                    try saver.runNow(SaveQueue.profilesKey) { try store.save(imported) }
                    noteDirectProfileWrite()
                    stored = imported
                    if keptKeys > 0 { RemoteLog.info("speicher", "Sicherung ohne Schlüssel: \(keptKeys) Profil(e) behalten ihre Schlüssel oder Addon-Adressen") }
                    if keptProfiles > 0 { RemoteLog.info("speicher", "Sicherung: \(keptProfiles) Profil(e) dieses Geräts fehlen in der Sicherung und bleiben") }
                    // Task 2.2 write rule also after a restore (Keychain follows the saved profiles). Wave 2 task 6: the
                    // restore was written with its secrets; once v2 holds them, a queued save writes it stripped.
                    if mirrorSecrets() { save() }
                    for gone in ProfileBlocks.removedByRestore(before: before, after: imported.profiles.map(\.id)) {
                        removeProfileData(gone)
                    }
                    // Parts of version 2 overwrite only what the backup contains; a version 1 file leaves them as they are.
                    var progressFailures = 0
                    for (id, book) in backup.progress where backup.profileIDs.contains(id) {
                        do { try saver.runNow(SaveQueue.progressKey(id)) { _ = try progressStore.save(book, profile: id) } }
                        catch {
                            progressFailures += 1
                            RemoteLog.error("speicher", "Sicherung: Fortschritt eines Profils nicht gespeichert: \(error)")
                        }
                    }
                    // plan_nuvio_konto T8: a replaced book is pulled from scratch (profile choice and outbox stay).
                    resetNuvioCursors(for: backup.progress.keys.filter { backup.profileIDs.contains($0) })
                    for (id, k) in backup.fusionKits where backup.profileIDs.contains(id) { FusionKitStore.setStoredSettings(k, for: id) }
                    for (id, l) in backup.collectionLinks where backup.profileIDs.contains(id) { CollectionLinkStore.setStoredLinks(l, for: id) }
                    // Picture and sound come back; the remote log switch and receiver stay as set on this TV (SEC-2).
                    if let dev = backup.device {
                        updateDevice { $0.audioShaping = dev.audioShaping; $0.displayMode = dev.displayMode }
                    }
                    removeCatalogFiles(profiles: before + stored.profiles.map(\.id))
                    profileScopeChanged()
                    progress = loadProgress(profile.id)
                    RemoteLog.info("speicher", "Sicherung v\(backup.backupVersion) eingespielt · \(backup.progress.count) Fortschritt, \(backup.fusionKits.count) Kits, \(backup.collectionLinks.count) Links" + (expired > 0 ? " · \(expired) abgelaufene Anmeldung(en) entfernt" : ""))
                    if progressFailures > 0 { lastError = "Sicherung eingespielt, aber der Fortschritt von \(progressFailures) Profil(en) wurde nicht gespeichert." }
                } catch { lastError = "Sicherung ungültig: \(error)" }
            case .importFusionURL(let u): await importFusionKit(from: u)
            case .moveRow, .removeRow, .deleteRow, .restoreRow, .addRow: applyHome([c])   // Welle F-e; PhoneServer übernimmt sie sonst schon vorab
            case .setRatingIconSet(let u): setRatingIconSet(u)   // Welle F-a (Views/Settings/SourceSettingsRows.swift)
            case .importCollectionLink(let u): await CollectionLinkStore.shared.importLink(u, model: self)   // wave F-o round 2
            case .importCollectionCode(let d): await CollectionLinkStore.shared.importCode(d, model: self)
            case .exportSecrets: break   // PhoneServer.answer seals the file after „Erlauben“
            case .nuvioSignIn(let email, let password):
                // plan_nuvio_konto T8: the two values end with this call (AppModel+Nuvio); never logged or kept.
                await nuvioSignIn(email: email, password: password)
            case .look(let l):
                // Task 4.3 (controller ruling): the look goes onto the active profile, and the old fields it maps to
                // are written too, so the views that still read `appearance`/`player` show it today (PlayerCore).
                update { $0.applyImportedLook(l) }
                let n = LookPreset.baselineDeviationCount(l)   // Task 4.5-base: same count as the settings row
                notice = "Aussehen übernommen · \(n) " + (n == 1 ? "Abweichung" : "Abweichungen")
            }
        }
        // An import's own result line ("Import: 3 Reihen, …") stays.
        if lastError == nil, notice == noticeBefore { notice = "\(commands.count) Eingabe(n) vom Handy übernommen." }
    }
}

// MARK: Hero (Startseite)

extension AppModel {
    /// Folien des Hero: Einträge der Hero-Quellreihe über den Reihen-Loader (gleicher Cache), höchstens 8.
    func heroItems(for row: HomeRow) async -> [MetaPreview] {
        guard case .list(let s) = row.content else { return [] }
        return Array(await homeRowItems(s).items.prefix(8))   // Welle F-f: dieselbe Ladung wie die Reihe
    }

    /// Eintrag mit IMDb-ID, damit Weiterschauen direkt Cinemeta/Streams nutzen kann.
    func progressItem(_ m: MetaPreview, imdb: String, meta: MetaDetail?) -> MetaPreview {
        MetaPreview(id: imdb, type: m.type, name: m.name, poster: meta?.poster ?? m.poster,
                    background: meta?.background ?? m.background, logo: meta?.logo, description: meta?.description ?? m.description,
                    releaseInfo: meta?.releaseInfo ?? m.releaseInfo, imdbRating: m.imdbRating)
    }

    func moviePlayRequest(_ m: MetaPreview, imdb: String, meta: MetaDetail?, resumeLastSource: Bool) -> PlayRequest {
        PlayRequest(type: "movie", id: imdb, title: m.name, item: progressItem(m, imdb: imdb, meta: meta),
                    runtimeMinutes: parseRuntimeMinutes(meta?.runtime), resumeLastSource: resumeLastSource)
    }

    /// „Abspielen“ im Hero, wie Weiterschauen: Film mit gemerkter Quelle (sonst Quellenliste),
    /// Serie mit der nächsten offenen Folge, sonst S1F1. Metadaten/Folgen werden erst hier geladen.
    func quickPlayRequest(for m: MetaPreview) async -> PlayRequest? {
        guard let imdb = await imdbID(for: m) else { return nil }
        let series = m.type == "series"
        let detail = await self.meta(type: series ? "series" : "movie", imdb: imdb)
        guard series else { return moviePlayRequest(m, imdb: imdb, meta: detail, resumeLastSource: true) }
        let regular = EpisodeRef.list(from: detail?.videos ?? [])
        let n = progress.nextOpenEpisode(seriesID: imdb, in: regular)
        // Task 3.5 fix 1 (W-B-10): an open special plays with the specials in its list (up-next to the next special).
        let eps = EpisodeRef.includesSpecials(playingSeason: n.season)
            ? EpisodeRef.list(from: detail?.videos ?? [], includeSpecials: true) : regular
        return PlayRequest(type: "series", id: "\(imdb):\(n.season):\(n.episode)", title: EpisodeTitle.text(name: m.name, season: n.season, episode: n.episode),
                           item: progressItem(m, imdb: imdb, meta: detail), season: n.season, episode: n.episode,
                           episodes: eps, resumeLastSource: true)
    }
}

// Task 7: Zustand des Quellen-Caches für das Vorladen (StreamPrefetcher) – liest die privaten Caches oben.
extension AppModel {
    enum StreamCacheState { case cached, running, emptyRecently, missing }

    /// Wave F-k R3 (I-R2-1): the focus rests on this title. A weak entry or running search of the visible-tile
    /// prefetch becomes strong, so later visible tiles do not push out what the detail page most likely needs next.
    func keepStream(id: String) { streamTiers.keep(id) }

    func streamCacheState(id: String) -> StreamCacheState {
        let now = Date()
        if let c = streamCache[id], RevalidationPolicy.streams.isUsable(storedAt: c.at, now: now) {
            // Welle D-b (M3): veralteter, lückenhafter Stand zählt fürs Vorladen nicht als vollständig gecacht.
            guard partialNeedsRefresh(id: id, now: now) else { return .cached }
            return streamTasks[id] != nil ? .running : .missing
        }
        if streamTasks[id] != nil { return .running }
        if let u = streamEmptyUntil[id], u > now { return .emptyRecently }
        return .missing
    }

    /// Ergebnis ablegen (`StreamCacheUpdate`): Treffer in den Cache (`RevalidationPolicy.streams`; abgelaufene raus,
    /// höchstens 40: Einträge sichtbarer Kacheln zuerst raus, dann die ältesten), Addons mit Fehler/Zeitüberschreitung
    /// behalten ihre alten Einträge, ein lückenhaftes Ergebnis ist nur kurz frisch. Leer (auch nach dem Behalten):
    /// 120 s als „leer“ merken, ein vorhandener Stand bleibt unverändert. Die Pause nach „alle Addons leer“ hebt schon das
    /// Rohergebnis mit Treffern auf (Task 3.7, `noteSearchOutcome`).
    /// Rückgabe: der abgelegte Stand (leer bei leerem Ergebnis).
    /// Build 4 follow-up S3: `prepared` was filtered and parsed off the main thread; the time spent here (merge, badge
    /// values, notifying the tiles) is logged from 8 ms on (`StreamStoreCost`).
    fileprivate func storeStreams(id: String, prepared: PreparedStreams,
                                  answered: Set<String>, failed: Set<String>) -> [(addon: String, stream: StreamItem)] {
        let started = ProcessInfo.processInfo.systemUptime
        let fresh = prepared.list
        let now = Date()
        streamEmptyUntil = streamEmptyUntil.filter { $0.value > now }
        switch StreamCacheUpdate.apply(fresh: fresh, answered: answered, failed: failed, previous: streamCache[id],
                                       previousFetchedAt: streamAddonFetchedAt[id] ?? [:], now: now) {
        case .keepPrevious:
            streamTiers.searchDropped(id)
            streamEmptyUntil[id] = now.addingTimeInterval(Self.emptyStreamsTTL)
            return []
        case let .store(at, list, fetchedAt):
            if list.count != fresh.count {
                RemoteLog.info("streams", "\(id): \(list.count - fresh.count) Quellen ohne Antwort ihres Addons aus dem alten Stand behalten")
            }
            if at != now {
                RemoteLog.info("streams", "\(id): Ergebnis lückenhaft → nur \(Int(AddonSearch.partialCacheSeconds)) s frisch")
            }
            streamEmptyUntil[id] = nil
            streamCache = streamCache.filter { RevalidationPolicy.streams.isUsable(storedAt: $0.value.at, now: now) }
            streamCache[id] = (at, list)
            // Wave F-k R2: visible-tile results are the weak tier and go first; focus/page entries are never pushed
            // out by them (`StreamCacheTiers`).
            for k in streamTiers.stored(id, storedAt: streamCache.mapValues { $0.at }, limit: StreamPrefetcher.cacheLimit) {
                streamCache[k] = nil
            }
            streamAddonFetchedAt = streamAddonFetchedAt.filter { streamCache[$0.key] != nil }
            streamAddonFetchedAt[id] = fetchedAt
            streamPartial = streamPartial.filter { streamCache[$0] != nil }
            if !failed.isEmpty { streamPartial.insert(id) } else { streamPartial.remove(id) }   // Mi1
            // Wave F-k R2 (m2): best values remembered right away, even if this entry is dropped again at once.
            // S3: computed off the main thread; only entries kept from the old state are parsed here.
            QualityBadgeCache.shared.streamsStored(id: id, best: prepared.best(stored: list), entries: list.count,
                                                   at: at, model: self)
            FrameMeter.event(.sources)   // S1/P3 frame meter: counted and named in the next `ruckler` line
            let ended = ProcessInfo.processInfo.systemUptime
            if let line = streamStoreCost.note(entries: list.count, seconds: ended - started, at: ended) {
                RemoteLog.info("ruckler", line)
            }
            return list
        }
    }

    static let emptyStreamsTTL: TimeInterval = 120
}

// Task 8: Plaketten auf Postern – Schlüssel des Quellen-Caches für eine Kachel, ohne Netzabfrage
// (gleiche Regeln wie StreamPrefetcher.request: Film = IMDb-ID, auch aus dem TMDB-Nachschlage-Cache; Serie = angefangene
// Folge, sonst S1E1).
extension AppModel {
    func streamCacheKey(for m: MetaPreview) -> String? {
        // Wave F-k R1: one rule with the visible-tile prefetch (PlayerCore `PrefetchTarget`): film → IMDb ID,
        // series → started episode, otherwise S1E1 (before: series without progress never had a badge).
        PrefetchTarget.streamID(type: m.type, imdb: cachedIMDbID(for: m),
                                progress: m.type == "series" ? progress.latest(forItem: m.id) : nil)
    }

    /// Build 4 follow-up S3: `streamCacheKey(for: m) == id`, for every tile and row each time a list is stored. Searches
    /// the progress only when `id` can be this tile's key (`PrefetchTarget.matches`), not once per tile on screen.
    func streamCacheKeyMatches(_ id: String, for m: MetaPreview) -> Bool {
        PrefetchTarget.matches(id, type: m.type, imdb: cachedIMDbID(for: m), itemID: m.id, book: progress)
    }
}
