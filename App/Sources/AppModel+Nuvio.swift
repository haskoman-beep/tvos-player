import Foundation
import Observation
import PlayerCore
import UIKit

/// plan_nuvio_konto T8/T9: the Nuvio account sync of the app, kept outside AppModel's stored properties (like
/// `SyncQueueHolder`). The session is device-wide (one account per TV); profile choice, cursors and outbox are per
/// local profile (`NuvioState`, file `nuvio-<profile>.json`). The session lives in memory here and in the Keychain
/// through `NuvioSessionStore`, nowhere else.
@MainActor @Observable
final class NuvioHolder {
    static let shared = NuvioHolder()

    /// The stored session; read once from the Keychain (`AppModel.nuvioSession`).
    var session: NuvioSession?
    /// The account refused a refresh: the session is gone, the row says "Sitzung abgelaufen".
    var expired = false
    /// A sign-in runs.
    var busy = false
    /// Bumped by every state save: the settings status line follows the outbox and the cursors. The states
    /// themselves are not observed, so reading one in a view body (which may fill the cache) never invalidates it.
    var revision = 0
    /// Name of the chosen account profile per local profile (from the choice or the last profile check).
    var profileNames: [UUID: String] = [:]
    /// Outcome of the last pass per local profile in this run of the app.
    var lastOutcome: [UUID: NuvioSyncOutcome] = [:]
    /// Bumped after a sign-in without a chosen profile: the settings page opens the profile picker.
    var profileRequest = 0

    @ObservationIgnored var loaded = false
    /// States per local profile, as on disk (cache).
    @ObservationIgnored var states: [UUID: NuvioState] = [:]
    /// Single-flight refresh (the refresh token rotates); key "nuvio".
    @ObservationIgnored var refresh = TaskSlots<NuvioSession?>()
    /// One pass at a time per local profile; a request while one runs is merged into one more pass.
    @ObservationIgnored var running: Set<UUID> = []
    @ObservationIgnored var again: [UUID: NuvioPassRequest] = [:]
    /// After a 429 that survived the client's retry: no Nuvio call before it (memory only).
    @ObservationIgnored var cooldownUntil: Date?
    /// Which passes may start per local profile: foreground pull, push throttle, no push while PIN-protected
    /// (review 3, findings 1 and 9a).
    @ObservationIgnored var gate = NuvioPassGate()
    @ObservationIgnored var playbackGate = NuvioTriggerGate(interval: NuvioTriggerGate.afterPlayback)
    /// Bumped by every sign-in and every wipe (sign-out, refused renewal); a renewal keeps it. A pass whose epoch
    /// changed while it ran is dropped (review 3, findings 2 and 3).
    @ObservationIgnored var sessionEpoch = 0
    /// The running pass per local profile (cancelled at a new epoch).
    @ObservationIgnored var passTasks: [UUID: Task<NuvioSyncResult, Never>] = [:]
    /// A8: runtime lookups for titles marked watched without a length, one per title at a time (key type:id).
    @ObservationIgnored var runtimeLookups: [String: Task<MetaDetail?, Never>] = [:]
    @ObservationIgnored var observing = false
}

/// A requested pass: mode, whether "Jetzt abgleichen" asked for it, and the trigger for the log line.
struct NuvioPassRequest {
    var mode: NuvioSyncMode
    var manual: Bool
    var reason: String

    func merged(with other: NuvioPassRequest?) -> NuvioPassRequest {
        guard let other else { return self }
        return NuvioPassRequest(mode: mode.merged(with: other.mode), manual: manual || other.manual,
                                reason: mode == .full || other.mode != .full ? reason : other.reason)
    }
}

extension AppModel {
    private static let nuvioRefreshKey = "nuvio"

    // MARK: Session

    /// The stored session (Keychain, read once).
    var nuvioSession: NuvioSession? {
        let h = NuvioHolder.shared
        if !h.loaded {
            h.loaded = true
            h.session = NuvioSessionStore(store: secrets).load()
        }
        return h.session
    }

    /// For `NuvioSyncDependencies.currentSession` (read again before every account call of a pass).
    func currentNuvioSession() -> NuvioSession? { nuvioSession }

    /// Data client: a 401 renews the session once through `renewNuvio` (single flight).
    func nuvioClient() -> NuvioClient {
        NuvioClient(onUnauthorized: { [weak self] old in await self?.renewNuvio(after: old) ?? .unavailable })
    }

