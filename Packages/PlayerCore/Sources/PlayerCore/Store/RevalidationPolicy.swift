import Foundation

/// „Alten Stand sofort zeigen, im Hintergrund erneuern“ als reine Zeitregel.
/// - `fresh`: zurückgeben, nichts weiter.
/// - `stale`: zurückgeben und im Hintergrund neu abfragen (das Ergebnis ersetzt den Stand erst vollständig).
/// - `expired`: nicht mehr zeigen, neu abfragen und darauf warten.
public struct RevalidationPolicy: Sendable, Equatable {
    public enum State: Sendable, Equatable { case fresh, stale, expired }

    /// Bis zu diesem Alter gilt ein Stand als frisch.
    public var freshFor: TimeInterval
    /// Bis zu diesem Alter wird ein Stand noch gezeigt (mit Erneuerung im Hintergrund).
    public var usableFor: TimeInterval

    public init(freshFor: TimeInterval, usableFor: TimeInterval) {
        self.freshFor = freshFor
        self.usableFor = max(freshFor, usableFor)
    }

    public func state(age: TimeInterval) -> State {
        if age < 0 { return .stale }            // Uhr zurückgestellt: zeigen, aber erneuern
        if age < freshFor { return .fresh }
        if age < usableFor { return .stale }
        return .expired
    }

    public func state(storedAt: Date, now: Date = Date()) -> State { state(age: now.timeIntervalSince(storedAt)) }

    /// Noch zeigbar (frisch oder veraltet).
    public func isUsable(storedAt: Date, now: Date = Date()) -> Bool { state(storedAt: storedAt, now: now) != .expired }

    /// Quellenlisten: 90 s frisch (Detailseite → Quellenliste ohne neue Abfrage), bis 10 min (N-18) sofort sichtbar
    /// und im Hintergrund erneuert (TorBox-Links und Cache-Status veralten), danach neu laden.
    public static let streams = RevalidationPolicy(freshFor: 90, usableFor: 10 * 60)

    /// Hintergrund-Erneuerung erlaubt? Nicht nach einer frisch leeren Antwort (`emptyUntil` liegt in der Zukunft)
    /// und nicht in der Pause nach „alle Addons leer“ (vermutlich Ratenbegrenzung): sonst verschärft jedes
    /// Öffnen die Begrenzung mit einer weiteren Vollabfrage. Der alte Stand wird weiter gezeigt.
    public static func revalidationAllowed(emptyUntil: Date?, allEmptyAt: Date?, pause: TimeInterval, now: Date = Date()) -> Bool {
        if let u = emptyUntil, u > now { return false }
        if let t = allEmptyAt, now.timeIntervalSince(t) < pause { return false }
        return true
    }
}

/// Quellenliste nach einer Erneuerung: Addons, die diesmal nicht geantwortet haben (Fehler, Zeitüberschreitung),
/// behalten ihre bisherigen Einträge, hinten in alter Reihenfolge, aber nur bis zu ihrem eigenen Abrufzeitpunkt
/// plus `maxAge` (sonst blieben Einträge eines dauerhaft ausfallenden Addons mit veraltetem Cache-Status und
/// toten Links ewig drin). Nur Addons, die noch eingerichtet sind. Ist das neue Ergebnis leer oder hat kein
/// Addon geantwortet, bleibt es unverändert: leer ersetzt keinen Stand (und hält die Pause nach leerer Antwort).
public enum StreamListMerge {
    public struct Result<T> {
        public var list: [(addon: String, stream: T)]
        /// Abrufzeitpunkt je Addon für den neuen Stand (geantwortet → `now`, behalten → alter Zeitpunkt).
        public var fetchedAt: [String: Date]
    }

    public static func keepingFailed<T>(fresh: [(addon: String, stream: T)], previous: [(addon: String, stream: T)]?,
                                        previousStoredAt: Date, previousFetchedAt: [String: Date],
                                        answered: Set<String>, configured: Set<String>,
                                        now: Date = Date(), maxAge: TimeInterval) -> Result<T> {
        var fetchedAt: [String: Date] = [:]
        for a in answered { fetchedAt[a] = now }
        guard let previous, !answered.isEmpty, !fresh.isEmpty else { return Result(list: fresh, fetchedAt: fetchedAt) }
        var kept: [(addon: String, stream: T)] = []
        for e in previous where configured.contains(e.addon) && !answered.contains(e.addon) {
            let at = previousFetchedAt[e.addon] ?? previousStoredAt
            let age = now.timeIntervalSince(at)
            guard age < maxAge, age > -maxAge else { continue }
            kept.append(e)
            fetchedAt[e.addon] = at
        }
        return Result(list: fresh + kept, fetchedAt: fetchedAt)
    }
}

/// Ein Suchergebnis in den Quellen-Cache übernehmen (Zusammenführung der Addon-Suche mit Zeitgrenzen und des
/// Stands mit Hintergrund-Erneuerung). Reine Regel, die App legt nur ab:
/// - Leeres Ergebnis (nach dem Behalten): alter Stand bleibt unverändert, auch sein Zeitstempel; die Leer-Pause gilt.
/// - Addons ohne Antwort sind genau die mit Fehler oder Zeitüberschreitung (`failed`); nur ihre alten Einträge
///   bleiben, bis `usableFor` nach ihrem eigenen letzten Abruf (`StreamListMerge`).
/// - Lückenhaft (`failed` nicht leer) und nicht leer: nur `partialFresh` frisch statt `freshFor`, danach veraltet
///   (zeigen und im Hintergrund erneut fragen). Bewusst kein hartes Ablaufen: sonst wären die behaltenen Einträge
///   der ausgefallenen Addons beim nächsten Versuch schon verloren.
public enum StreamCacheUpdate {
    public enum Outcome<T> {
        case keepPrevious
        case store(at: Date, list: [(addon: String, stream: T)], fetchedAt: [String: Date])
    }

