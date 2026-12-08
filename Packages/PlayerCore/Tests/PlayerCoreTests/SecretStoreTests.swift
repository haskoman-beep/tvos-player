import Foundation
import Testing
@testable import PlayerCore

private func secretProfile() -> Profile {
    var p = Profile.makeDefault(name: "Geheim")
    p.apiKeys = ["tmdb": "k-tmdb", LogSignature.secretKey: "log-secret", "leer": ""]
    p.syncTokens = ["trakt": SyncToken(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 1_000))]
    return p
}

@Test func secretCopyIsRepeatable() {
    let store = MemorySecretStore()
    let p = secretProfile()
    // tmdb, playerlog, trakt token; the empty key is not copied.
    #expect(SecretMigration.copyIntoStore(profiles: [p], store: store) == 3)
    #expect(SecretMigration.copyIntoStore(profiles: [p], store: store) == 0)
    #expect(store.get(SecretNames.apiKey("tmdb"), profile: p.id) == "k-tmdb")
    #expect(store.get(SecretNames.apiKey(LogSignature.secretKey), profile: p.id) == "log-secret")
    #expect(store.get(SecretNames.apiKey("leer"), profile: p.id) == nil)
    #expect(SecretMigration.token("trakt", profile: p.id, store: store) == p.syncTokens["trakt"])
}

/// Fix round 1: rollback to Build 1 (edits land in the profile only) and forward again: the profile wins at start.
@Test func secretRollbackAndForwardKeepsProfileValues() {
    let store = MemorySecretStore()
    var p = secretProfile()
    p.apiKeys["torbox"] = "tb-alt"
    p.syncTokens["simkl"] = SyncToken(accessToken: "simkl-alt")
    SecretMigration.copyIntoStore(profiles: [p], store: store)
    // Under "Build 1": key changed, Simkl re-login (no expiry), Trakt disconnected, TorBox key deleted.
    var b1 = p
    b1.apiKeys[LogSignature.secretKey] = "log-neu"
    b1.syncTokens["simkl"] = SyncToken(accessToken: "simkl-neu")
    b1.syncTokens["trakt"] = nil
    b1.apiKeys["torbox"] = nil
    let loaded = b1
    #expect(SecretMigration.copyIntoStore(profiles: [loaded], store: store) == 4)
    #expect(loaded == b1)   // the profile is never rewritten at start
    #expect(store.get(SecretNames.apiKey(LogSignature.secretKey), profile: p.id) == "log-neu")
    #expect(SecretMigration.token("simkl", profile: p.id, store: store)?.accessToken == "simkl-neu")
    #expect(SecretMigration.token("trakt", profile: p.id, store: store) == nil)
    #expect(store.get(SecretNames.apiKey("torbox"), profile: p.id) == nil)
    #expect(SecretMigration.copyIntoStore(profiles: [loaded], store: store) == 0)
}

/// Fix round 1: recovery (older version restored) fills what the profile lacks, never replaces what it has.
@Test func secretRecoveryFillsMissingFromStore() throws {
    let store = MemorySecretStore()
    let p = secretProfile()
    SecretMigration.copyIntoStore(profiles: [p], store: store)
    try store.set("k-kc", name: SecretNames.apiKey("tmdb"), profile: p.id)
    var older = p
    older.apiKeys[LogSignature.secretKey] = nil
    older.syncTokens = [:]
    var list = [older]
    #expect(SecretMigration.fillMissing(&list, store: store) == 2)
    #expect(list[0].apiKeys[LogSignature.secretKey] == "log-secret")
    #expect(list[0].syncTokens["trakt"] == p.syncTokens["trakt"])
    #expect(list[0].apiKeys["tmdb"] == "k-tmdb")   // the profile's own value stays
    #expect(SecretMigration.fillMissing(&list, store: store) == 0)
}

@Test func deletingProfileRemovesItsSecrets() throws {
    let store = MemorySecretStore()
    let a = secretProfile(), b = secretProfile()
    let snap = try SecretMigration.mirror(from: [:], to: [a, b], store: store)
    #expect(store.count(profile: a.id) == 3 && store.count(profile: b.id) == 3)
    _ = try SecretMigration.mirror(from: snap, to: [b], store: store)
    #expect(store.count(profile: a.id) == 0)
    #expect(store.count(profile: b.id) == 3)
    try store.set("x", name: "key.tmdb", profile: b.id)
    try store.removeAll(profile: b.id)
    #expect(store.get("key.tmdb", profile: b.id) == nil)
}