    /// One refresh at a time. A caller whose session was already replaced gets the new one. `.refused` wipes the
    /// session (state "Sitzung abgelaufen"); `.unavailable` keeps it.
    func renewNuvio(after old: NuvioSession) async -> NuvioRenewal {
        let h = NuvioHolder.shared, key = Self.nuvioRefreshKey
        if let running = h.refresh[key] {
            if let n = await running.value { return .renewed(n) }
            return nuvioSession == nil ? .refused : .unavailable
        }
        guard let cur = nuvioSession else { return .refused }
        guard cur.userID == old.userID else { return .unavailable }
        if cur != old, !cur.needsRefresh() { return .renewed(cur) }
        // The refresher has no hook of its own (a refused refresh must not ask for another refresh).
        let task = Task { [weak self] () -> NuvioSession? in
            let r = await NuvioClient().renewal(cur)
            guard let self else { return nil }
            switch r {
            case .renewed(let n):
                self.storeRenewedNuvio(n, replacing: cur)
                return n
            case .refused:
                RemoteLog.info("sync", "nuvio: Erneuerung abgelehnt, Sitzung gelöscht")
                if self.nuvioSession == cur {
                    self.wipeNuvioSession(expired: true)
                    self.lastError = NuvioTexts.expired
                }
                return nil
            case .unavailable:
                RemoteLog.info("sync", "nuvio: Erneuerung gerade nicht möglich, Sitzung bleibt")
                return nil
            }
        }
        let ticket = h.refresh.begin(key, task)
        let n = await task.value
        h.refresh.finish(key, ticket)
        if let n { return .renewed(n) }
        return nuvioSession == nil ? .refused : .unavailable
    }

    /// The renewed session goes to the Keychain before any caller uses it; only while the holder still has `cur`
    /// (a sign-out or another sign-in meanwhile wins).
    private func storeRenewedNuvio(_ n: NuvioSession, replacing cur: NuvioSession) {
        let h = NuvioHolder.shared
        guard h.session == cur else {
            RemoteLog.info("sync", "nuvio: erneuerte Sitzung nicht übernommen (abgemeldet oder neu angemeldet)")
            return
        }
        h.session = n
        do { try NuvioSessionStore(store: secrets).save(n) } catch { lastError = NuvioTexts.keychainFailed }
    }

    /// Session gone from memory and Keychain; a running refresh is forgotten.
    func wipeNuvioSession(expired: Bool) {
        let h = NuvioHolder.shared
        h.loaded = true
        h.session = nil
        h.expired = expired
        h.refresh.reset()
        newNuvioSessionEpoch()
        do { try NuvioSessionStore(store: secrets).wipe() } catch {
            RemoteLog.error("sync", "nuvio: Sitzung im Schlüsselbund nicht gelöscht")
        }
    }

    /// Sign-in or wipe: running passes belong to the session before. They are cancelled (the core pass also stops
    /// at its next account call, `NuvioSyncDependencies.currentSession`) and their results are dropped.
    private func newNuvioSessionEpoch() {
        let h = NuvioHolder.shared
        h.sessionEpoch &+= 1
        for t in h.passTasks.values { t.cancel() }
        h.passTasks.removeAll()
    }

    // MARK: State per profile

    private var nuvioStateStore: NuvioStateStore { NuvioStateStore(storage: progressStore.storage) }

    func nuvioState(for id: UUID) -> NuvioState {
        let h = NuvioHolder.shared
        if let s = h.states[id] { return s }
        let s = nuvioStateStore.load(id, failed: { RemoteLog.error("nuvio", "Nuvio-Stand nicht lesbar, leer neu begonnen, Erstabgleich folgt") })
        h.states[id] = s
        return s
    }

    /// False when the file was not written (the in-memory state is kept all the same).
    @discardableResult
    func saveNuvioState(_ s: NuvioState, for id: UUID) -> Bool {
        MainThreadWatchdog.note("Nuvio Stand speichern")
        NuvioHolder.shared.states[id] = s
        NuvioHolder.shared.revision += 1
        do { try nuvioStateStore.save(s, profile: id); return true } catch {
            RemoteLog.error("sync", "nuvio: Abgleichstand nicht gespeichert")
            return false
        }
    }

    /// Profile deleted (or not in a restored backup): its state file and memory go.
    func forgetNuvioProfile(_ id: UUID) {
        let h = NuvioHolder.shared
        nuvioStateStore.remove(id)
        h.states[id] = nil; h.profileNames[id] = nil; h.lastOutcome[id] = nil; h.again[id] = nil
        h.gate.reset(id)
        h.revision += 1
    }

