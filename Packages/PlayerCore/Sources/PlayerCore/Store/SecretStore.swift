import Foundation

/// Task 2.2 (SEC-14, E-15): place for API keys and sync logins outside `profiles.json` (the app uses the Keychain,
/// tests `MemorySecretStore`). Entries are per profile and name; an empty or nil value deletes the entry.
public protocol SecretStore: Sendable {
    func get(_ name: String, profile: UUID) -> String?
    func set(_ value: String?, name: String, profile: UUID) throws
    func removeAll(profile: UUID) throws
}

/// Thread-safe in-memory store for tests and as a stand-in.
public final class MemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID: [String: String]] = [:]
    private var failing: Set<String> = []

    public init() {}

    /// Tests: writing (or deleting) an entry with one of these names throws, as a refusing Keychain would.
    public var failsWriting: Set<String> {
        get { lock.withLock { failing } }
        set { lock.withLock { failing = newValue } }
    }

    public func get(_ name: String, profile: UUID) -> String? {
        lock.lock(); defer { lock.unlock() }
        return values[profile]?[name]
    }

    public func set(_ value: String?, name: String, profile: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        if failing.contains(name) { throw MemorySecretStoreError.refused(name) }
        if let value, !value.isEmpty { values[profile, default: [:]][name] = value } else { values[profile]?[name] = nil }
    }

    public func removeAll(profile: UUID) throws {
        lock.lock(); defer { lock.unlock() }
        values[profile] = nil
    }

    /// Number of entries of a profile (tests).
    public func count(profile: UUID) -> Int {
        lock.lock(); defer { lock.unlock() }
        return values[profile]?.count ?? 0
    }
}

public enum MemorySecretStoreError: Error, Equatable { case refused(String) }

/// Entry names in the store: `key.<apiKeys name>` and `token.<service>` (the token as JSON).
public enum SecretNames {
    public static func apiKey(_ k: String) -> String { "key." + k }
    public static func token(_ s: String) -> String { "token." + s }
    /// Wave 2 task 6 (W2-1 A): own name space for the only copy of the secrets once `profiles.json` is stripped.
    /// Build 346 (stage 1) deletes `key.*`/`token.*` entries its profiles lack, but never reads or deletes these.
    public static func v2Key(_ k: String) -> String { "v2.key." + k }
    public static func v2Token(_ s: String) -> String { "v2.token." + s }
    /// Final review F2: per-profile marker (value "1") once the profile's secrets were mirrored to v2 the first time.
    /// Bookkeeping, never a secret: no snapshot, entry list, backup or export holds it; `removeAll` deletes it.
    public static let v2Migrated = "v2.migrated"
}

/// What the store holds per profile: entry name → value. Used to find changed and removed entries on save.
public typealias SecretSnapshot = [UUID: [String: String]]

/// Task 2.2, stage 1 (double bookkeeping): profiles keep their secrets (format unchanged, Build 1 reads them);
/// the store gets a copy. Write rule: both. At a normal start the profile wins; the store fills gaps only on recovery.
public enum SecretMigration {
    private static let encoder: JSONEncoder = { let e = JSONEncoder(); e.outputFormatting = .sortedKeys; return e }()

    static func encode(_ t: SyncToken) -> String? { (try? encoder.encode(t)).map { String(decoding: $0, as: UTF8.self) } }
    static func decode(_ s: String) -> SyncToken? { try? JSONDecoder().decode(SyncToken.self, from: Data(s.utf8)) }

    /// The secrets of a profile as store entries (empty keys left out).
    public static func entries(of p: Profile) -> [String: String] {
        var e: [String: String] = [:]
        for (k, v) in p.apiKeys where !v.isEmpty { e[SecretNames.apiKey(k)] = v }
        for (s, t) in p.syncTokens { if let j = encode(t) { e[SecretNames.token(s)] = j } }
        return e
    }

    public static func snapshot(_ profiles: [Profile]) -> SecretSnapshot {
        Dictionary(profiles.map { ($0.id, entries(of: $0)) }, uniquingKeysWith: { a, _ in a })
    }

