import Foundation
import Testing
@testable import PlayerCore

// Phase 0a.2: `StreamListPrep` (run off the main actor) gives the source list exactly the rows, order and traits the
// old main-actor path gave: `AppModel.orderedStreams` (dedupe, then the smart order) plus the view parsing each row.

/// Deterministic generator (SplitMix64), so every run checks the same 1000 sources.
private struct Mix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

/// AIOStreams-like list: formatter text over several lines, file names, sizes, cache markers, languages, services.
/// About a third are duplicates (same address, same file + size, same info hash, or the same `id` in another addon)
/// and many rows tie in the smart order (identical traits, only the address differs).
func syntheticSourceList(count: Int = 1000, seed: UInt64 = 0x0A2_972) -> [(addon: String, stream: StreamItem)] {
    var rng = Mix(state: seed)
    let addons = ["AIOStreams | ElfHosted", "Torrentio", "Comet"]
    let res = ["2160p", "1080p", "720p", "480p", "4K", ""]
    let hdr = ["DV", "HDR10+", "HDR10", "HDR", "DV HDR10", ""]
    let audio = ["Atmos TrueHD 7.1", "DDP5.1", "DTS-HD MA 5.1", "AAC 2.0", "DD 5.1", "EAC3", ""]
    let lang = ["🇩🇪", "🇬🇧", "🇩🇪 🇬🇧", "German", "Multi", "🇫🇷", ""]
    let svc = ["TB", "RD", "AD", "PM"]
    let cache = ["⚡", "⏳", ""]
    let src = ["REMUX", "BluRay", "WEB-DL", "WEBRip", "HDTV", ""]
    let codec = ["HEVC", "x265", "AV1", "H.264", ""]
    var out: [(addon: String, stream: StreamItem)] = []
    func pick(_ a: [String], _ rng: inout Mix) -> String { a[Int.random(in: 0..<a.count, using: &rng)] }
    for i in 0..<count {
        let roll = Int.random(in: 0..<100, using: &rng)
        if roll < 30, !out.isEmpty {
            // Duplicate of an earlier row, in one of four flavours.
            var (addon, s) = out[Int.random(in: 0..<out.count, using: &rng)]
            switch roll % 4 {
            case 0: s.name = (s.name ?? "") + " "; s.description = (s.description ?? "") + "\nalt"   // same url
            case 1: s.url = "https://play.example/enc/\(i)"   // same file + size (or a new row without them)
            case 2: s.url = "https://play.example/hash/\(i)"; s.infoHash = s.infoHash ?? "abcdef\(i % 7)"; s.fileIdx = 1
            default: addon = addons[(addons.firstIndex(of: addon)! + 1) % addons.count]   // same id, other addon
            }
            out.append((addon, s))
            continue
        }
        let r = pick(res, &rng), h = pick(hdr, &rng), a = pick(audio, &rng), l = pick(lang, &rng)
        let sv = pick(svc, &rng), c = pick(cache, &rng), so = pick(src, &rng), co = pick(codec, &rng)
        let gb = Double(Int.random(in: 5...900, using: &rng)) / 10
        let sizeInText = Int.random(in: 0..<2, using: &rng) == 0
        let file = "Film.2026.\(r.isEmpty ? "1080p" : r).\(so).\(co).\(h.replacingOccurrences(of: " ", with: ".")).GRP\(i % 13).mkv"
        let tie = roll >= 85   // same text as the row before, other address: ties in every rank key
        let name = tie ? (out.last?.stream.name ?? "") : "[\(sv)\(c)] AIO \(r)"
        let desc = tie ? (out.last?.stream.description ?? "")
            : "🎞️ \(so) \(co) \(h)\n🎧 \(a)\n🗣️ \(l)\n\(sizeInText ? "📦 \(gb) GB\n" : "")🔍 Scraper\(i % 5)\n📁 \(file)"
        let fresh = StreamBehaviorHints(bingeGroup: "aio|\(sv)|\(r)", filename: Int.random(in: 0..<4, using: &rng) == 0 ? nil : file,
                                        videoSize: Int.random(in: 0..<3, using: &rng) == 0 ? nil : Int64(gb * 1_000_000_000),
                                        service: Int.random(in: 0..<2, using: &rng) == 0 ? nil : sv.lowercased(),
                                        cached: c == "⚡" ? true : (c == "⏳" ? false : nil),
                                        duration: 7200)
        let hints = tie ? out.last?.stream.behaviorHints : fresh
        out.append((pick(addons, &rng), StreamItem(name: name, description: desc, url: "https://play.example/\(i)",
                                                   behaviorHints: hints)))
    }
    return out
}

