import Foundation
import VideoToolbox
import PlayerCore

/// Welle C-d: Quellenliste nach Sprache, Cache-Status, AV1-Dekoder und Dienst ordnen (Regeln in SourceRanking).
/// Welle E-b: Anzeige „Wie Addon“ (Standard) oder „Smart (App)“, Dubletten raus; die automatische Wahl nutzt
/// immer die kluge Ordnung (`StreamListOrder`).
enum DecoderCapabilities {
    /// VideoToolbox dekodiert AV1 ('av01') in Hardware. Einmal abgefragt.
    static let av1Hardware: Bool = VTIsHardwareDecodeSupported(CMVideoCodecType(0x6176_3031))
}

extension AppModel {
    var sourceRankContext: SourceRankContext {
        SourceRankContext(audioPriority: profile.audioPriority, av1Hardware: DecoderCapabilities.av1Hardware)
    }

    /// Angezeigte Quellenliste: ohne Dubletten, Reihenfolge nach „Quellen sortieren“.
    func orderedStreams(_ list: [(addon: String, stream: StreamItem)]) -> [(addon: String, stream: StreamItem)] {
        let started = ContinuousClock.now   // Task 1.8: streams.order
        let mode = profile.sources.order
        let ctx = sourceRankContext
        let unique = StreamDedupe.unique(list)   // einmal berechnet, auch für die Log-Zeile (Review E-b M3)
        // Task 3.8: smart order parses each source once (`RankedStream`); „Wie Addon“ parses nothing.
        let out = mode == .smart && unique.count > 1
            ? StreamListOrder.ordered(RankedStream.rank(unique), mode: mode, context: ctx).map(\.entry)
            : unique
        if unique.count < list.count {
            RemoteLog.info("streams", "Dubletten entfernt: \(list.count - unique.count) von \(list.count)")
        }
        if mode == .smart {
            let moved = zip(unique, out).filter { $0.0.stream.id != $0.1.stream.id }.count
            if moved > 0 {
                RemoteLog.info("streams", "Sortiert: \(moved)/\(out.count) verschoben · Sprache \(ctx.primaryLanguage ?? "-") · AV1-HW \(ctx.av1Hardware ? "ja" : "nein")")
            }
        }
        if !list.isEmpty {
            RemoteLog.metric(.streamsOrder, ms: Metric.ms(started.duration(to: ContinuousClock.now)),
                             fields: ["quellen": "\(list.count)", "modus": mode.rawValue])
        }
        return out
    }

    /// Phase 0a.2: like `orderedStreams` (same rows, order and log lines), worked out off the main actor and with
    /// every row's traits (`StreamListPrep`). Device log 28.11.: 672/691 ms main-thread hangs when 972 sources
    /// arrived; de-duplication and two trait parses per row ran on the main actor. Used when the list opens.
    func preparedStreams(_ list: [(addon: String, stream: StreamItem)]) async -> StreamListPrep {
        let started = ContinuousClock.now
        let mode = profile.sources.order
        let ctx = sourceRankContext
        let (prep, work) = await Task.detached(priority: .userInitiated) { () -> (StreamListPrep, Duration) in
            let t = ContinuousClock.now
            let p = StreamListPrep.prepare(list, mode: mode, context: ctx)
            return (p, t.duration(to: ContinuousClock.now))
        }.value
        if prep.duplicates > 0 {
            RemoteLog.info("streams", "Dubletten entfernt: \(prep.duplicates) von \(list.count)")
        }
        if mode == .smart, prep.moved > 0 {
            RemoteLog.info("streams", "Sortiert: \(prep.moved)/\(prep.entries.count) verschoben · Sprache \(ctx.primaryLanguage ?? "-") · AV1-HW \(ctx.av1Hardware ? "ja" : "nein")")
        }
        let total = Metric.ms(started.duration(to: ContinuousClock.now))
        if !list.isEmpty {
            RemoteLog.metric(.streamsOrder, ms: total, fields: ["quellen": "\(list.count)", "modus": mode.rawValue])
        }
        RemoteLog.info("quellen", "Liste vorbereitet: \(prep.entries.count) Zeilen aus \(list.count) Quellen · \(Metric.ms(work)) ms abseits des Hauptthreads · zurück nach \(total) ms")
        return prep
    }

    /// Welle G-a: „Sofort abspielen / Beste Wahl“ (Regeln in PlayerCore `BestChoice`): letzte Quelle, sonst die beste
    /// der klugen Ordnung, nie eine im 8-h-Gedächtnis.
    func bestChoice(_ list: [(addon: String, stream: StreamItem)], title: String) -> BestChoice.Pick? {
        bestChoice(ranked: RankedStream.rank(list), title: title)
    }

    /// Task 3.8: with a list ranked once (the detail page shares it with its badges); traits pass through
    /// ordering, last source and tier choice without a second parse.
    func bestChoice(ranked: [RankedStream], title: String) -> BestChoice.Pick? {
        let stability = PlaybackStability.shared
        let last = progress.lastSource(for: title).flatMap { $0.contentID == title ? $0 : nil }
        return BestChoice.pick(ranked: ranked, context: sourceRankContext, last: last,
                               isFailed: { stability.isRecentlyFailed($0, title: title) })
    }

    /// The same choice for a prepared source list, worked out off the main actor (a list can have 1000 rows).
    func recommendedSource(_ prep: StreamListPrep, title: String) async -> BestChoice.Pick? {
        let stability = PlaybackStability.shared
        let last = progress.lastSource(for: title).flatMap { $0.contentID == title ? $0 : nil }
        let failed = Set(prep.entries.filter { stability.isRecentlyFailed($0.stream, title: title) }.map(\.stream.id))
        let ctx = sourceRankContext
        return await Task.detached(priority: .userInitiated) {
            let ranked = prep.entries.map { e in
                RankedStream(addon: e.addon, stream: e.stream,
                             traits: prep.traits[StreamListPrep.traitKey(e.stream)] ?? StreamTraits.parse(e.stream))
            }
            return BestChoice.pick(ranked: ranked, context: ctx, last: last, isFailed: { failed.contains($0.id) })
        }.value
    }

    /// Reihenfolge für Weiterschauen, Rückfall und nächste Folge: immer die kluge Ordnung, egal wie angezeigt wird.
    func autoOrderedStreams(_ list: [(addon: String, stream: StreamItem)]) -> [(addon: String, stream: StreamItem)] {
        StreamListOrder.automatic(list, context: sourceRankContext)
    }
}