    /// Key names checked in the store even when the profile lacks them (removal at start, fill on recovery).
    public static let knownKeys = ["tmdb", "mdblist", "trakt_id", "trakt_secret", "simkl_id", "torbox",
                                   LogSignature.secretKey, AtvloadlyAddress.key]
    public static let knownTokens = ["trakt", "simkl"]

    /// All entry names worth checking for a profile: its own plus the known ones.
    static func names(of p: Profile) -> Set<String> {
        Set(Set(p.apiKeys.keys).union(knownKeys).map(SecretNames.apiKey))
            .union(Set(p.syncTokens.keys).union(knownTokens).map(SecretNames.token))
    }

    /// The login kept in the store (nil without one).
    public static func token(_ s: String, profile id: UUID, store: SecretStore) -> SyncToken? {
        store.get(SecretNames.token(s), profile: id).flatMap(decode)
    }

    /// Runs at every normal start and on retry. Fix round 1 (ruling): the loaded profile is authoritative, because
    /// Build 2 writes both places, so a difference can only come from Build 1 after a rollback (or a crash between
    /// the two writes). Adds and replaces entries, removes entries the profile no longer has. Never touches the
    /// profiles. Repeatable; returns the number of entries changed. Errors of single entries are skipped (the
    /// profile still holds the value; the next start tries again).
    @discardableResult
    public static func copyIntoStore(profiles: [Profile], store: SecretStore) -> Int {
        var n = 0
        for p in profiles {
            let want = entries(of: p)
            for name in names(of: p) {
                let value = want[name]
                if store.get(name, profile: p.id) == value { continue }
                if (try? store.set(value, name: name, profile: p.id)) != nil { n += 1 }
            }
        }
        return n
    }

    /// Recovery only (an older version restored, the profile file lost or reset): fills secrets the profiles lack
    /// from the store. Never replaces a value the profile has. Returns the number of values filled.
    @discardableResult
    public static func fillMissing(_ profiles: inout [Profile], store: SecretStore) -> Int {
        var n = 0
        for i in profiles.indices {
            let p = profiles[i]
            for k in Set(p.apiKeys.keys).union(knownKeys) where (p.apiKeys[k] ?? "").isEmpty {
                if let v = store.get(SecretNames.apiKey(k), profile: p.id) { profiles[i].apiKeys[k] = v; n += 1 }
            }
            for s in knownTokens where p.syncTokens[s] == nil {
                if let t = token(s, profile: p.id, store: store) { profiles[i].syncTokens[s] = t; n += 1 }
            }
        }
        return n
    }

    /// Write rule after a save: writes changed entries, deletes removed ones and the entries of removed profiles.
    /// Returns the new snapshot; on an error the caller keeps the old one (the next save tries again).
    public static func mirror(from old: SecretSnapshot, to profiles: [Profile], store: SecretStore) throws -> SecretSnapshot {
        let new = snapshot(profiles)
        for (id, entries) in new {
            let before = old[id] ?? [:]
            for (name, value) in entries where before[name] != value {
                try store.set(value, name: name, profile: id)
            }
            for name in before.keys where entries[name] == nil { try store.set(nil, name: name, profile: id) }
        }
        for id in old.keys where new[id] == nil { try store.removeAll(profile: id) }
        return new
    }
}

/// Wave 2 task 6 (2.4a, SEC-04, user decision W2-1 A): API keys and sync logins only in the Keychain.
/// - The bytes written to storage are `stripped` (the known API keys and logins out); the profiles in memory stay
///   hydrated, so clients, token renewal, the sealed backup and the phone page keep the real values.
/// - The values live under `v2.*` names (`mirrorV2`), which build 346 never touches: after a downgrade it runs
///   without keys (and deletes its own stage-1 entries), and the next forward install gets everything back
///   through `hydrate`. Stage-1 names are left to build 346 (read only, on recovery, through `fillMissing`).
/// - `stripped`, `v2Entries` and `hydrate` cover the same names (`knownKeys`, `knownTokens`); anything else stays in
///   the file. Gate (`restorable`, at start against the store, with every save against the confirmed snapshot): a
///   save is stripped only when reading the stripped profiles back through `hydrate` gives every secret they hold.
///   Otherwise the plain text stays: a failing Keychain never costs a value.
extension SecretMigration {
    /// Marks a snapshot entry whose write failed: never equal to a wanted value, so the next mirror writes or
    /// deletes it again.
    static let unknownEntry = "\u{0}unknown"