@Test func tokenRotationWritesBothPlaces() throws {
    let store = MemorySecretStore()
    var p = secretProfile()
    let snap = try SecretMigration.mirror(from: [:], to: [p], store: store)
    let rotated = SyncToken(accessToken: "a9", refreshToken: "r9", expiresAt: Date(timeIntervalSince1970: 9_000))
    p.syncTokens["trakt"] = rotated   // the profile side (AppModel.update)
    let snap2 = try SecretMigration.mirror(from: snap, to: [p], store: store)
    #expect(p.syncTokens["trakt"] == rotated)
    #expect(SecretMigration.token("trakt", profile: p.id, store: store) == rotated)
    #expect(snap2 != snap)
    // Profile format unchanged: the token stays in the profile JSON.
    let json = String(decoding: try JSONEncoder().encode(p), as: UTF8.self)
    #expect(json.contains("a9") && json.contains("syncTokens"))
}

@Test func emptySecretValueDeletes() throws {
    let store = MemorySecretStore()
    var p = secretProfile()
    let snap = try SecretMigration.mirror(from: [:], to: [p], store: store)
    p.apiKeys["tmdb"] = ""
    p.syncTokens["trakt"] = nil
    _ = try SecretMigration.mirror(from: snap, to: [p], store: store)
    #expect(store.get(SecretNames.apiKey("tmdb"), profile: p.id) == nil)
    #expect(store.get(SecretNames.token("trakt"), profile: p.id) == nil)
    try store.set("v", name: "n", profile: p.id)
    try store.set("", name: "n", profile: p.id)
    #expect(store.get("n", profile: p.id) == nil)
    try store.set("v", name: "n", profile: p.id)
    try store.set(nil, name: "n", profile: p.id)
    #expect(store.get("n", profile: p.id) == nil)
}

/// Final review I1: one unreadable value empties `apiKeys` on a lenient load. Such a load is recovery: the secrets
/// come back from the store and nothing is deleted there.
@Test func lenientLoadCountsAsSecretRecovery() throws {
    let secrets = MemorySecretStore()
    var s = StoredProfiles.makeDefault()
    s.profiles[0] = secretProfile()
    s.activeProfileID = s.profiles[0].id
    let id = s.profiles[0].id
    SecretMigration.copyIntoStore(profiles: s.profiles, store: secrets)
    // Stored file where one API key has the wrong type: the whole dictionary falls back to [:].
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
    var profiles = try #require(json["profiles"] as? [[String: Any]])
    profiles[0]["apiKeys"] = ["tmdb": 42]
    json["profiles"] = profiles
    let store = ProfileStore(directory: tempDir())
    try JSONSerialization.data(withJSONObject: json).write(to: store.fileURL)
    let load = store.loadResult()
    guard case .loaded(let loaded, let report) = load else { Issue.record("expected .loaded"); return }
    #expect(!report.isEmpty)
    #expect(loaded.profiles[0].apiKeys.isEmpty)
    #expect(load.needsSecretRecovery)
    var list = loaded.profiles
    #expect(SecretMigration.fillMissing(&list, store: secrets) == 2)
    #expect(list[0].apiKeys["tmdb"] == "k-tmdb" && list[0].apiKeys[LogSignature.secretKey] == "log-secret")
    #expect(SecretMigration.copyIntoStore(profiles: list, store: secrets) == 0)   // nothing deleted
    #expect(secrets.get(SecretNames.apiKey("tmdb"), profile: id) == "k-tmdb")
    // A clean load stays normal (the profile is authoritative); a missing file is recovery.
    var clean = s; clean.profiles[0].apiKeys = ["tmdb": "k-tmdb"]
    #expect(!ProfileLoad.loaded(clean, DecodeReport()).needsSecretRecovery)
    #expect(ProfileLoad.fresh(clean).needsSecretRecovery)
    #expect(!ProfileLoad.unreadable(reason: "x", candidates: []).needsSecretRecovery)
}