    /// Backup restored: the books of `ids` were replaced, so their next pass pulls from scratch (choice and outbox
    /// stay).
    func resetNuvioCursors(for ids: [UUID]) {
        let h = NuvioHolder.shared
        for id in ids {
            h.states[id] = nil
            h.gate.reset(id)   // the next start sync of the restored profile runs
            var s = nuvioState(for: id)
            guard s.userID != nil || s.profileIndex != nil else { continue }
            s.resetCursors()
            saveNuvioState(s, for: id)
            h.lastOutcome[id] = nil
        }
        if !ids.isEmpty { RemoteLog.info("sync", "nuvio: Abgleichstand von \(ids.count) Profil(en) zurückgesetzt (Sicherung)") }
    }

    /// The progress book of `id` is gone: the account still has the history, so the next pass pulls it from scratch
    /// (profile choice and outbox stay). False when no pull was done yet or the state could not be saved.
    @discardableResult
    func restartNuvioAfterBookLoss(_ id: UUID, why: String) -> Bool {
        let h = NuvioHolder.shared
        var s = nuvioState(for: id)
        guard s.restartAfterBookLoss(), saveNuvioState(s, for: id) else { return false }
        h.gate.reset(id)
        h.lastOutcome[id] = nil
        RemoteLog.error("nuvio", "Fortschrittsbuch \(why): Verlauf wird vollständig neu aus dem Nuvio-Konto geholt")
        return true
    }

    // MARK: Status

    var nuvioStatus: NuvioStatus {
        let h = NuvioHolder.shared, id = profile.id
        _ = h.revision
        return NuvioStatus.of(sessionUser: nuvioSession?.userID, expired: h.expired, busy: h.busy,
                              state: nuvioState(for: id), lastOutcome: h.lastOutcome[id], profileName: h.profileNames[id])
    }

    var phoneNuvioState: PhoneNuvioState { nuvioStatus.phone }

    /// "Zuletzt abgeglichen: … · n Änderungen warten · n Einträge übersprungen (unbekannte Kennung)".
    var nuvioStatusLine: String {
        _ = NuvioHolder.shared.revision
        let s = nuvioState(for: profile.id)
        let time = s.lastPullAt.map { $0.formatted(date: .abbreviated, time: .shortened) }
        return NuvioTexts.statusLine(lastSync: time, waiting: s.outbox.count, skipped: s.skipped)
    }

    // MARK: Sign-in, profile choice, sign-out

    /// T8: from the phone page (after „Erlauben“). The two values stay parameters: they go into the sign-in request
    /// and end with this call; nothing keeps or logs them.
    func nuvioSignIn(email: PhoneSecret, password: PhoneSecret) async {
        let h = NuvioHolder.shared
        guard !h.busy else { RemoteLog.info("sync", "nuvio Anmeldung: läuft schon"); return }
        h.busy = true
        notice = NuvioTexts.signInRunning
        let session: NuvioSession
        do {
            session = try await NuvioClient().signIn(email: email.value, password: password.value)
        } catch {
            h.busy = false
            notice = nil
            lastError = NuvioTexts.signInError(error)
            RemoteLog.info("sync", "nuvio Anmeldung: " + ((error as? NuvioError).map { NuvioLog.kind(.failed($0)) } ?? "abgebrochen"))
            return
        }
        h.busy = false
        h.loaded = true
        h.session = session
        h.expired = false
        h.refresh.reset()
        h.cooldownUntil = nil
        newNuvioSessionEpoch()
        var kept = true
        do { try NuvioSessionStore(store: secrets).save(session) } catch { kept = false }
        // Another account than the one this profile was synced with: choice, cursors and tombstones start over.
        let id = profile.id
        var st = nuvioState(for: id)
        var other = false
        if let user = st.userID, user != session.userID {
            st.resetForAccount(session.userID)
            other = true
        } else if st.userID == nil {
            st.userID = session.userID
        }
        saveNuvioState(st, for: id)
        h.lastOutcome[id] = nil
        h.gate.reset(id)
        if other { h.profileNames[id] = nil }
        notice = other ? NuvioTexts.otherAccount : NuvioTexts.signedIn
        if !kept { lastError = NuvioTexts.keychainFailed }
        RemoteLog.info("sync", "nuvio Anmeldung: ok" + (other ? " · anderes Konto, Stand zurückgesetzt" : ""))
        if st.profileIndex != nil { await syncNuvio(.full, reason: "anmeldung", firstOnly: true) }
        else { h.profileRequest += 1 }
    }