    public static func apply<T>(fresh: [(addon: String, stream: T)], answered: Set<String>, failed: Set<String>,
                                previous: (at: Date, list: [(addon: String, stream: T)])?,
                                previousFetchedAt: [String: Date], now: Date = Date(),
                                policy: RevalidationPolicy = .streams,
                                partialFresh: TimeInterval = AddonSearch.partialCacheSeconds) -> Outcome<T> {
        let old = previous.flatMap { policy.isUsable(storedAt: $0.at, now: now) ? $0 : nil }
        let merged = StreamListMerge.keepingFailed(fresh: fresh, previous: old?.list, previousStoredAt: old?.at ?? now,
                                                   previousFetchedAt: previousFetchedAt, answered: answered,
                                                   configured: failed, now: now, maxAge: policy.usableFor)
        guard !merged.list.isEmpty else { return .keepPrevious }
        let at = failed.isEmpty ? now : policy.storedAt(now: now, freshFor: partialFresh)
        return .store(at: at, list: merged.list, fetchedAt: merged.fetchedAt)
    }
}

extension RevalidationPolicy {
    /// Zeitstempel, mit dem ein Stand nur `freshFor` frisch ist (danach wie üblich veraltet bis `usableFor`).
    public func storedAt(now: Date, freshFor short: TimeInterval) -> Date {
        now.addingTimeInterval(-max(0, freshFor - short))
    }
}

extension StreamListMerge {
    /// Beim Lesen: Einträge, deren Addon zuletzt vor mindestens `maxAge` geantwortet hat, nicht mehr zeigen
    /// (ein behaltener Eintrag lebt sonst mit dem neuen Zeitstempel des ganzen Stands weiter).
    /// Ohne gemerkte Zeit des Addons gilt der Zeitstempel des Stands.
    public static func usable<T>(_ list: [(addon: String, stream: T)], fetchedAt: [String: Date], storedAt: Date,
                                 now: Date = Date(), maxAge: TimeInterval) -> [(addon: String, stream: T)] {
        list.filter { e in
            let age = now.timeIntervalSince(fetchedAt[e.addon] ?? storedAt)
            return age < maxAge && age > -maxAge
        }
    }
}

extension StreamCacheUpdate {
    /// Welle D-b (M3): Ein lückenhaft abgelegter Stand (ein Addon ohne Antwort), der inzwischen veraltet ist, gilt
    /// nicht als vollständig: Die offene Quellenliste übernimmt die Erneuerung im Hintergrund, und der Vorlader
    /// fragt ihn wie einen fehlenden Eintrag neu. Frisch (die ersten 60 s) oder abgelaufen gilt das nicht, ebenso
    /// nicht, solange eine Erneuerung gesperrt ist (Leer-Pause, Pause nach „alle Addons leer“).
    public static func awaitsPartialRefresh(partial: Bool, storedAt: Date, emptyUntil: Date?, allEmptyAt: Date?,
                                            pause: TimeInterval, now: Date = Date(),
                                            policy: RevalidationPolicy = .streams) -> Bool {
        guard partial, policy.state(storedAt: storedAt, now: now) == .stale else { return false }
        return RevalidationPolicy.revalidationAllowed(emptyUntil: emptyUntil, allEmptyAt: allEmptyAt, pause: pause, now: now)
    }
}

extension StreamListMerge {
    /// Welle D-b (I2): Herkunft einer Quelle unabhängig vom Beschreibungstext (Seeder-Zahl und Cache-Marker im
    /// `label` ändern sich zwischen zwei Abfragen, `StreamItem.id` damit auch): Addon plus Adresse, ohne Adresse
    /// Addon plus infoHash und Dateiname.
    public static func sourceKey(addon: String, stream: StreamItem) -> String {
        if let u = stream.url, !u.isEmpty { return "\(addon)|u|\(u)" }
        return "\(addon)|h|\((stream.infoHash ?? "").lowercased())|\(stream.behaviorHints?.filename ?? "")"
    }

    /// Welle D-b (I2): Erneuerung in eine schon gezeigte Liste übernehmen, ohne sie zu ersetzen: bestehende Zeilen
    /// bleiben in Reihenfolge und Identität (Fokus, Fehlermerker und automatischer Wechsel behalten ihren Bezug),
    /// nur Quellen, deren Herkunft noch nicht in der Liste steht, kommen dazu (in der Reihenfolge von `fresh`).
    public static func additions(to existing: [(addon: String, stream: StreamItem)],
                                 from fresh: [(addon: String, stream: StreamItem)]) -> [(addon: String, stream: StreamItem)] {
        var seen = Set(existing.map { sourceKey(addon: $0.addon, stream: $0.stream) })
        var ids = Set(existing.map(\.stream.id))
        let shown = Set(existing.flatMap { e in StreamDedupe.keys(e.stream).map { "\(e.addon)\u{1}\($0)" } })
        return fresh.filter { e in
            // Auch keine zweite Zeile mit gleicher `id` (die Liste nutzt sie als ForEach-Identität).
            seen.insert(sourceKey(addon: e.addon, stream: e.stream)).inserted && ids.insert(e.stream.id).inserted
                // Welle E-b: auch keine Dublette einer gezeigten Zeile (gleiche Datei unter neuer Abspiel-Adresse).
                && StreamDedupe.keys(e.stream).allSatisfy { !shown.contains("\(e.addon)\u{1}\($0)") }
        }
    }
}
