import SwiftUI
import PlayerCore

/// Build 5 device test 1 (item 5): studios and networks of a title (TMDB), each as its logo or as its name when TMDB
/// has no logo. Review N6: the logos (dark, white or coloured PNGs) are drawn as one-colour shapes on the row plate,
/// so every one stays readable; at most `maxShown` plates (one line).
/// Build 7: every plate with a TMDB ID is a focusable tile (`ThemeTileButtonStyle`, as the cast portraits above) and
/// opens the studio page (`StudioPage`: a synthetic folder, shown by `GenrePageView`, pushed on the same navigation
/// stack as the person page). A plate without `logo_path` looks up the company / network image list once per app
/// run (`StudioLogoLookup`); without any logo it shows the name in the row typography at the logo height (never an
/// empty plate). The logo shape is white at rest and black on the white focus plate.
struct StudioRow: View {
    let studios: [StudioLogo]
    /// TMDB ID of the title (log line once per title and app run).
    let titleID: Int
    /// Build 7 review: opened from a series, the studio page opens on Serien.
    var fromSeries = false
    @Environment(AppModel.self) var model
    @Environment(\.navigate) private var navigate
    @Environment(\.theme) private var theme
    /// The shown plates with the missing logos filled in, once the lookups answered.
    @State private var filled: [StudioLogo]?

    static let maxShown = 5

    private var shown: [StudioLogo] { filled ?? Array(studios.prefix(Self.maxShown)) }

    private var entries: [StudioRowEntry] {
        let list = shown
        return zip(StudioLogoFill.rowIDs(list), list).map { StudioRowEntry(id: $0, studio: $1) }
    }

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: Theme.Space.m) {
                ForEach(entries) { e in plate(e.studio).hiddenOutsideRow() }
            }
            // Tile style lifts by `focus.tileScale` (as `CastRow`); the vertical room keeps tile and shadow clear.
            .padding(.vertical, Theme.Focus.tileRowPadding)
        }
        .scrollClipDisabled()
        .focusRow()
        .task(id: studios) {
            let first = Array(studios.prefix(Self.maxShown))
            // Other studios (same view, new title): no plates of the previous title meanwhile.
            if let f = filled, StudioLogoFill.rowIDs(f) != StudioLogoFill.rowIDs(first) { filled = nil }
            let result = await StudioLogoLookup.fill(first, tmdb: model.tmdb) { now in
                if !Task.isCancelled { filled = now }
            }
            guard !Task.isCancelled else { return }
            StudioRowLog.note(titleID: titleID, studios: result)
        }
    }

    @ViewBuilder private func plate(_ s: StudioLogo) -> some View {
        if let folder = StudioPage.folder(for: s, preferSeries: fromSeries) {
            Button {
                RemoteLog.info("detail", "Studio: \(s.name) (\(s.kind.rawValue) \(s.id ?? 0)) gewählt")
                navigate(.folder(folder))
            } label: {
                StudioPlate(studio: s)
            }
            .buttonStyle(ThemeTileButtonStyle())
            .accessibilityLabel(s.name)
            .accessibilityHint("Zeigt, was dieses Studio noch produziert hat.")
        } else {
            // No TMDB ID: the same plate, but nothing to open.
            StudioPlate(studio: s)
                .padding(Theme.Space.s)
                .background(theme.color.row, in: RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous))
        }
    }
}

/// Content of one studio plate: the logo shape (white, black when focused) or the name.
private struct StudioPlate: View {
    let studio: StudioLogo
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme
    /// Logo address that could not be loaded: the name instead.
    @State private var failedLogo: String?
    /// Logo that is only a filled outline in one colour (`LogoShape`): the name instead.
    @State private var lostLogo: String?

    static let logoHeight: CGFloat = 56
    static let logoMaxWidth: CGFloat = 220

    var body: some View {
        content
            .padding(.horizontal, theme.space.m)
            .padding(.vertical, theme.space.s)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(studio.name)
    }

    @ViewBuilder private var content: some View {
        if let logo = studio.logo, failedLogo != logo, lostLogo != logo, !LogoShapes.isLost(logo) {
            RemoteImage(url: logo, maxPixels: 600, fit: true, placeholder: AnyView(Color.clear),
                        onFailure: { failedLogo = $0 })
                // Template tint: the logo's shape in one colour, readable on the plate whatever its own colours.
                .saturation(0)
                .brightness(focused ? -1 : 1)
                .frame(maxWidth: Self.logoMaxWidth, maxHeight: Self.logoHeight)
                .task(id: logo) { if await LogoShapes.check(logo) { lostLogo = logo } }
        } else {
            Text(studio.name)
                .textRoleInRow(.rowTitleEmphasis)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.7)
                .frame(maxWidth: Self.logoMaxWidth, minHeight: Self.logoHeight, maxHeight: Self.logoHeight)
        }
    }
}

