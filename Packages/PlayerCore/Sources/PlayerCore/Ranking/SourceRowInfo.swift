import Foundation

/// What a row of the source list says in the look „Stille Bühne“: badges and cache state, one line in words, the
/// file name and the size. Built from the parsed traits, not from the addon's formatted text.
public struct SourceRowInfo: Equatable, Sendable {
    /// Resolution, best picture format, Atmos.
    public var badges: [QualityBadge]
    public var cache: QualityBadge?
    /// „Deutsch, Englisch · Dolby Atmos 7.1 · REMUX“; the addon's name when nothing is known.
    public var line: String
    public var file: String?
    public var size: String?

    /// `settings` decides the badge style and the picture and sound badges; resolution and cache state always show.
    public init(_ s: StreamItem, traits t: StreamTraits, settings: BadgeSettings) {
        var shown = settings
        shown.resolution = true; shown.cacheStatus = true
        var short = t
        short.hdr = ["DV", "HDR10+", "HDR10", "HDR", "HLG"].first(where: t.hdr.contains).map { [$0] } ?? []
        short.audio = t.audio.filter { $0 == "Atmos" }
        badges = QualityBadges.forStream(short, settings: shown).filter { [.resolution, .hdr, .audio].contains($0.type) }
        cache = StreamListBadges.cacheBadge(traits: t, settings: shown)

        let languages = t.languages.map { $0 == "multi" ? "Mehrsprachig" : MediaLabels.languageName($0) }.joined(separator: ", ")
        let sound = [Self.sound(t.audio), t.channels].compactMap { $0 }.joined(separator: " ")
        let words = DesignText.metaLine([languages, sound, t.source])
        let text = StreamRowText(s)
        line = words.isEmpty ? text.name.replacingOccurrences(of: "\n", with: " ") : words
        file = Self.file(s, body: text.body)
        size = t.sizeBytes.flatMap { $0 > 0 ? Self.size($0) : nil }
    }

    /// The rows with the recommended one first; unchanged when it is not among them.
    public static func lead<T, ID: Equatable>(_ rows: [T], first: ID?, id: (T) -> ID) -> [T] {
        guard let first, let i = rows.firstIndex(where: { id($0) == first }), i > 0 else { return rows }
        var out = rows
        out.insert(out.remove(at: i), at: 0)
        return out
    }

    private static func sound(_ audio: [String]) -> String? {
        if audio.contains("Atmos") { return "Dolby Atmos" }
        return switch audio.first {
        case "TrueHD": "Dolby TrueHD"
        case "DD+": "Dolby Digital+"
        case "DD": "Dolby Digital"
        case "DTS-HD MA": "DTS-HD"
        case let a: a
        }
    }

    private static func file(_ s: StreamItem, body: String) -> String? {
        if let f = s.behaviorHints?.filename?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty { return f }
        let lines = body.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        // A release name: several parts joined by dots, no blanks.
        return lines.first { !$0.contains(" ") && $0.split(separator: ".").count > 3 } ?? lines.first
    }

    private static func size(_ bytes: Int64) -> String {
        let v = Double(bytes)
        if v >= 1e12 { return DesignText.decimal(v / 1e12, fractionDigits: 1) + " TB" }
        if v >= 1e9 { return DesignText.decimal(v / 1e9, fractionDigits: 1) + " GB" }
        return DesignText.decimal(v / 1e6, fractionDigits: 0) + " MB"
    }
}
