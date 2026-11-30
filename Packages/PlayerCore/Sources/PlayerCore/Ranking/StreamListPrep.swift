import Foundation

/// Phase 0a.2: what the source list needs from a fresh search result, worked out in one pure pass that the app runs
/// off the main actor. Device log 28.11. (972 sources, 525 after de-duplication): the main thread hung 672 ms and
/// 691 ms while the list opened; de-duplication, then every row's traits parsed in the view body and again in its
/// `onChange`, ran there.
///
/// Rows and order are exactly those of `StreamDedupe.unique` followed by `StreamListOrder.ordered` (pinned by a
/// test on 1000 synthetic sources). Each shown row is parsed once; its traits come along keyed by `traitKey`, so the
/// view's chips, filter and rows find them without parsing on the main actor.
public struct StreamListPrep: Sendable {
    /// Rows in display order (no duplicates).
    public var entries: [(addon: String, stream: StreamItem)]
    /// Traits of every row in `entries`, keyed by `traitKey`.
    public var traits: [String: StreamTraits]
    /// Sources before de-duplication.
    public var inputCount: Int
    /// Rows the smart order moved against the de-duplicated addon order (always 0 for „Wie Addon“).
    public var moved: Int

    public var duplicates: Int { inputCount - entries.count }

    /// Key of a row's parsed traits: its `id` plus the hints the id leaves out (a hints-only change parses again).
    public static func traitKey(_ s: StreamItem) -> String {
        "\(s.id)|\(s.behaviorHints?.cached.map(String.init) ?? "-")|\(s.behaviorHints?.videoSize ?? -1)|\(s.behaviorHints?.filename ?? "")"
    }

    public static func prepare(_ list: [(addon: String, stream: StreamItem)], mode: StreamOrderMode,
                               context: SourceRankContext) -> StreamListPrep {
        let unique = StreamDedupe.unique(list)
        // One parse per row: the smart order and the chips share it (the addon order parses only for the chips).
        let ranked = RankedStream.rank(unique)
        let ordered = StreamListOrder.ordered(ranked, mode: mode, context: context)
        var traits: [String: StreamTraits] = [:]
        traits.reserveCapacity(ordered.count)
        for r in ordered { traits[traitKey(r.stream)] = r.traits }
        let moved = mode == .smart ? zip(unique, ordered).filter { $0.0.stream.id != $0.1.stream.id }.count : 0
        return StreamListPrep(entries: ordered.map(\.entry), traits: traits, inputCount: list.count, moved: moved)
    }
}