/// The view's key before Phase 0a.2 (`StreamListView.traitKey`), copied verbatim.
private func oldTraitKey(_ s: StreamItem) -> String {
    "\(s.id)|\(s.behaviorHints?.cached.map(String.init) ?? "-")|\(s.behaviorHints?.videoSize ?? -1)|\(s.behaviorHints?.filename ?? "")"
}

/// `AppModel.orderedStreams` before Phase 0a.2, without the logging.
private func oldOrdered(_ list: [(addon: String, stream: StreamItem)], mode: StreamOrderMode,
                        ctx: SourceRankContext) -> [(addon: String, stream: StreamItem)] {
    let unique = StreamDedupe.unique(list)
    return mode == .smart && unique.count > 1
        ? StreamListOrder.ordered(RankedStream.rank(unique), mode: mode, context: ctx).map(\.entry)
        : unique
}

private let contexts = [
    SourceRankContext(primaryLanguage: "de", av1Hardware: false),
    SourceRankContext(primaryLanguage: "en", av1Hardware: true),
    SourceRankContext(primaryLanguage: nil, av1Hardware: false),
]

@Test func prepareKeepsRowsOrderAndTraitsOn1000Sources() {
    let list = syntheticSourceList()
    let unique = StreamDedupe.unique(list)
    #expect(list.count == 1000)
    #expect(unique.count < 900 && unique.count > 500)   // the generator really makes duplicates
    for ctx in contexts {
        for mode in StreamOrderMode.allCases {
            let old = oldOrdered(list, mode: mode, ctx: ctx)
            let new = StreamListPrep.prepare(list, mode: mode, context: ctx)
            #expect(new.entries.count == old.count)
            #expect(new.entries.map(\.addon) == old.map(\.addon))
            #expect(new.entries.map(\.stream) == old.map(\.stream))
            #expect(new.entries.map(\.stream.id) == old.map(\.stream.id))
            #expect(new.inputCount == list.count)
            #expect(new.duplicates == list.count - unique.count)
            let oldMoved = mode == .smart ? zip(unique, old).filter { $0.0.stream.id != $0.1.stream.id }.count : 0
            #expect(new.moved == oldMoved)
            // Every row's traits, under the view's old key, equal a fresh parse; nothing else is in the table.
            #expect(new.traits.count == old.count)
            for e in old {
                #expect(StreamListPrep.traitKey(e.stream) == oldTraitKey(e.stream))
                #expect(new.traits[oldTraitKey(e.stream)] == StreamTraits.parse(e.stream))
            }
        }
    }
}

/// The smart order really reorders this input and keeps ties in addon order (stable), so the pin above covers ties.
@Test func syntheticListHasTiesAndMoves() {
    let list = syntheticSourceList()
    let ctx = contexts[0]
    let prep = StreamListPrep.prepare(list, mode: .smart, context: ctx)
    #expect(prep.moved > 100)
    let unique = StreamDedupe.unique(list)
    let pos = Dictionary(uniqueKeysWithValues: unique.enumerated().map { ($1.stream.id, $0) })
    // Neighbouring rows with identical traits (ties for every rank key) keep their addon-order relation.
    var tiePairs = 0
    let rows = prep.entries
    for i in rows.indices.dropFirst() {
        let a = rows[i - 1].stream, b = rows[i].stream
        if prep.traits[StreamListPrep.traitKey(a)] == prep.traits[StreamListPrep.traitKey(b)] {
            tiePairs += 1
            #expect(pos[a.id]! < pos[b.id]!)
        }
    }
    #expect(tiePairs > 10)
}

