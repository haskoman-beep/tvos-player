import SwiftUI
import UIKit
import CoreText
import PlayerCore

/// Top 10 rows: the rank as an outlined numeral as tall as the poster, standing on the page itself (no card behind
/// it). The poster next to it is the card and covers the numeral's trailing edge.
struct RankNumeral: View {
    let rank: Int
    /// Row still loading: fainter.
    var loading = false
    @Environment(\.cardScale) private var scale

    var body: some View {
        let height = Theme.Tile.height(.poster, scale)
        let shape = RankGlyphs.shape(rank)
        ZStack {
            shape.fill(Color.black.opacity(0.35))
            shape.stroke(Theme.Palette.primary.opacity(loading ? 0.2 : 0.6),
                         style: StrokeStyle(lineWidth: 4, lineJoin: .round))
        }
        .frame(width: shape.aspect * height, height: height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    /// How far the poster covers the numeral.
    static func overlap(_ scale: CGFloat) -> CGFloat { 56 * scale }

    /// Width of a card with its numeral (`RankedCard`).
    static func cellWidth(_ rank: Int, _ scale: CGFloat) -> CGFloat {
        RankGlyphs.shape(rank).aspect * Theme.Tile.height(.poster, scale) - overlap(scale) + Theme.Tile.width(.poster, scale)
    }
}

/// A card of a list row, in Top 10 rows with its numeral in front; `card` is the focusable part. Always one stack,
/// so every row entry stays exactly one view for the lazy row.
struct RankedCard<Card: View>: View {
    let rank: Int?
    var loading = false
    @ViewBuilder let card: Card
    @Environment(\.cardScale) private var scale

    var body: some View {
        HStack(spacing: 0) {
            if let rank {
                // Top: a badge band below the poster must not push the numeral down. Drawn first, so the poster covers it.
                HStack(alignment: .top, spacing: -RankNumeral.overlap(scale)) {
                    RankNumeral(rank: rank, loading: loading)
                    card
                }
                // The numeral counts for the focus engine: with only the next numeral on screen, a press to the right
                // would else just scroll and move the focus on the second press.
                .focusSection()
            } else {
                card
            }
        }
        .hiddenUnlessWhole()
    }
}

extension View {
    /// Card of a `Strip`: hidden while it does not fit on the screen as a whole (`WholeCards`), fades as the row moves.
    func hiddenUnlessWhole() -> some View {
        visualEffect { content, proxy in
            let frame = proxy.frame(in: .global)
            return content.opacity(WholeCards.opacity(minX: Double(frame.minX), maxX: Double(frame.maxX),
                                                      leading: Double(2 * Theme.Space.edge), trailing: 1904))
        }
    }
}

/// Outline of the digits, scaled to the height of its frame.
private struct RankShape: Shape {
    /// Unit path: digit height 1, y down, leading edge at 0.
    let unit: Path
    /// Width for height 1.
    let aspect: CGFloat

    func path(in rect: CGRect) -> Path {
        unit.applying(CGAffineTransform(translationX: rect.minX, y: rect.minY).scaledBy(x: rect.height, y: rect.height))
    }
}

/// SwiftUI text has no outline, so the digits come from the system font's glyph paths (built once per rank).
@MainActor
private enum RankGlyphs {
    private static var cache: [Int: RankShape] = [:]
    /// Gap between the digits of "10", in digit heights.
    private static let digitGap: CGFloat = 0.03

    static func shape(_ rank: Int) -> RankShape {
        if let s = cache[rank] { return s }
        let font = UIFont.systemFont(ofSize: 1000, weight: .heavy, width: .condensed)
        let ct = font as CTFont
        let height = font.capHeight
        let path = CGMutablePath()
        var x: CGFloat = 0
        for unit in String(rank).utf16 {
            var char = unit, glyph = CGGlyph()
            guard CTFontGetGlyphsForCharacters(ct, &char, &glyph, 1),
                  let digit = CTFontCreatePathForGlyph(ct, glyph, nil) else { continue }
            let box = digit.boundingBoxOfPath
            if x > 0 { x += digitGap }
            // Font coordinates have y up from the baseline.
            path.addPath(digit, transform: CGAffineTransform(a: 1 / height, b: 0, c: 0, d: -1 / height,
                                                             tx: x - box.minX / height, ty: 1))
            x += box.width / height
        }
        // The font draws some digits from overlapping parts; merged, the outline has no lines inside.
        let s = RankShape(unit: Path(path.normalized(using: .winding)), aspect: x)
        cache[rank] = s
        return s
    }
}