/// Task 3.9 (Build 2 re-review Minor): only a decode problem in a secret-bearing field is recovery. An unrelated bad
/// value must not bring back a key that was deleted under Build 1.
@Test func onlySecretDecodeIssuesCountAsRecovery() throws {
    let secrets = MemorySecretStore()
    var s = StoredProfiles.makeDefault()
    s.profiles[0] = secretProfile()
    s.activeProfileID = s.profiles[0].id
    SecretMigration.copyIntoStore(profiles: s.profiles, store: secrets)

    func load(_ change: (inout [String: Any]) -> Void) throws -> ProfileLoad {
        var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
        var profiles = try #require(json["profiles"] as? [[String: Any]])
        change(&profiles[0])
        json["profiles"] = profiles
        let store = ProfileStore(directory: tempDir())
        try JSONSerialization.data(withJSONObject: json).write(to: store.fileURL)
        return store.loadResult()
    }
    // Unrelated bad value (unknown accent): report not empty, but no recovery.
    let unrelated = try load { p in
        var a = p["appearance"] as? [String: Any] ?? [:]
        a["accent"] = "neonlila"
        p["appearance"] = a
    }
    guard case .loaded(_, let r1) = unrelated else { Issue.record("expected .loaded"); return }
    #expect(!r1.isEmpty && !r1.touchesSecrets)
    #expect(!unrelated.needsSecretRecovery)
    // Bad apiKeys value → recovery.
    let keys = try load { $0["apiKeys"] = ["tmdb": 42] }
    #expect(keys.needsSecretRecovery)
    // Bad login entry → recovery.
    let token = try load { $0["syncTokens"] = ["trakt": ["accessToken": 7]] }
    guard case .loaded(_, let r3) = token else { Issue.record("expected .loaded"); return }
    #expect(r3.touchesSecrets && token.needsSecretRecovery)
    // Paths: segment match, not substring; a skipped whole profile is no secret field.
    #expect(DecodeReport(ignored: ["profiles[0].apiKeys"]).touchesSecrets)
    #expect(DecodeReport(ignored: ["home.rows[2].style", "profiles[1].syncTokens.trakt"]).touchesSecrets)
    #expect(!DecodeReport(ignored: ["profiles[1]", "profiles[0].home.rows[0].apiKeysHint"]).touchesSecrets)
    // Missing file stays recovery.
    #expect(ProfileStore(directory: tempDir()).loadResult().needsSecretRecovery)
}

/// Nuvio T2: the device-wide Nuvio session lives under its own scope; the profile secret migration never touches it,
/// also not when a profile is deleted.
@Test func secretMigrationLeavesNuvioSessionAlone() throws {
    let store = MemorySecretStore()
    let sessions = NuvioSessionStore(store: store)
    let session = nuvioTestSession()
    try sessions.save(session)
    let p = secretProfile()
    let other = Profile.makeDefault(name: "Zweites")
    SecretMigration.copyIntoStore(profiles: [p, other], store: store)
    #expect(sessions.load() == session)
    var list = [p, other]
    SecretMigration.fillMissing(&list, store: store)
    #expect(sessions.load() == session)
    #expect(!list.contains { $0.apiKeys.values.contains { $0.contains("AT1") } || !$0.syncTokens.keys.filter { $0.contains("nuvio") }.isEmpty })
    let old = SecretMigration.snapshot([p, other])
    var changed = p
    changed.apiKeys["tmdb"] = "k-neu"
    _ = try SecretMigration.mirror(from: old, to: [changed], store: store)   // `other` deleted
    #expect(sessions.load() == session)
    #expect(store.count(profile: other.id) == 0)
    _ = try SecretMigration.mirror(from: SecretMigration.snapshot([changed]), to: [], store: store)
    #expect(sessions.load() == session)
}

// MARK: Wave 2 task 6: keys and logins only in the Keychain (v2 names)

private let traktAccess = "AT-trakt-0042"

private func v2Stored() -> StoredProfiles {
    var s = StoredProfiles.makeDefault()
    s.profiles[0].apiKeys = ["tmdb": "k-123", LogSignature.secretKey: "log-v2"]
    s.profiles[0].syncTokens = ["trakt": SyncToken(accessToken: traktAccess, refreshToken: "RT-trakt-0042",
                                                   expiresAt: Date(timeIntervalSince1970: 2_000_000_000))]
    var second = Profile.makeDefault(name: "Zweites")
    second.apiKeys = ["mdblist": "md-77"]
    s.profiles.append(second)
    return s
}