    /// The secrets `stripped` takes out of a profile, as v2 store entries (empty keys left out).
    public static func v2Entries(of p: Profile) -> [String: String] {
        var e: [String: String] = [:]
        for k in knownKeys { if let v = p.apiKeys[k], !v.isEmpty { e[SecretNames.v2Key(k)] = v } }
        for s in knownTokens { if let t = p.syncTokens[s], let j = encode(t) { e[SecretNames.v2Token(s)] = j } }
        return e
    }

    /// All v2 entry names (the same for every profile: only what `hydrate` can read back).
    static let v2Names: Set<String> = Set(knownKeys.map(SecretNames.v2Key)).union(knownTokens.map(SecretNames.v2Token))

    /// The profiles as they go to storage: the known API keys and the known logins out, everything else unchanged
    /// (a login under another name stays in the file, `hydrate` could not bring it back).
    public static func stripped(_ profiles: [Profile]) -> [Profile] {
        profiles.map { p in
            var p = p
            for k in knownKeys { p.apiKeys[k] = nil }
            for t in knownTokens { p.syncTokens[t] = nil }
            return p
        }
    }

    /// After a load: fills the known API keys and logins a profile lacks from `v2.*`. A value the profile holds stays
    /// (it was written in plain text, e.g. by build 346 after a downgrade, and is the newer one); `mirrorV2` then
    /// copies it to v2. Returns the number of values filled.
    @discardableResult
    public static func hydrate(_ profiles: inout [Profile], store: SecretStore) -> Int {
        var n = 0
        for i in profiles.indices {
            let id = profiles[i].id
            for k in knownKeys where (profiles[i].apiKeys[k] ?? "").isEmpty {
                if let v = store.get(SecretNames.v2Key(k), profile: id) { profiles[i].apiKeys[k] = v; n += 1 }
            }
            for s in knownTokens where profiles[i].syncTokens[s] == nil {
                if let t = store.get(SecretNames.v2Token(s), profile: id).flatMap(decode) { profiles[i].syncTokens[s] = t; n += 1 }
            }
        }
        return n
    }

    /// What the store holds under v2 names for these profiles (start of `mirrorV2` bookkeeping).
    public static func v2Snapshot(stored profiles: [Profile], store: SecretStore) -> SecretSnapshot {
        var out: SecretSnapshot = [:]
        for p in profiles {
            var e: [String: String] = [:]
            for name in v2Names { if let v = store.get(name, profile: p.id) { e[name] = v } }
            out[p.id] = e
        }
        return out
    }

    /// Write rule of task 6: the v2 entries follow the profiles. `snapshot` is what the store holds; it is updated
    /// entry by entry (a failed entry is marked unknown, so the next call writes or deletes it again). Every write is
    /// read back. Entries of profiles no longer in `profiles` go (`removeAll`; retried while it fails). Returns the
    /// gate: every write went through and the confirmed snapshot passes `restorable` (the same predicate as at
    /// start, checked against the snapshot instead of the Keychain), i.e. a stripped save loses nothing.
    @discardableResult
    public static func mirrorV2(_ snapshot: inout SecretSnapshot, to profiles: [Profile], store: SecretStore) -> Bool {
        var complete = true
        var ids = Set<UUID>()
        for p in profiles {
            ids.insert(p.id)
            let want = v2Entries(of: p)
            let seen = snapshot[p.id] != nil
            var have = snapshot[p.id] ?? [:]
            for name in Set(want.keys).union(have.keys) where have[name] != want[name] {
                let value = want[name]
                if (try? store.set(value, name: name, profile: p.id)) != nil, store.get(name, profile: p.id) == value {
                    have[name] = value
                } else {
                    have[name] = unknownEntry
                    complete = false
                }
            }
            snapshot[p.id] = have
            // A profile new to the bookkeeping (created or restored since the start) is marked once v2 holds it.
            if !seen { markMigrated(p.id, snapshot: have, store: store) }
        }
        for id in snapshot.keys where !ids.contains(id) {
            if (try? store.removeAll(profile: id)) != nil { snapshot[id] = nil }
        }
        return complete && restorable(profiles, store: SnapshotSecrets(snapshot: snapshot))
    }

