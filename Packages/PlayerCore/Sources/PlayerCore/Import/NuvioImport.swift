import Foundation

public struct NuvioImportResult: Sendable {
    public var collections: [MediaCollection]
    public var skippedSources: Int
    /// Addon-Kataloge ohne bekannte Manifest-URL; werden aktiv, sobald das Addon installiert ist.
    public var pendingAddonSources: [CatalogSource]
    /// Hinweise mit Anzahl, z. B. `tmdb PERSON übersprungen` oder `Addon-Genre ignoriert`.
    public var warnings: [String: Int] = [:]

    /// Package C (A-2): only the entries that could not be read.
    public var unreadable: [String: Int] { warnings.filter { $0.key.hasSuffix("unlesbar") } }

    /// Media snapshot for the next refresh. After a partial read the tiles it lacks keep their `previous` entry;
    /// without it the next good refresh would overwrite the user's own images.
    public func media(of stored: [MediaCollection], previous: [String: FolderMedia]?) -> [String: FolderMedia] {
        let new = NuvioImport.media(of: stored)
        guard !unreadable.isEmpty, let previous else { return new }
        return previous.merging(new) { _, fresh in fresh }
    }
}

/// Liest den Collections-Export von Nuvio (`nuvio-collections-*.json`).
public enum NuvioImport {
    public static func parse(_ data: Data) throws -> NuvioImportResult {
        // Package C (A-2): an unreadable entry is skipped and counted; only a file without any readable one fails.
        let list = try JSONDecoder().decode(LossyList<RawCollection>.self, from: data)
        guard !list.items.isEmpty || list.failed == 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "no readable collection"))
        }
        let raw = list.items
        var skipped = 0
        var warnings: [String: Int] = [:]
        if list.failed > 0 { warnings["Sammlung unlesbar"] = list.failed }
        var pending: [CatalogSource] = []
        var order: [String] = []
        var byTitle: [String: MediaCollection] = [:]

        for rc in raw {
            var folders: [Folder] = []
            let ctitle = rc.title ?? "?"
            if rc.unreadable > 0 { warnings["Kachel unlesbar", default: 0] += rc.unreadable }
            for rf in rc.folders ?? [] {
                var sources: [CatalogSource] = []
                skipped += rf.unreadable
                if rf.unreadable > 0 { warnings["Quelle unlesbar", default: 0] += rf.unreadable }
                // `catalogSources` = altes Feld für Addon-Kataloge (ohne `provider`).
                for rs in (rf.sources ?? []) + (rf.catalogSources ?? []) {
                    guard let s = map(rs, warn: { warnings[$0, default: 0] += 1 }) else { skipped += 1; continue }
                    if case .addon = s.kind { pending.append(s) }
                    sources.append(s)
                }
                let ftitle = rf.title ?? "?"
                // Wave F-o: `focusGifEnabled == false` also switches the focus video off (exports set both together).
                // The WebM variant is never taken (tvOS cannot play it); unplayable addresses fall back to the GIF.
                let motionOn = rf.focusGifEnabled != false
                folders.append(Folder(id: rf.id ?? "nuvio.folder." + stableHash(ctitle + "|" + ftitle), title: ftitle,
                                      coverImage: rf.coverImageUrl, logo: rf.titleLogoUrl, backdrop: rf.heroBackdropUrl,
                                      sources: sources, focusGif: motionOn ? rf.focusGifUrl : nil,
                                      focusVideo: motionOn ? FocusVideoURL.playable(rf.focusVideoUrl) : nil,
                                      heroVideo: FocusVideoURL.playable(rf.heroVideoUrl)))
            }
            let title = ctitle
            if var existing = byTitle[title] {
                existing.folders = mergeFolders(existing.folders, folders)
                byTitle[title] = existing
            } else {
                order.append(title)
                byTitle[title] = MediaCollection(id: rc.id ?? "nuvio.collection." + stableHash(title), title: title,
                                            folders: mergeFolders([], folders))
            }
        }
        var seen = Set<String>()
        pending = pending.filter { seen.insert($0.id).inserted }
        return NuvioImportResult(collections: order.compactMap { byTitle[$0] }, skippedSources: skipped, pendingAddonSources: pending,
                                 warnings: warnings)
    }

    public static func mergeFolders(_ a: [Folder], _ b: [Folder]) -> [Folder] {
        var out = a
        for f in b {
            if let i = out.firstIndex(where: { $0.title == f.title }) {
                var ids = Set(out[i].sources.map(\.id))
                out[i].sources += f.sources.filter { ids.insert($0.id).inserted }
                out[i].coverImage = out[i].coverImage ?? f.coverImage
                out[i].logo = out[i].logo ?? f.logo
                out[i].backdrop = out[i].backdrop ?? f.backdrop
                out[i].focusGif = out[i].focusGif ?? f.focusGif
                out[i].focusVideo = out[i].focusVideo ?? f.focusVideo
                out[i].heroVideo = out[i].heroVideo ?? f.heroVideo
            } else {
                var f = f
                var seen = Set<String>()
                f.sources = f.sources.filter { seen.insert($0.id).inserted }
                out.append(f)
            }
        }
        return out
    }

    /// Wave F-o round 3: "Aktualisieren" of a stored link. Like `mergeFolders`, but the media addresses (still, logo,
    /// backdrop, GIF, video, hero video) of a matching folder come from the fresh export. A field the user changed
    /// since the last import (it differs from `previous`) is kept. `previous`: key `collection|folder` → media of the
    /// last import (nil entry = no snapshot: the fresh export wins).
    public static func refreshFolders(_ current: [Folder], fresh: [Folder], collection: String,
                                      previous: [String: FolderMedia]) -> [Folder] {
        var out = current
        for f in fresh {
            guard let i = out.firstIndex(where: { $0.title == f.title }) else {
                out = mergeFolders(out, [f])
                continue
            }
            var ids = Set(out[i].sources.map(\.id))
            out[i].sources += f.sources.filter { ids.insert($0.id).inserted }
            let old = previous[collection + "|" + f.title]
            let now = FolderMedia(out[i]), new = FolderMedia(f)
            func pick(_ k: KeyPath<FolderMedia, String?>) -> String? {
                guard let old else { return new[keyPath: k] }
                return now[keyPath: k] == old[keyPath: k] ? new[keyPath: k] : now[keyPath: k]
            }
            out[i].coverImage = pick(\.cover); out[i].logo = pick(\.logo); out[i].backdrop = pick(\.backdrop)
            out[i].focusGif = pick(\.gif); out[i].focusVideo = pick(\.video); out[i].heroVideo = pick(\.hero)
        }
        return out
    }

    /// Snapshot of the media addresses of imported collections (for `refreshFolders`).
    public static func media(of collections: [MediaCollection]) -> [String: FolderMedia] {
        var out: [String: FolderMedia] = [:]
        for c in collections { for f in c.folders where out[c.title + "|" + f.title] == nil { out[c.title + "|" + f.title] = FolderMedia(f) } }
        return out
    }

    static func mediaType(_ s: String?) -> MediaType {
        switch s?.lowercased() {
        case "movie": .movie
        case "tv", "series", "show": .series
        default: .both
        }
    }

    /// `releaseDateGte` → `primary_release_date.gte` (Film) / `first_air_date.gte` (Serie), `voteCountGte` → `vote_count.gte`,
    /// sonst camelCase → snake_case. `sortBy` wird separat behandelt.
    static func tmdbKey(camel k: String, mediaType: MediaType) -> String? {
        if k == "sortBy" { return nil }
        if k == "year" { return mediaType == .series ? "first_air_date_year" : "primary_release_year" }
        var base = k, suffix = ""
        for s in ["Gte", "Lte"] where k.hasSuffix(s) { base = String(k.dropLast(3)); suffix = "." + s.lowercased() }
        if base == "releaseDate" { return (mediaType == .series ? "first_air_date" : "primary_release_date") + suffix }
        var out = ""
        for ch in base { if ch.isUppercase { out += "_" + ch.lowercased() } else { out.append(ch) } }
        return out + suffix
    }

    /// Datums-Filter und -Sortierung auf den Medientyp umschreiben (`/discover/tv` kennt nur `first_air_date…`).
    static func normalizeDateKey(_ k: String, mediaType: MediaType) -> String {
        switch mediaType {
        case .series:
            if k == "year" || k == "primary_release_year" { return "first_air_date_year" }
            for p in ["primary_release_date", "release_date"] where k.hasPrefix(p) { return "first_air_date" + k.dropFirst(p.count) }
        case .movie:
            if k == "year" || k == "first_air_date_year" { return "primary_release_year" }
            if k.hasPrefix("first_air_date") { return "primary_release_date" + k.dropFirst("first_air_date".count) }
        case .both: break
        }
        return k
    }

    /// Sortierung je Medientyp (`primary_release_date.desc` ↔ `first_air_date.desc`); leer/`original` = Reihenfolge der Quelle.
    static func convertSort(_ s: String?, mediaType: MediaType) -> String? {
        guard let s, !s.isEmpty, s != "original" else { return nil }
        return normalizeDateKey(s, mediaType: mediaType)
    }

    /// Reproduzierbarer Kurzschlüssel (FNV-1a 64), damit ein zweiter Import keine Dubletten erzeugt.
    public static func stableHash(_ s: String) -> String {
        var h: UInt64 = 0xcbf29ce484222325
        for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return String(h, radix: 16)
    }

    /// Quellen-Schlüssel aus dem Inhalt, wenn der Export keine `id` mitbringt.
    static func sourceKey(_ parts: [String?]) -> String {
        parts.map { $0 ?? "" }.joined(separator: "|")
    }

    static func map(_ r: RawSource, warn: (String) -> Void = { _ in }) -> CatalogSource? {
        let title = r.title ?? r.name ?? "?"
        let provider = r.provider ?? "addon"   // ältere Exporte ohne `provider` sind Addon-Kataloge
        switch provider {
        case "tmdb":
            let mt = mediaType(r.mediaType)
            let sort = convertSort(r.sortBy, mediaType: mt)
            let type = r.tmdbSourceType ?? ""
            switch type {
            case "DISCOVER":
                // Nuvio speichert jeden Filter doppelt (camelCase + snake_case); TMDB braucht snake_case.
                // Manche Filter gibt es nur in camelCase → selbst übersetzen; snake_case gewinnt.
                var f: [String: String] = [:]
                for (k, v) in r.filters ?? [:] where !(k.contains("_") || k.contains(".")) {
                    if let key = tmdbKey(camel: k, mediaType: mt) { f[normalizeDateKey(key, mediaType: mt)] = v.string }
                }
                for (k, v) in r.filters ?? [:] where k.contains("_") || k.contains(".") { f[normalizeDateKey(k, mediaType: mt)] = v.string }
                if let sort { f["sort_by"] = sort }
                let id = r.id ?? "nuvio.tmdb." + stableHash(sourceKey(["DISCOVER", mt.rawValue,
                                                                        f.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "&")]))
                return CatalogSource(id: id, title: title, kind: .tmdbDiscover(filters: f), mediaType: mt, sortBy: sort)
            case "LIST", "COMPANY", "COLLECTION", "NETWORK":
                guard let t = r.tmdbId?.string, !t.isEmpty else { return nil }
                let id = r.id ?? "nuvio.tmdb." + stableHash(sourceKey([type, t, mt.rawValue, sort]))
                switch type {
                case "LIST": return CatalogSource(id: id, title: title, kind: .tmdbList(id: t), mediaType: mt, sortBy: sort)
                case "COMPANY": return CatalogSource(id: id, title: title, kind: .tmdbCompany(id: t), mediaType: mt, sortBy: sort)
                case "COLLECTION": return CatalogSource(id: id, title: title, kind: .tmdbCollection(id: t), mediaType: mt, sortBy: sort)
                default:
                    // Sender = Serien-Discover mit `with_networks`.
                    let tvSort = convertSort(r.sortBy, mediaType: .series)
                    var f = ["with_networks": t]
                    if let tvSort { f["sort_by"] = tvSort }
                    return CatalogSource(id: id, title: title, kind: .tmdbDiscover(filters: f), mediaType: .series, sortBy: tvSort)
                }
            default:
                // PERSON/DIRECTOR (Filmografie) kann unser Modell nicht abbilden.
                warn("tmdb \(type.isEmpty ? "?" : type) übersprungen")
                return nil
            }
        case "trakt":
            guard let l = r.traktListId, !l.string.isEmpty else { return nil }
            let mt = mediaType(r.mediaType)
            return CatalogSource(id: r.id ?? "trakt-\(l.string)", title: title, kind: .trakt(user: nil, list: l.string),
                                 mediaType: mt, sortBy: r.sortBy)
        case "addon":
            guard let a = r.addonId, let c = r.catalogId else { return nil }
            let type = r.type ?? "movie"
            // Genre-Extra kann `SourceKind.addon` (noch) nicht tragen; Quelle bleibt, Genre wird gezählt.
            let genre = r.genre.flatMap { $0.isEmpty || $0 == "None" ? nil : $0 }
            if genre != nil { warn("Addon-Genre ignoriert") }
            let id = r.id ?? "addon:\(a):\(type):\(c)" + (genre.map { ":genre=\($0)" } ?? "")
            return CatalogSource(id: id, title: r.title ?? (genre.map { "\(c) · \($0)" } ?? c),
                                 kind: .addon(addonId: a, catalogId: c, type: type), mediaType: mediaType(type))
        default:
            return nil
        }
    }

    // MARK: Roh-Format (nur die Felder, die wir brauchen; Rest wird ignoriert)

    // Package C (A-2): numbers count as text. An entry with a value that is there but unreadable is skipped as a whole
    // and counted (`unreadable`): read half, a refresh would take the missing part for a change and overwrite the
    // user's tile. Missing and null values stay allowed.
    struct RawCollection: Decodable {
        var id: String?; var title: String?; var folders: [RawFolder]?
        var unreadable = 0

        enum CodingKeys: String, CodingKey { case id, title, folders }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try c.requireReadableTexts([.id, .title])
            id = c.lenientString(.id); title = c.lenientString(.title)
            let list = c.lenientList(RawFolder.self, .folders)
            if list == nil, c.hasValue(.folders) { throw c.unreadable(.folders) }
            folders = list?.items; unreadable = list?.skipped ?? 0
        }
    }
    struct RawFolder: Decodable {
        var id: String?; var title: String?; var coverImageUrl: String?; var titleLogoUrl: String?
        var heroBackdropUrl: String?; var sources: [RawSource]?; var catalogSources: [RawSource]?
        /// Bewegtes Fokusbild (Welle F-g); `focusGifEnabled == false` schaltet es ab.
        var focusGifUrl: String?; var focusGifEnabled: Bool?
        /// Wave F-o: focus video (mp4) and hero video; `focusVideoWebmUrl` is not read (no WebM on tvOS).
        var focusVideoUrl: String?; var heroVideoUrl: String?
        var unreadable = 0

        enum CodingKeys: String, CodingKey {
            case id, title, coverImageUrl, titleLogoUrl, heroBackdropUrl, sources, catalogSources
            case focusGifUrl, focusGifEnabled, focusVideoUrl, heroVideoUrl
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try c.requireReadableTexts([.id, .title, .coverImageUrl, .titleLogoUrl, .heroBackdropUrl, .focusGifUrl,
                                        .focusVideoUrl, .heroVideoUrl])
            id = c.lenientString(.id); title = c.lenientString(.title)
            coverImageUrl = c.lenientString(.coverImageUrl); titleLogoUrl = c.lenientString(.titleLogoUrl)
            heroBackdropUrl = c.lenientString(.heroBackdropUrl)
            focusGifUrl = c.lenientString(.focusGifUrl); focusGifEnabled = c.lenientBool(.focusGifEnabled)
            if focusGifEnabled == nil, c.hasValue(.focusGifEnabled) { throw c.unreadable(.focusGifEnabled) }
            focusVideoUrl = c.lenientString(.focusVideoUrl); heroVideoUrl = c.lenientString(.heroVideoUrl)
            let s = c.lenientList(RawSource.self, .sources), old = c.lenientList(RawSource.self, .catalogSources)
            if s == nil, c.hasValue(.sources) { throw c.unreadable(.sources) }
            if old == nil, c.hasValue(.catalogSources) { throw c.unreadable(.catalogSources) }
            sources = s?.items; catalogSources = old?.items
            unreadable = (s?.skipped ?? 0) + (old?.skipped ?? 0)
        }
    }
    struct RawSource: Decodable {
        var id: String?; var name: String?; var title: String?; var provider: String?
        var tmdbSourceType: String?; var mediaType: String?; var sortBy: String?
        var tmdbId: Scalar?; var traktListId: Scalar?; var addonId: String?; var catalogId: String?; var type: String?; var genre: String?
        var filters: [String: Scalar]?

        enum CodingKeys: String, CodingKey {
            case id, name, title, provider, tmdbSourceType, mediaType, sortBy, tmdbId, traktListId, addonId, catalogId, type, genre, filters
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try c.requireReadableTexts([.id, .name, .title, .provider, .tmdbSourceType, .mediaType, .sortBy, .addonId,
                                        .catalogId, .type, .genre])
            id = c.lenientString(.id); name = c.lenientString(.name); title = c.lenientString(.title)
            provider = c.lenientString(.provider); tmdbSourceType = c.lenientString(.tmdbSourceType)
            mediaType = c.lenientString(.mediaType); sortBy = c.lenientString(.sortBy)
            tmdbId = (try? c.decodeIfPresent(Scalar.self, forKey: .tmdbId)) ?? nil
            traktListId = (try? c.decodeIfPresent(Scalar.self, forKey: .traktListId)) ?? nil
            addonId = c.lenientString(.addonId); catalogId = c.lenientString(.catalogId)
            type = c.lenientString(.type); genre = c.lenientString(.genre)
            filters = try c.decodeIfPresent([String: Scalar].self, forKey: .filters)
        }
    }

    /// Zahl, String oder Bool aus JSON als String.
    struct Scalar: Decodable {
        var string: String
        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let i = try? c.decode(Int.self) { string = String(i) }
            else if let d = try? c.decode(Double.self) { string = String(d) }
            else if let b = try? c.decode(Bool.self) { string = String(b) }
            else if let s = try? c.decode(String.self) { string = s }
            else { string = "" }
        }
    }
}

/// Media addresses of one tile (wave F-o round 3: refresh keeps the user's own changes).
public struct FolderMedia: Codable, Hashable, Sendable {
    public var cover: String?
    public var logo: String?
    public var backdrop: String?
    public var gif: String?
    public var video: String?
    public var hero: String?

    public init(_ f: Folder) {
        cover = f.coverImage; logo = f.logo; backdrop = f.backdrop; gif = f.focusGif; video = f.focusVideo; hero = f.heroVideo
    }
}