/// Logos already looked at (`LogoShape.lostInOneColour`), once per app run.
@MainActor private enum LogoShapes {
    private static var known: [String: Bool] = [:]

    static func isLost(_ url: String) -> Bool { known[url] == true }

    static func check(_ url: String) async -> Bool {
        if let k = known[url] { return k }
        guard let image = await TrimmedLogos.image(url) else { return false }
        let lost = await Task.detached(priority: .userInitiated) { lostInOneColour(image) }.value
        known[url] = lost
        return lost
    }

    nonisolated private static func lostInOneColour(_ image: UIImage) -> Bool {
        guard let source = image.cgImage else { return false }
        let w = min(source.width, 160)
        let h = max(1, source.height * w / max(1, source.width))
        var rgba = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = rgba.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            c.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return false }
        var alpha = [UInt8](repeating: 0, count: w * h), luminance = alpha
        for i in 0..<(w * h) {
            let a = Int(rgba[4 * i + 3])
            alpha[i] = UInt8(a)
            guard a > 0 else { continue }
            // Premultiplied: divided by the alpha again.
            let l = (299 * Int(rgba[4 * i]) + 587 * Int(rgba[4 * i + 1]) + 114 * Int(rgba[4 * i + 2])) / 1000
            luminance[i] = UInt8(min(255, l * 255 / a))
        }
        return LogoShape.lostInOneColour(alpha: alpha, luminance: luminance, width: w, height: h)
    }
}

/// One plate of the row with its unique ForEach ID (`StudioLogoFill.rowIDs`: stays the same when the logo gets
/// filled in, so the focus stays on the plate).
private struct StudioRowEntry: Identifiable {
    let id: String
    let studio: StudioLogo
}

/// Build 7: logos for plates without `logo_path` (`/company|network/{id}/images`), at most once per studio and app
/// run (a found logo and "none" are kept). Review: a failed request waits `retryAfter` before it is tried again;
/// each answer is applied as it arrives (`update`).
@MainActor enum StudioLogoLookup {
    private static var known: [String: String?] = [:]
    private static var failedAt: [String: Date] = [:]
    static let retryAfter: TimeInterval = 600

    static func fill(_ studios: [StudioLogo], tmdb: TMDBClient?,
                     update: @MainActor ([StudioLogo]) -> Void) async -> [StudioLogo] {
        var found: [String: String] = [:]
        var open: [StudioLogo] = []
        let now = Date()
        for s in StudioLogoFill.lookups(studios) {
            guard let k = s.key else { continue }
            if let hit = known[k] {
                if let l = hit { found[k] = l }
            } else if let t = failedAt[k], now.timeIntervalSince(t) < retryAfter {
                continue   // failed a moment ago: text plate for now
            } else {
                open.append(s)
            }
        }
        var current = StudioLogoFill.apply(studios, found: found)
        update(current)
        guard let tmdb, !open.isEmpty else { return current }
        await withTaskGroup(of: Answer.self) { group in
            for s in open {
                guard let k = s.key else { continue }
                group.addTask {
                    do {
                        let l = try await tmdb.studioLogo(s)
                        return Answer(key: k, logo: l, ok: true)
                    } catch {
                        return Answer(key: k, logo: nil, ok: false)
                    }
                }
            }
            for await a in group {
                guard a.ok else { failedAt[a.key] = Date(); continue }
                failedAt[a.key] = nil
                known.updateValue(a.logo, forKey: a.key)
                guard let l = a.logo else { continue }
                found[a.key] = l
                current = StudioLogoFill.apply(studios, found: found)
                update(current)
            }
        }
        return current
    }

    private struct Answer: Sendable {
        var key: String
        var logo: String?
        var ok: Bool
    }
}

/// Review N6: the studios line once per title and app run (Build 7: after the logo lookups, with the text plates).
@MainActor enum StudioRowLog {
    private static var noted = Set<Int>()

    static func note(titleID: Int, studios: [StudioLogo]) {
        guard noted.insert(titleID).inserted else { return }
        RemoteLog.info("detail", StudioLogoFill.logLine(studios))
    }
}
