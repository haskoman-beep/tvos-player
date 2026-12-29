import Foundation

/// What a row of the source list shows in the look „Stille Bühne“: the text exactly as the addon's formatter built it,
/// plus what that text leaves out: resolution, picture format, Atmos, cache state, file name and size.
public struct SourceRowInfo: Equatable, Sendable {
    /// Both columns of the formatter and the file name they do not carry.
    public var text: StreamRowText
    /// Resolution, best picture format, Atmos; only those the text does not name.
    public var badges: [QualityBadge]
    /// Always, when known: an addon says it in its own signs.
    public var cache: QualityBadge?
    /// nil when the text names a size.
    public var size: String?

    /// `settings` decides the badge style and the picture and sound badges; resolution and cache state always show.
    public init(_ s: StreamItem, traits t: StreamTraits, settings: BadgeSettings) {
        var shown = settings
        shown.resolution = true; shown.cacheStatus = true
        text = StreamRowText(s)
        let words = Self.withoutFileNames(text.name + "\n" + text.body)
        let named = Set(Self.badges(.parse(StreamItem(name: nil, title: words, url: nil)), settings: shown).map(\.text))
        badges = Self.badges(t, settings: shown).filter { !named.contains($0.text) }
        cache = StreamListBadges.cacheBadge(traits: t, settings: shown)
        size = StreamListBadges.showsSize(words) ? nil : t.sizeBytes.flatMap { $0 > 0 ? Self.size($0) : nil }
    }

    private static func badges(_ t: StreamTraits, settings: BadgeSettings) -> [QualityBadge] {
        var short = t
        short.hdr = ["DV", "HDR10+", "HDR10", "HDR", "HLG"].first(where: t.hdr.contains).map { [$0] } ?? []
        short.audio = t.audio.filter { $0 == "Atmos" }
        return QualityBadges.forStream(short, settings: settings).filter { [.resolution, .hdr, .audio].contains($0.type) }
    }

    /// The text without release names (several parts joined by dots): nobody reads „2160p“ out of those from the sofa.
    private static func withoutFileNames(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line in
            line.split(separator: " ").filter { $0.split(separator: ".").count <= 3 }.joined(separator: " ")
        }.joined(separator: "\n")
    }

    /// The rows with the recommended one first; unchanged when it is not among them.
    public static func lead<T, ID: Equatable>(_ rows: [T], first: ID?, id: (T) -> ID) -> [T] {
        guard let first, let i = rows.firstIndex(where: { id($0) == first }), i > 0 else { return rows }
        var out = rows
        out.insert(out.remove(at: i), at: 0)
        return out
    }

    private static func size(_ bytes: Int64) -> String {
        let v = Double(bytes)
        if v >= 1e12 { return DesignText.decimal(v / 1e12, fractionDigits: 1) + " TB" }
        if v >= 1e9 { return DesignText.decimal(v / 1e9, fractionDigits: 1) + " GB" }
        return DesignText.decimal(v / 1e6, fractionDigits: 0) + " MB"
    }
}