private func v2Tiered() -> (ProfileStore, MemoryKeyValueBlobs, [URL]) {
    let kv = MemoryKeyValueBlobs()
    let urls = [tempDir(), tempDir()]
    let t = TieredBlobStorage(defaults: kv, directories: urls.map { FileBlobStorage(directory: $0) })
    return (ProfileStore(storage: t), kv, urls)
}

/// Every stored byte: all UserDefaults entries and every file in every folder.
private func allStoredBytes(_ kv: MemoryKeyValueBlobs, _ urls: [URL]) throws -> [(String, Data)] {
    var out = kv.keys(withPrefix: "").map { ($0, kv.data(forKey: $0) ?? Data()) }
    for u in urls {
        for f in try FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil) {
            out.append((f.lastPathComponent, try Data(contentsOf: f)))
        }
    }
    return out
}

private func contains(_ d: Data, _ text: String) -> Bool { d.range(of: Data(text.utf8)) != nil }

@Test func testSavedBytesContainNoSecret() throws {
    let secrets = MemorySecretStore()
    let s = v2Stored()
    let (store, kv, urls) = v2Tiered()
    let t = Date(timeIntervalSince1970: 1_700_000_000)
    // As build 346 left it: plain profiles, rotated into both generations.
    try store.save(s, now: t)
    var older = s; older.profiles[0].name = "Vorher"
    try store.save(older, now: t.addingTimeInterval(1))
    try store.save(s, now: t.addingTimeInterval(700))
    #expect(try allStoredBytes(kv, urls).contains { contains($0.1, "k-123") })
    // This build: v2 confirmed → the first stripped save (rotation due) rewrites main block and generations.
    var snapshot: SecretSnapshot = [:]
    let ok = SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets)
    #expect(ok)
    var changed = s; changed.profiles[0].name = "Danach"
    try store.save(changed, now: t.addingTimeInterval(1400), stripSecrets: ok)
    let bytes = try allStoredBytes(kv, urls)
    #expect(bytes.contains { $0.0.hasPrefix("profilegen.") } && bytes.contains { $0.0 == "profiles.json.2" })
    for (name, d) in bytes {
        #expect(!contains(d, "k-123"), "tmdb key in \(name)")
        #expect(!contains(d, traktAccess), "Trakt token in \(name)")
        #expect(!contains(d, "md-77") && !contains(d, "log-v2"), "secret in \(name)")
    }
    // The values are in the store under v2 names; stage-1 names stay untouched.
    let id = s.profiles[0].id
    #expect(secrets.get(SecretNames.v2Key("tmdb"), profile: id) == "k-123")
    #expect(secrets.get(SecretNames.apiKey("tmdb"), profile: id) == nil)
    #expect(SecretMigration.decode(secrets.get(SecretNames.v2Token("trakt"), profile: id) ?? "")?.accessToken == traktAccess)
}

@Test func testHydrateRestoresAfterReload() throws {
    let secrets = MemorySecretStore()
    let s = v2Stored()
    let (store, _, _) = v2Tiered()
    var snapshot: SecretSnapshot = [:]
    try store.save(s, stripSecrets: SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets))
    guard case .loaded(let loaded, let report) = ProfileStore(storage: store.storage).loadResult() else {
        Issue.record("expected .loaded"); return
    }
    #expect(report.isEmpty)
    #expect(loaded.profiles.allSatisfy { $0.syncTokens.isEmpty && SecretMigration.v2Entries(of: $0).isEmpty })
    var list = loaded.profiles
    #expect(SecretMigration.hydrate(&list, store: secrets) == 4)
    #expect(list == s.profiles)
    #expect(SecretMigration.hydrate(&list, store: secrets) == 0)
}

