import Foundation
import PlayerCore

/// App-Ablage: kleine Blöcke LZFSE-komprimiert in UserDefaults (dauerhaft, Profile mit festem Vorbehalt),
/// große nur als Datei (Regeln in `TieredBlobStorage`). tvOS bricht die App ab, wenn die UserDefaults-Domäne
/// ~1 MB übersteigt. Dateien: Application Support, falls dort wirklich schreibbar (tvOS verweigert es oft
/// mit Code 513), und immer Caches/Player als zweite Kopie (darf das System bei Platzmangel leeren).
struct DefaultsStorage: BlobStorage, BlobCopies, BlobNames, BlobCandidates {
    let tiered: TieredBlobStorage

    /// Baut die Ablage, verschiebt einmalig zu große Alt-Einträge und loggt die Defaults-Größe.
    @MainActor init() {
        let fm = FileManager.default
        let support = FileBlobStorage(directory: fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Player", isDirectory: true))
        let caches = FileBlobStorage(directory: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Player", isDirectory: true))
        let supportOK = support.isWritable
        // Lesen immer aus beiden Ordnern, schreiben nur in die beschreibbaren.
        tiered = TieredBlobStorage(defaults: UserDefaultsBlobs(), directories: [support, caches],
                                   writeDirectories: [support, caches].filter { $0.directory == caches.directory || supportOK },
                                   compress: { try? ($0 as NSData).compressed(using: .lzfse) as Data },
                                   decompress: { try? ($0 as NSData).decompressed(using: .lzfse) as Data },
                                   onProfilesFileOnly: { bytes in
                                       Task { @MainActor in
                                           RemoteLog.error("speicher", "Profile nur als Datei gespeichert (\(DefaultsStorage.kb(bytes)), nicht in UserDefaults)")
                                       }
                                   },
                                   onProgressFileOnly: { name in
                                       // Task 2.6 (S-10): once per app run, visible under System › Diagnose (LogRing).
                                       Task { @MainActor in
                                           guard !DefaultsStorage.progressFileOnlyReported else { return }
                                           DefaultsStorage.progressFileOnlyReported = true
                                           RemoteLog.error("speicher", "Fortschritt nur als Datei gespeichert (\(name), nicht in UserDefaults) · Caches kann tvOS leeren")
                                           // Wave 2 task 2: also visible to the user (AppModel shows it as `lastError`).
                                           DefaultsStorage.onProgressFileOnlyFirst?()
                                       }
                                   },
                                   onCacheEvicted: { name in
                                       // Wave 2 task 1: user data took the room; the cache stays readable from its file.
                                       Task { @MainActor in
                                           RemoteLog.info("speicher", "Zwischenspeicher \(name) aus UserDefaults verdrängt (Nutzerdaten haben Vorrang)")
                                       }
                                   })
        // Wave 2 task 2: tvOS warns above 512 KB; the budget keeps below, but if it fires anyway, caches go to files.
        let observed = tiered
        _ = NotificationCenter.default.addObserver(
            forName: UserDefaults.sizeLimitExceededNotification, object: nil, queue: nil) { _ in
            // The handler runs on the posting thread, possibly inside a `set` that holds the storage lock (the lock is
            // not recursive): leave that call stack before `evictCaches()` takes it.
            DispatchQueue.global(qos: .utility).async {
                let n = observed.evictCaches().count
                Task { @MainActor in RemoteLog.error("speicher", "tvOS meldet UserDefaults über 512 KB · \(n) Zwischenspeicher verdrängt") }
            }
        }
        // Phase 0a: a UserDefaults copy older than its file means a UserDefaults write was lost (the file wins now).
        let overtaken = tiered.overtakenDefaults()
        if !overtaken.isEmpty { RemoteLog.error("speicher", "UserDefaults-Kopie älter als Datei, Datei gilt: \(overtaken)") }
        let m = tiered.migrate()
        if !m.moved.isEmpty || !m.failed.isEmpty {
            RemoteLog.info("speicher", "Migration: verschoben \(m.moved) · behalten \(m.kept) · fehlgeschlagen \(m.failed)")
        }
        RemoteLog.info("speicher", Self.summary(tiered: tiered, filesIn: supportOK ? "Application Support + Caches" : "Caches"))
        RemoteLog.info("speicher", Self.domainSizeLine())
        if tiered.read(TieredBlobStorage.profileName) == nil { RemoteLog.error("speicher", "Profile fehlen – Standard angelegt") }
    }

    /// Task 2.6: the "Fortschritt nur als Datei" line was already logged in this run.
    @MainActor static var progressFileOnlyReported = false
    /// Wave 2 task 2: called once per run with the first "progress only as a file" report (set by `AppModel`).
    @MainActor static var onProgressFileOnlyFirst: (() -> Void)?

    func read(_ name: String) -> Data? { tiered.read(name) }
    func write(_ name: String, _ data: Data) throws { try tiered.write(name, data) }
    func remove(_ name: String) { tiered.remove(name) }
    /// Task 1.3: every copy (UserDefaults, Application Support, Caches) for the profile recovery list.
    func copies(_ name: String) -> [BlobCopy] { tiered.copies(name) }
    /// Task 2.4: every block name (UserDefaults and files), for deleting a profile's blocks.
    func blobNames() -> [String] { tiered.blobNames() }
    /// Phase 0a.1: every distinct readable copy, best first; `ProgressStore.load` falls back to the next one when
    /// the best copy is damaged. Without this forward the fallback never runs in the app.
    func rankedPayloads(_ name: String) -> [Data] { tiered.rankedPayloads(name) }

    /// Gesamtgröße der App-Domäne in UserDefaults (binäre Plist wie bei cfprefsd) plus die Blöcke einzeln.
    static func summary(tiered: TieredBlobStorage, filesIn: String) -> String {
        let domain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        let total = (try? PropertyListSerialization.data(fromPropertyList: domain, format: .binary, options: 0).count) ?? 0
        let blobs = tiered.defaultsSizes().sorted { $0.value > $1.value }
            .map { "\($0.key) \(kb($0.value))" }.joined(separator: ", ")
        return "Defaults \(kb(total)) (\(domain.count) Schlüssel) · Blöcke: \(blobs.isEmpty ? "keine" : blobs) · Dateien in \(filesIn)"
    }

    static func kb(_ b: Int) -> String { String(format: "%.1f KB", Double(b) / 1024) }

    /// Final review F5: the 480 KB budget counts only the blocks (`blob.*`, profile generations); other keys
    /// (`collectionlinkmeta.*`, kit settings, `seq.`/`rev.` records) lie outside it. Once per start: the whole domain
    /// against the budgeted part (Data by its length, strings by UTF-8 bytes, other values roughly; keys included).
    static func domainSizeLine() -> String {
        let domain = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
        let generations = Set(TieredBlobStorage.generationKeys.values)
        var total = 0, blocks = 0
        for (key, value) in domain {
            let n = key.utf8.count + roughSize(value)
            total += n
            if key.hasPrefix(TieredBlobStorage.prefix) || generations.contains(key) { blocks += n }
        }
        return "UserDefaults gesamt \(total / 1024) KB, davon Blöcke \(blocks / 1024) KB (Apple-Warnung ab 512 KB)"
    }

    private static func roughSize(_ value: Any) -> Int {
        switch value {
        case let d as Data: return d.count
        case let s as String: return s.utf8.count
        case let a as [Any]: return a.reduce(0) { $0 + roughSize($1) }
        case let d as [String: Any]: return d.reduce(0) { $0 + $1.key.utf8.count + roughSize($1.value) }
        default: return 8
        }
    }
}

/// UserDefaults als Schlüssel-Wert-Ablage für `TieredBlobStorage`.
struct UserDefaultsBlobs: KeyValueBlobs {
    func data(forKey key: String) -> Data? { UserDefaults.standard.data(forKey: key) }
    func set(_ data: Data, forKey key: String) { UserDefaults.standard.set(data, forKey: key) }
    func remove(forKey key: String) { UserDefaults.standard.removeObject(forKey: key) }
    func keys(withPrefix prefix: String) -> [String] {
        guard let id = Bundle.main.bundleIdentifier, let d = UserDefaults.standard.persistentDomain(forName: id) else { return [] }
        return d.keys.filter { $0.hasPrefix(prefix) }
    }
}