@Test func prepareHandlesEmptyAndSingle() {
    let ctx = contexts[0]
    let empty = StreamListPrep.prepare([], mode: .smart, context: ctx)
    #expect(empty.entries.isEmpty && empty.traits.isEmpty && empty.duplicates == 0 && empty.moved == 0)
    let one = [(addon: "A", stream: StreamItem(name: "[TB⚡] 1080p", description: "German", url: "https://x/1"))]
    let p = StreamListPrep.prepare(one, mode: .smart, context: ctx)
    #expect(p.entries.map(\.stream) == one.map(\.stream))
    #expect(p.traits[StreamListPrep.traitKey(one[0].stream)] == StreamTraits.parse(one[0].stream))
}

@Test func rowBadgesWithCarriedTraitsMatchParsing() {
    let list = StreamDedupe.unique(syntheticSourceList())
    let all = BadgeSettings()
    var off = BadgeSettings(); off.cacheStatus = false; off.size = false
    for settings in [all, off] {
        for e in list {
            let t = StreamTraits.parse(e.stream)
            #expect(StreamListBadges.cacheBadge(traits: t, settings: settings) == StreamListBadges.cacheBadge(e.stream, settings: settings))
            for mode in StreamListBadgeMode.allCases {
                #expect(StreamListBadges.badges(e.stream, traits: t, mode: mode, settings: settings)
                        == StreamListBadges.badges(e.stream, mode: mode, settings: settings))
            }
        }
    }
}

/// Phase 0a.2 measurement (opt-in: `PLAYERCORE_BENCH=1`). "Before" = the pure work the main actor did when the list
/// opened (dedupe in `orderedStreams`, each row parsed in the body's chip pass and again in `onChange`); "after" =
/// `StreamListPrep.prepare` (run off the main actor) — on the main actor only dictionary lookups remain.
@Test(.enabled(if: ProcessInfo.processInfo.environment["PLAYERCORE_BENCH"] != nil))
func benchmarkSourceListPreparation() {
    let list = syntheticSourceList(count: 972)
    let ctx = contexts[0]
    func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
    func best(_ runs: Int, _ f: () -> Void) -> Double {
        (0..<runs).map { _ in let t = ContinuousClock.now; f(); return ms(t.duration(to: .now)) }.min() ?? 0
    }
    for mode in StreamOrderMode.allCases {
        let before = best(5) {
            let rows = oldOrdered(list, mode: mode, ctx: ctx)
            var t: [String: StreamTraits] = [:]
            _ = SourceFilter.options(rows.map { t[oldTraitKey($0.stream)] ?? StreamTraits.parse($0.stream) })
            for e in rows { t[oldTraitKey(e.stream)] = StreamTraits.parse(e.stream) }
        }
        let after = best(5) { _ = StreamListPrep.prepare(list, mode: mode, context: ctx) }
        let prep = StreamListPrep.prepare(list, mode: mode, context: ctx)
        let lookups = best(5) {
            _ = SourceFilter.options(prep.entries.map { prep.traits[StreamListPrep.traitKey($0.stream)]! })
        }
        let detail = best(5) { _ = DetailQuality.from(RankedStream.rank(list)) }
        print("BENCH mode=\(mode.rawValue) quellen=\(list.count) zeilen=\(prep.entries.count) "
              + "vorher-haupt=\(String(format: "%.1f", before))ms nachher-abseits=\(String(format: "%.1f", after))ms "
              + "nachher-haupt-chips=\(String(format: "%.1f", lookups))ms detail-rank-972=\(String(format: "%.1f", detail))ms")
    }
}