    /// The account's profiles for the picker; nil (and a message) when they cannot be read.
    func nuvioProfiles() async -> [NuvioProfile]? {
        guard let s = nuvioSession else { return nil }
        do { return try await nuvioClient().profiles(s) } catch {
            let e = error as? NuvioError ?? .offline
            if case .signedOut = e, nuvioSession == s { wipeNuvioSession(expired: true) }
            lastError = NuvioTexts.error(e)
            return nil
        }
    }

    /// The picker: links the active local profile to `p` and syncs. A PIN profile cannot be chosen (D3).
    func chooseNuvioProfile(_ p: NuvioProfile) {
        guard !p.pinEnabled, let session = nuvioSession else { return }
        let h = NuvioHolder.shared, id = profile.id
        var st = nuvioState(for: id)
        if st.userID != session.userID { st.resetForAccount(session.userID) }
        st.choose(p)
        saveNuvioState(st, for: id)
        h.profileNames[id] = p.name
        h.lastOutcome[id] = nil
        h.gate.reset(id)   // D3: a chosen profile lifts the PIN stop
        RemoteLog.info("einstellung", "nuvio: Profil \(p.profileIndex) gewählt")
        Task { await syncNuvio(.full, reason: "profilwahl") }
    }

    /// „Abmelden“: the session goes at once (memory, Keychain) and every profile loses what it had not sent yet
    /// (`NuvioState.clearForSignOut`: outbox and pending series lookups); then the server is told, best effort.
    /// Profile choices and pulled progress stay.
    func nuvioSignOut() async {
        let h = NuvioHolder.shared
        let old = nuvioSession
        wipeNuvioSession(expired: false)
        var ids = Set(stored.profiles.map(\.id))
        ids.formUnion(h.states.keys)
        for id in ids {
            var st = nuvioState(for: id)
            guard st.clearForSignOut() else { continue }
            saveNuvioState(st, for: id)
        }
        h.lastOutcome.removeAll()
        h.again.removeAll()
        h.gate.removeAll()
        notice = NuvioTexts.signedOut
        RemoteLog.info("einstellung", "nuvio: abgemeldet")
        guard let old else { return }
        do { try await NuvioClient().signOut(old) } catch {
            RemoteLog.info("sync", "nuvio Abmelden am Server: " + ((error as? NuvioError).map { NuvioLog.kind(.failed($0)) } ?? "abgebrochen"))
        }
    }

    // MARK: Passes

    /// T9: one pass for the active profile. While one runs for it, the request is merged into one more pass. A
    /// pass whose profile is no longer active when it ends does not touch the active one (its outbox waits on disk).
    /// `NuvioPassGate` is checked before the first suspension; the foreground interval is applied by
    /// `nuvioForegroundPass` before it calls this. `firstOnly`: the call returns after its own pass; what follows
    /// (chained series passes, merged requests) goes on in a task of its own, still as the one runner of the profile.
    func syncNuvio(_ mode: NuvioSyncMode = .full, reason: String, manual: Bool = false, firstOnly: Bool = false) async {
        let h = NuvioHolder.shared, owner = profile.id
        guard nuvioSession != nil else { return }
        let due = nuvioState(for: owner).outbox.isDue(now: Date(), force: false)
        guard h.gate.admit(mode, profile: owner, now: Date(), manual: manual, outboxDue: due) else { return }
        let request = NuvioPassRequest(mode: mode, manual: manual, reason: reason)
        guard !h.running.contains(owner) else {
            h.again[owner] = request.merged(with: h.again[owner])
            return
        }
        h.running.insert(owner)
        await nuvioPasses(request, owner: owner, firstOnly: firstOnly)
    }

    /// The passes of one runner (`NuvioHolder.running` holds `owner` until the last ends).
    private func nuvioPasses(_ first: NuvioPassRequest, owner: UUID, firstOnly: Bool) async {
        let h = NuvioHolder.shared
        var next: NuvioPassRequest? = first
        var done = 0
        while let job = next {
            if firstOnly, done > 0 {
                // Review of A8, round 7, item 3: the sign-in waits for its first pass only (with the 2 s pauses a
                // series chain could hold the phone commands for half a minute); `running` stays set meanwhile, so
                // no second runner starts and new requests merge into `again` as before.
                Task { await self.nuvioPasses(job, owner: owner, firstOnly: false) }
                return
            }
            done += 1
            // A chained series pass waits a moment first (review of A8, round 6, item 5); a cancelled sleep just ends
            // early, the checks below decide as for every pass.
            if NuvioPushChain.pausesBefore(reason: job.reason) { try? await Task.sleep(for: NuvioPushChain.pause) }
            guard profile.id == owner, nuvioSession != nil else { break }
            await nuvioPass(job, owner: owner)
            next = h.again.removeValue(forKey: owner)
        }
        h.running.remove(owner)
        h.again[owner] = nil
    }