/// Downgrade to build 346: its start runs `copyIntoStore` (stage 1) on the stripped profiles. It deletes its own
/// entries, never the v2 ones; the next forward install gets every value back.
@Test func testDowngradeCannotDeleteV2() throws {
    let secrets = MemorySecretStore()
    let s = v2Stored()
    SecretMigration.copyIntoStore(profiles: s.profiles, store: secrets)   // stage 1 as build 346 left it
    var snapshot: SecretSnapshot = [:]
    #expect(SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets))
    let v2Before = SecretMigration.v2Snapshot(stored: s.profiles, store: secrets)
    let stripped = SecretMigration.stripped(s.profiles)
    #expect(SecretMigration.copyIntoStore(profiles: stripped, store: secrets) == 4)   // build 346 deletes stage 1
    #expect(secrets.get(SecretNames.apiKey("tmdb"), profile: s.profiles[0].id) == nil)
    #expect(SecretMigration.v2Snapshot(stored: s.profiles, store: secrets) == v2Before)
    // Build 346's write rule after a save (stage-1 snapshot) leaves v2 alone as well.
    _ = try SecretMigration.mirror(from: SecretMigration.snapshot(s.profiles), to: stripped, store: secrets)
    #expect(SecretMigration.v2Snapshot(stored: s.profiles, store: secrets) == v2Before)
    // Forward again.
    var list = stripped
    SecretMigration.hydrate(&list, store: secrets)
    #expect(list == s.profiles)
}

@Test func testStripWaitsForCompleteKeychain() throws {
    let secrets = MemorySecretStore()
    secrets.failsWriting = [SecretNames.v2Key("mdblist")]
    let s = v2Stored()
    let (store, kv, urls) = v2Tiered()
    var snapshot: SecretSnapshot = [:]
    let ok = SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets)
    #expect(!ok)
    #expect(!SecretMigration.v2Complete(s.profiles, store: secrets))
    try store.save(s, stripSecrets: ok)
    let main = try #require(kv.data(forKey: "blob.profiles.json"))
    #expect(contains(main, "md-77") && contains(main, "k-123") && contains(main, traktAccess))
    #expect(try allStoredBytes(kv, urls).filter { $0.0 == "profiles.json" }.allSatisfy { contains($0.1, "md-77") })
    // The Keychain works again: the next save mirrors the missing entry and may strip.
    secrets.failsWriting = []
    #expect(SecretMigration.mirrorV2(&snapshot, to: s.profiles, store: secrets))
    #expect(SecretMigration.v2Complete(s.profiles, store: secrets))
}

/// A removal that fails is retried: the entry is marked unknown, so a later deletion still reaches the store.
@Test func v2MirrorRetriesFailedEntries() throws {
    let secrets = MemorySecretStore()
    var p = v2Stored().profiles[0]
    var snapshot: SecretSnapshot = [:]
    #expect(SecretMigration.mirrorV2(&snapshot, to: [p], store: secrets))
    secrets.failsWriting = [SecretNames.v2Key("tmdb")]
    p.apiKeys["tmdb"] = "k-neu"
    #expect(!SecretMigration.mirrorV2(&snapshot, to: [p], store: secrets))
    secrets.failsWriting = []
    p.apiKeys["tmdb"] = nil
    #expect(SecretMigration.mirrorV2(&snapshot, to: [p], store: secrets))
    #expect(secrets.get(SecretNames.v2Key("tmdb"), profile: p.id) == nil)
    // A deleted profile loses its v2 entries.
    #expect(SecretMigration.mirrorV2(&snapshot, to: [], store: secrets))
    #expect(secrets.count(profile: p.id) == 0)
}

// MARK: Wave 2 task 6, fix round 1

/// Finding 1: a login under a name `hydrate` does not know stays in the file; save → reload → hydrate keeps it.
@Test func unknownTokenNameSurvivesStrippedSave() throws {
    let secrets = MemorySecretStore()
    var s = v2Stored()
    s.profiles[0].syncTokens["letterboxd"] = SyncToken(accessToken: "AT-third-5")
    let (store, _, _) = v2Tiered()
    var snapshot: SecretSnapshot = [:]
    let ok = SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets)
    #expect(ok)
    #expect(SecretMigration.mirrorV2(&snapshot, to: s.profiles, store: secrets))   // per-save gate agrees
    try store.save(s, stripSecrets: ok)
    var list = ProfileStore(storage: store.storage).load().profiles.profiles
    #expect(list[0].syncTokens["letterboxd"]?.accessToken == "AT-third-5")
    #expect(list[0].syncTokens["trakt"] == nil && list[0].apiKeys["tmdb"] == nil)
    SecretMigration.hydrate(&list, store: secrets)
    #expect(list == s.profiles)
    // The per-save gate is the start predicate: a snapshot that cannot give a value back closes it.
    #expect(!SecretMigration.restorable(s.profiles, store: SnapshotSecrets(snapshot: [:])))
    #expect(SecretMigration.restorable(s.profiles, store: SnapshotSecrets(snapshot: snapshot)))
}