    /// The gate: reading the stripped profiles back through `hydrate` gives every secret they hold now (all API keys
    /// and all logins, not only the known names).
    public static func restorable(_ profiles: [Profile], store: SecretStore) -> Bool {
        var back = stripped(profiles)
        hydrate(&back, store: store)
        return zip(profiles, back).allSatisfy { entries(of: $0) == entries(of: $1) }
    }

    /// The gate at start, against the store itself.
    public static func v2Complete(_ profiles: [Profile], store: SecretStore) -> Bool { restorable(profiles, store: store) }

    /// Final review F2: writes the profile's marker once every v2 entry of it is confirmed (`snapshot` without an
    /// unknown entry); a failed write is tried again at the next start. Reads first, so a start writes nothing new.
    static func markMigrated(_ id: UUID, snapshot: [String: String], store: SecretStore) {
        guard !snapshot.values.contains(unknownEntry), store.get(SecretNames.v2Migrated, profile: id) != "1" else { return }
        try? store.set("1", name: SecretNames.v2Migrated, profile: id)
    }

    /// Recovery (fix round 1, ruling): fills gaps from the stage-1 names only for a profile v2 never saw: no v2 entry
    /// and no marker (final review F2: a profile whose secrets were all removed in this build has no v2 entry left).
    /// Stage-1 entries are frozen copies since this build; for a profile v2 knows, a key or login missing there was
    /// removed on purpose and must not come back. Returns the number of values filled.
    @discardableResult
    public static func fillMissingFromStageOne(_ profiles: inout [Profile], store: SecretStore) -> Int {
        var n = 0
        for i in profiles.indices {
            let id = profiles[i].id
            guard store.get(SecretNames.v2Migrated, profile: id) == nil,
                  !v2Names.contains(where: { store.get($0, profile: id) != nil }) else { continue }
            var one = [profiles[i]]
            n += fillMissing(&one, store: store)
            profiles[i] = one[0]
        }
        return n
    }

    /// Start (and after the profiles were replaced): reads what v2 holds, writes the differences and checks the gate.
    /// Returns whether saves may be stripped.
    public static func alignV2(_ profiles: [Profile], snapshot: inout SecretSnapshot, store: SecretStore) -> Bool {
        snapshot = v2Snapshot(stored: profiles, store: store)
        let mirrored = mirrorV2(&snapshot, to: profiles, store: store)
        for p in profiles { markMigrated(p.id, snapshot: snapshot[p.id] ?? [:], store: store) }
        return mirrored && v2Complete(profiles, store: store)
    }
}

/// Read-only view of a confirmed snapshot (the per-save gate without Keychain reads).
struct SnapshotSecrets: SecretStore {
    let snapshot: SecretSnapshot
    func get(_ name: String, profile: UUID) -> String? {
        snapshot[profile]?[name].flatMap { $0 == SecretMigration.unknownEntry ? nil : $0 }
    }
    func set(_ value: String?, name: String, profile: UUID) throws {}
    func removeAll(profile: UUID) throws {}
}

extension StoredProfiles {
    /// Task 6: what `ProfileStore.save(stripSecrets: true)` writes.
    public func strippingSecrets() -> StoredProfiles {
        var s = self
        s.profiles = SecretMigration.stripped(profiles)
        return s
    }
}