    private func nuvioPass(_ job: NuvioPassRequest, owner: UUID) async {
        let h = NuvioHolder.shared
        guard let session = nuvioSession else { return }
        let epoch = h.sessionEpoch
        let start = ContinuousClock.now
        let previousCooldown = h.cooldownUntil
        let mode = job.mode, book = progress, state = nuvioState(for: owner), deps = nuvioDependencies()
        // Its own task, so "Abmelden" (a new epoch) can cancel it.
        let task = Task { await NuvioSync.run(mode, session: session, book: book, state: state,
                                              cooldownUntil: previousCooldown, using: deps) }
        h.passTasks[owner] = task
        let r = await task.value
        if h.sessionEpoch == epoch { h.passTasks[owner] = nil }
        let ms = Metric.ms(start.duration(to: ContinuousClock.now))
        var reaction = NuvioPassReaction.of(r.outcome, mode: job.mode, manual: job.manual, previousCooldown: previousCooldown)
        let quiet = NuvioPassReaction.isQuiet(mode: job.mode, outcome: r.outcome, summary: r.summary)
        let fate = NuvioPassFate.of(sameSession: h.sessionEpoch == epoch, ownerActive: profile.id == owner, quiet: quiet,
                                    changed: !r.changes.isEmpty, clearProfile: reaction.clearProfile)
        // Signed out or in again meanwhile: no wipe of the newer session, no message, no replay, no save.
        if fate == .dropSession { reaction = reaction.forReplacedSession }
        // Device-wide parts, whatever profile is active now.
        if let until = reaction.cooldownUntil { h.cooldownUntil = until }
        if reaction.wipeSession, nuvioSession != nil { wipeNuvioSession(expired: true) }
        if fate == .dropSession {
            RemoteLog.info("sync", "nuvio \(job.reason): Ergebnis verworfen (abgemeldet oder neu angemeldet)")
            return
        }
        h.gate.finished(r.outcome, profile: owner)
        if !quiet {
            RemoteLog.info("sync", NuvioLog.passLine(reason: job.reason, mode: job.mode, outcome: r.outcome, summary: r.summary, ms: ms))
            // T11: the same pass as a measuring line (counts only).
            RemoteLog.metric(.syncNuvio, ms: ms, fields: ["modus": job.mode == .full ? "voll" : "senden",
                                                          "ergebnis": NuvioLog.kind(r.outcome),
                                                          "gesendet": "\(r.summary.pushed)", "uebernommen": "\(r.summary.merged)",
                                                          "geloescht": "\(r.summary.deleted)"])
        }
        if let e = reaction.error, lastError != e { lastError = e }
        switch fate {
        case .dropSession, .nothing:
            // A push pass that found nothing due (most calls while playing) changed nothing: no write.
            return
        case .otherProfile:
            // Profile parts only onto the profile the pass belongs to, and only while it is active.
            RemoteLog.info("profil", "Ergebnis verworfen (Profil) · nuvio")
            return
        case .replay:
            break
        }
        let before = nuvioState(for: owner)
        var live = before
        let bookBefore = progress
        let replay = replayNuvio(r.changes, state: &live)
        guard replay.applied.applied else {
            RemoteLog.info("sync", "nuvio: Ergebnis verworfen (Stand inzwischen geändert)")
            return
        }
        // The cursors only with the book on its way to disk (or held); the profile reaction and the status always.
        if let s = reaction.stateToStore(before: before, replayed: live, bookSaved: replay.bookSaved) {
            saveNuvioState(s, for: owner)
        }
        if job.mode == .full || progress != bookBefore {
            let scope = scopes.current
            Task { await noteNextEpisodes(scope: scope) }
        }
        if reaction.clearProfile { h.profileNames[owner] = nil }
        if r.outcome != .cancelled { h.lastOutcome[owner] = r.outcome }
        if let p = r.profile, !p.name.isEmpty { h.profileNames[owner] = p.name }
        // Series episodes beyond one request: one more push pass, started from the live state (an un-mark in between
        // drops what is not sent yet). Only after a full request that shrank the stored outbox, so it ends.
        if NuvioPushChain.another(outcome: r.outcome, summary: r.summary, waitingBefore: before.outbox.count,
                                  waitingAfter: nuvioState(for: owner).outbox.count) {
            h.again[owner] = NuvioPassRequest(mode: .pushOnly(force: true), manual: false,
                                              reason: NuvioPushChain.reason)
                .merged(with: h.again[owner])
        }
        // Whole series whose episode lookup did not get through: looked up again at a full pass (review of A8, 4).
        if job.mode == .full, r.outcome == .ok || r.outcome == .partial { nuvioRetrySeries(owner) }
    }