/// Finding 2: a generation read with a report (a field this build ignores) keeps its bytes.
@Test func generationWithReportKeepsItsBytes() throws {
    let secrets = MemorySecretStore()
    let s = v2Stored()
    let (store, _, _) = v2Tiered()
    var json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as? [String: Any])
    var profiles = try #require(json["profiles"] as? [[String: Any]])
    var a = profiles[0]["appearance"] as? [String: Any] ?? [:]
    a["accent"] = "neonlila"
    profiles[0]["appearance"] = a
    json["profiles"] = profiles
    let lenient = try JSONSerialization.data(withJSONObject: json)
    #expect(try !ProfileStore.decodeReporting(lenient).report.isEmpty)
    try store.storage.write("profiles.json.1", lenient)
    #expect(ProfileStore.strippedCopy(lenient) == lenient)
    var snapshot: SecretSnapshot = [:]
    try store.save(s, stripSecrets: SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets))
    #expect(store.storage.read("profiles.json.1") == lenient)
}

/// Finding 3: plain generations are stripped by the first stripped save even without a due rotation; dates stay.
@Test func generationsStrippedWithoutRotation() throws {
    let secrets = MemorySecretStore()
    let s = v2Stored()
    let (store, kv, urls) = v2Tiered()
    let t = Date(timeIntervalSince1970: 1_700_000_000)
    var a = s; a.profiles[0].name = "A"
    var b = s; b.profiles[0].name = "B"
    try store.save(a, now: t)
    try store.save(b, now: t.addingTimeInterval(1))
    try store.save(s, now: t.addingTimeInterval(700))
    let datesBefore = store.dates()
    #expect(store.storage.read("profiles.json.1") != nil && store.storage.read("profiles.json.2") != nil)
    var snapshot: SecretSnapshot = [:]
    var c = s; c.profiles[0].name = "C"
    try store.save(c, now: t.addingTimeInterval(710), stripSecrets: SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets))
    #expect(store.dates() == datesBefore)   // no rotation, no new dates
    for (name, d) in try allStoredBytes(kv, urls) {
        #expect(!contains(d, "k-123") && !contains(d, traktAccess), "secret in \(name)")
    }
    // The generations keep their content apart from the secrets.
    let g1 = try ProfileStore.decode(#require(store.storage.read("profiles.json.1")))
    #expect(g1.profiles[0].name == "B" && g1.profiles[1].name == "Zweites")
    // A later plain rotation (gate closed) is stripped again by the next stripped save.
    try store.save(b, now: t.addingTimeInterval(1500))
    try store.save(a, now: t.addingTimeInterval(2200))   // rotates the plain B into `.1`
    #expect(contains(try #require(store.storage.read("profiles.json.1")), "k-123"))
    try store.save(c, now: t.addingTimeInterval(2201), stripSecrets: true)
    #expect(!contains(try #require(store.storage.read("profiles.json.1")), "k-123"))
}

/// Finding 4 (ruling): on recovery the frozen stage-1 copies fill only a profile v2 knows nothing about.
@Test func recoveryFillsFromStageOneOnlyWithoutV2() throws {
    let secrets = MemorySecretStore()
    let s = v2Stored()
    SecretMigration.copyIntoStore(profiles: s.profiles, store: secrets)   // stage 1 as build 346 left it
    // Profile 0 is known to v2; its TMDB key was removed in this build (v2 lacks it, stage 1 still has it).
    var p0 = s.profiles[0]; p0.apiKeys["tmdb"] = nil
    var snapshot: SecretSnapshot = [:]
    #expect(SecretMigration.alignV2([p0], snapshot: &snapshot, store: secrets))
    // Recovery: the file is gone, both profiles come back without secrets.
    var list = SecretMigration.stripped(s.profiles)
    SecretMigration.hydrate(&list, store: secrets)
    #expect(SecretMigration.fillMissingFromStageOne(&list, store: secrets) == 1)   // profile 1 only (mdblist)
    #expect(list[0].apiKeys["tmdb"] == nil)                       // removed key stays removed
    #expect(list[0].apiKeys[LogSignature.secretKey] == "log-v2")  // from v2
    #expect(list[1].apiKeys["mdblist"] == "md-77")                // no v2 entry: stage 1 fills
}