    /// The closures of a pass. Lookups run on the main actor (AppModel); the clock is the wall clock.
    private func nuvioDependencies() -> NuvioSyncDependencies {
        NuvioSyncDependencies(api: nuvioClient(),
                              imdbID: { [weak self] p in await self?.nuvioIMDbLookup(for: p) ?? .unavailable },
                              meta: { [weak self] p in await self?.nuvioMeta(for: p) },
                              now: { Date() },
                              currentSession: { [weak self] in await self?.currentNuvioSession() })
    }

    /// Title and artwork for a nameless pulled row: Cinemeta/metadata addon for `tt` ids; a `tmdb:N` title only once
    /// its IMDb id is known. nil: the row stays staged and is tried again.
    func nuvioMeta(for m: MetaPreview) async -> MetaPreview? {
        var imdb: String? = m.id.hasPrefix("tt") ? m.id : nil
        if imdb == nil, case .found(let id) = await nuvioIMDbLookup(for: m) { imdb = id }
        guard let imdb, let d = await meta(type: m.type, imdb: imdb), !d.name.isEmpty else { return nil }
        return MetaPreview(id: m.id, type: m.type, name: d.name, poster: d.poster, background: d.background, logo: d.logo)
    }

    // MARK: Triggers

    /// App start: the session from the Keychain and the foreground trigger (at most one full pass per 5 min).
    func observeNuvio() {
        let h = NuvioHolder.shared
        _ = nuvioSession
        guard !h.observing else { return }
        h.observing = true
        _ = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil,
                                                   queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.nuvioForegroundPass(reason: "vordergrund")
                Task { await self.trackerForegroundPass() }
            }
        }
    }

    /// Foreground, app start, profile switch: one gate for all of them (`NuvioPassGate`), checked here before the
    /// task starts, so "didBecomeActive" and the start sync at launch give one full pass (review 3, finding 9a).
    func nuvioForegroundPass(reason: String) {
        let h = NuvioHolder.shared, owner = profile.id
        guard nuvioSession != nil,
              h.gate.admit(.full, profile: owner, now: Date(), foreground: true) else { return }
        // Admitted here; `syncNuvio` lets a full pass through (it only notes the start again).
        Task { await syncNuvio(.full, reason: reason) }
    }

    /// Local play (recordProgress, every few seconds, only when the book took the report): queue it and push when
    /// the outbox is due (60 s; `NuvioPassGate` also holds the pass back for 60 s whatever the last one ended with).
    func nuvioNoteProgress(_ id: String) {
        guard nuvioNote(id, kind: nil) else { return }
        Task { await syncNuvio(.pushOnly(force: false), reason: "fortschritt") }
    }

    /// Pause or stop: push at once (also when Trakt/Simkl are not connected).
    func nuvioPushNow(reason: String) {
        guard nuvioSession != nil else { return }
        Task { await syncNuvio(.pushOnly(force: true), reason: reason) }
    }

    /// End of playback: a full pass (pull too) at most once per minute, else a push.
    func nuvioAfterPlayback() {
        guard nuvioSession != nil else { return }
        let full = NuvioHolder.shared.playbackGate.allow(now: Date())
        Task { await syncNuvio(full ? .full : .pushOnly(force: true), reason: "stopp") }
    }

    /// A8: the app marked a title watched (stop from 80 %, tile action). A film or an episode without a known length
    /// gets its runtime from the metadata first (`nuvioWatchedLookup`, the caller does not wait); a whole series gets
    /// its aired episodes (`nuvioSeriesLookup`, owner decision 30 Nov 2026) only when the caller says so
    /// (`wholeSeries`: the tile action on a series tile, never the stop from 80 %); no runtime: counted in the log.
    func nuvioNoteWatched(_ id: String, wholeSeries: Bool = false) {
        if nuvioSession != nil, let e = progress.entries[id],
           let start = NuvioSeriesWatched.start(e, wholeSeries: wholeSeries, state: nuvioState(for: profile.id)) {
            switch start {
            case .lookup:
                // Kept until the lookup settles, so a failed one (or a quit app) is retried at a later full pass.
                var st = nuvioState(for: profile.id)
                st.notePendingSeries(e, now: Date())
                saveNuvioState(st, for: profile.id)
                nuvioSeriesLookup(e)
            case .notAddressable: RemoteLog.info("sync", NuvioSeriesWatched.notAddressableLine)
            case .notChosen: break
            }
            return
        }
        if nuvioSession != nil, let e = progress.entries[id], NuvioWatchedLength.needsLookup(e),
           nuvioState(for: profile.id).noteLocalAllowed(e) {
            nuvioWatchedLookup(e)
            return
        }
        guard nuvioNote(id, kind: .watched) else { return }
        Task { await syncNuvio(.pushOnly(force: true), reason: "gesehen") }
    }

    /// The runtime for `marked`, then its outbox entry in the state of the profile that marked it. Nothing is queued
    /// when the session or the profile choice changed meanwhile, or the mark is gone from that profile's book
    /// (`NuvioState.noteLookedUpWatched`). Logs counts only.
    private func nuvioWatchedLookup(_ marked: WatchProgress) {
        let h = NuvioHolder.shared, owner = profile.id
        let epoch = h.sessionEpoch, generation = nuvioState(for: owner).generation
        Task { [weak self] in
            guard let self else { return }
            let meta = await self.nuvioRuntimeMeta(for: marked)
            guard h.sessionEpoch == epoch, self.nuvioSession != nil else { return }
            let current: WatchProgress?
            if self.profile.id == owner { current = self.progress.entries[marked.id] }
            else { current = self.progressStore.load(profile: owner, settling: self.saver)?.entries[marked.id] }
            var st = self.nuvioState(for: owner)
            switch st.noteLookedUpWatched(marked, current: current, meta: meta, generation: generation, now: Date()) {
            case .queued:
                self.saveNuvioState(st, for: owner)
                RemoteLog.info("sync", "nuvio: gesehen, Laufzeit aus Metadaten · 1 vorgemerkt")
                if self.profile.id == owner { await self.syncNuvio(.pushOnly(force: true), reason: "gesehen") }
            case .noLength:
                RemoteLog.info("sync", "nuvio: gesehen ohne Laufzeit (auch nicht in Metadaten) · 1 übersprungen")
            case .dropped:
                RemoteLog.info("sync", "nuvio: gesehen inzwischen geändert · 1 verworfen")
            }
        }
    }

    /// The aired episodes of a whole series marked watched, then their outbox entries in the state of the profile
    /// that marked it, with the same checks as `nuvioWatchedLookup` (`NuvioState.noteLookedUpSeries`). Logs counts only.
    private func nuvioSeriesLookup(_ marked: WatchProgress) {
        let h = NuvioHolder.shared, owner = profile.id
        let epoch = h.sessionEpoch, generation = nuvioState(for: owner).generation
        Task { [weak self] in
            guard let self else { return }
            let meta = await self.nuvioRuntimeMeta(for: marked)
            guard h.sessionEpoch == epoch, self.nuvioSession != nil else { return }
            let current: WatchProgress?
            if self.profile.id == owner { current = self.progress.entries[marked.id] }
            else { current = self.progressStore.load(profile: owner, settling: self.saver)?.entries[marked.id] }
            var st = self.nuvioState(for: owner)
            let pending = st.pendingSeries
            let r = st.noteLookedUpSeries(marked, current: current, meta: meta, generation: generation, now: Date())
            RemoteLog.info("sync", NuvioSeriesWatched.logLine(r))
            guard r.outcome == .queued else {
                if st.pendingSeries != pending { self.saveNuvioState(st, for: owner) }
                return
            }
            self.saveNuvioState(st, for: owner)
            if self.profile.id == owner { await self.syncNuvio(.pushOnly(force: true), reason: "gesehen") }
        }
    }

    /// Review of A8, item 4: the whole series of the active profile whose episode lookup did not get through, looked
    /// up again (at most `NuvioSeriesWatched.retriesPerPass` per full pass) while their marker stays. Counts only.
    private func nuvioRetrySeries(_ owner: UUID) {
        guard nuvioSession != nil, profile.id == owner else { return }
        var st = nuvioState(for: owner)
        guard !st.pendingSeries.isEmpty else { return }
        let book = progress
        let before = st.pendingSeries
        let due = st.seriesRetries(now: Date()) { book.entries[$0] }
        if st.pendingSeries != before { saveNuvioState(st, for: owner) }
        guard !due.isEmpty else { return }
        RemoteLog.info("sync", NuvioSeriesWatched.retryLine(due.count))
        for m in due { nuvioSeriesLookup(m) }
    }

    /// The title's metadata for its runtime (the series for an episode): one request per title at a time, however
    /// many of its episodes ask. A `tmdb:N` title needs its IMDb id first. nil: unknown or not reachable.
    private func nuvioRuntimeMeta(for e: WatchProgress) async -> MetaDetail? {
        let h = NuvioHolder.shared, type = NuvioWatchedLength.metaType(e)
        let key = "\(type):\(e.item.id)"
        if let running = h.runtimeLookups[key] { return await running.value }
        let item = MetaPreview(id: e.item.id, type: type, name: e.item.name)
        let task = Task { [weak self] () -> MetaDetail? in
            guard let self else { return nil }
            var imdb: String? = item.id.hasPrefix("tt") ? item.id : nil
            if imdb == nil, case .found(let id) = await self.nuvioIMDbLookup(for: item) { imdb = id }
            guard let imdb else { return nil }
            return await self.meta(type: type, imdb: imdb)
        }
        h.runtimeLookups[key] = task
        let m = await task.value
        h.runtimeLookups[key] = nil
        return m
    }

    /// Queues the local entry `id` of the active profile. Never called for pulled entries.
    @discardableResult
    private func nuvioNote(_ id: String, kind: NuvioOutbox.Kind?) -> Bool {
        guard nuvioSession != nil, let e = progress.entries[id] else { return false }
        let owner = profile.id
        var st = nuvioState(for: owner)
        let k = kind ?? (e.finished ? .watched : .progress)
        let change = st.noteLocalChange(e, kind: k, now: Date())
        guard change != .refused else {
            if k == .watched, st.noteLocalAllowed(e) {
                let what = e.season == nil && ContentKind.isEpisodic(type: e.item.type) ? "ganze Serie" : "ohne Laufzeit"
                RemoteLog.info("sync", "nuvio: gesehen \(what) · 1 übersprungen")
            }
            return false
        }
        // A new title or a "watched" goes to disk at once; a newer position of a queued title (every few seconds
        // while playing) stays in memory until the next pass stores the state (at most 60 s, at once on pause/stop).
        if k == .watched || change == .added { saveNuvioState(st, for: owner) }
        else { NuvioHolder.shared.states[owner] = st }
        return true
    }

    /// Episodes marked watched by hand, for the account (`NuvioState.noteEpisodesWatched`). Logs counts only.
    func nuvioNoteEpisodes(_ refs: [EpisodeRef], item: MetaPreview, meta: MetaDetail?, markedAt: Date) {
        let owner = profile.id
        var st = nuvioState(for: owner)
        let before = st
        let queued = nuvioSession == nil ? 0 : st.noteEpisodesWatched(item: item, episodes: refs, meta: meta, markedAt: markedAt, now: Date())
        if nuvioSession != nil, queued < refs.count { RemoteLog.info("sync", "nuvio: gesehen, \(refs.count - queued) Folgen ohne Laufzeit oder Datum · übersprungen") }
        guard st != before else { return }
        saveNuvioState(st, for: owner)
        guard queued > 0 else { return }
        Task { await syncNuvio(.pushOnly(force: true), reason: "gesehen") }
    }

    /// Episodes marked unwatched by hand: later pulls do not bring them back.
    func nuvioForgetEpisodes(_ refs: [EpisodeRef], itemID: String) {
        let owner = profile.id
        var st = nuvioState(for: owner)
        let noted = refs.filter { st.noteEpisodeRemoval(itemID: itemID, episode: $0, now: Date()) }
        if !noted.isEmpty { saveNuvioState(st, for: owner) }
    }

    /// T9: a local removal the next pulls must not undo (`perform` in AppModel+SyncQueue). Recorded whenever the
    /// profile has a chosen Nuvio profile, with or without a session (review 3, finding 9b).
    func nuvioTombstone(_ itemIDs: [String], kind: NuvioTombstone.Kind) {
        let owner = profile.id
        var st = nuvioState(for: owner)
        guard st.noteRemoval(itemIDs, kind: kind, now: Date()) else { return }
        saveNuvioState(st, for: owner)
    }
}