/// Final review F2: a profile v2 has seen once carries the marker; when every secret of it was removed in this build
/// (no v2 entry left), recovery still does not bring the frozen stage-1 copies back.
@Test func recoverySkipsStageOneForMigratedProfileWithoutSecrets() throws {
    let secrets = MemorySecretStore()
    let s = v2Stored()
    SecretMigration.copyIntoStore(profiles: s.profiles, store: secrets)   // stage 1 as build 346 left it
    var snapshot: SecretSnapshot = [:]
    #expect(SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets))
    #expect(secrets.get(SecretNames.v2Migrated, profile: s.profiles[0].id) == "1")
    // Every secret of profile 0 removed in this build: v2 holds nothing for it, stage 1 still has all.
    var cleared = s.profiles; cleared[0].apiKeys = [:]; cleared[0].syncTokens = [:]
    #expect(SecretMigration.mirrorV2(&snapshot, to: cleared, store: secrets))
    #expect(SecretMigration.v2Snapshot(stored: [cleared[0]], store: secrets)[cleared[0].id] == [:])
    var list = SecretMigration.stripped(s.profiles)
    SecretMigration.hydrate(&list, store: secrets)
    #expect(SecretMigration.fillMissingFromStageOne(&list, store: secrets) == 0)
    #expect(list[0].apiKeys.isEmpty && list[0].syncTokens.isEmpty)
    #expect(list[1].apiKeys["mdblist"] == "md-77")   // from v2
    // A profile v2 never saw (no marker) is filled from stage 1 as before.
    let fresh = MemorySecretStore()
    SecretMigration.copyIntoStore(profiles: s.profiles, store: fresh)
    var plain = SecretMigration.stripped(s.profiles)
    #expect(SecretMigration.fillMissingFromStageOne(&plain, store: fresh) == 4)
    #expect(plain[0].apiKeys["tmdb"] == "k-123" && plain[1].apiKeys["mdblist"] == "md-77")
    // Deleting the profile removes the marker too.
    try secrets.removeAll(profile: s.profiles[0].id)
    #expect(secrets.get(SecretNames.v2Migrated, profile: s.profiles[0].id) == nil)
}

/// Final review F2: the marker is bookkeeping, never a secret: not in snapshots, entries, hydrate, the gate or backups.
@Test func migrationMarkerIsNeverASecret() throws {
    let secrets = MemorySecretStore()
    var s = v2Stored()
    var snapshot: SecretSnapshot = [:]
    #expect(SecretMigration.alignV2(s.profiles, snapshot: &snapshot, store: secrets))
    // A profile created later is marked once its secrets are mirrored.
    var third = Profile.makeDefault(name: "Drittes"); third.apiKeys = ["torbox": "tb-1"]
    s.profiles.append(third)
    #expect(SecretMigration.mirrorV2(&snapshot, to: s.profiles, store: secrets))
    for p in s.profiles { #expect(secrets.get(SecretNames.v2Migrated, profile: p.id) == "1") }
    let marker = SecretNames.v2Migrated
    #expect(!snapshot.values.contains { $0[marker] != nil })
    #expect(!SecretMigration.v2Snapshot(stored: s.profiles, store: secrets).values.contains { $0[marker] != nil })
    var back = SecretMigration.stripped(s.profiles)
    #expect(SecretMigration.hydrate(&back, store: secrets) == 5)   // tmdb, log, trakt, mdblist, torbox
    #expect(back == s.profiles)
    #expect(SecretMigration.restorable(s.profiles, store: secrets))
    for p in back { #expect(SecretMigration.entries(of: p)[marker] == nil && p.apiKeys["migrated"] == nil) }
    let restored = Backup(profiles: s).withoutSecrets().profiles.keepingSecrets(from: s.profiles, store: secrets).profiles
    let texts = [try Backup(profiles: s).encoded(), try Backup(profiles: s).withoutSecrets().encoded(),
                 try JSONEncoder().encode(restored), try JSONEncoder().encode(s)]
    for t in texts { #expect(!String(decoding: t, as: UTF8.self).contains("migrated")) }
}
