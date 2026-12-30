import SwiftUI
import PlayerCore

/// Task 5.3: what one episode shows, worked out once by `DetailView` (the button, focus and navigation stay there).
struct EpisodeLabelData {
    let number: Int
    let title: String
    let overview: String?
    let thumbnail: String?
    let watched: Bool
    /// Progress 0…1 of a started, unwatched episode (from 60 s on), else nil.
    let progress: Double?
    /// Spoiler protection: unwatched still blurred.
    let spoiler: Bool

    var heading: String { "\(number). \(title)" }
}

/// Task 5.3 (`episodes = reihe`, default): one card of the horizontal row: a 16:9 still with the watched mark and
/// the progress on the picture, the title „1. Name“ below; the description shows only while the card has the
/// focus (meta, space kept so the row never jumps).
struct EpisodeCardLabel: View {
    let data: EpisodeLabelData
    @Environment(\.isFocused) private var focused
    @Environment(\.theme) private var theme

    static let width: CGFloat = 400
    static let height: CGFloat = 225

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.xs) {
            still
            Text(data.heading).textRoleInRow(.rowTitleEmphasis).lineLimit(1)
            Text(data.overview ?? " ")
                .textRoleInRow(.rowDetail)
                .lineLimit(2, reservesSpace: true)
                .multilineTextAlignment(.leading)
                .opacity(focused && data.overview != nil ? 1 : 0)
        }
        .frame(width: Self.width, alignment: .leading)
    }

    private var still: some View {
        RemoteImage(url: data.thumbnail, maxPixels: 800, blur: data.spoiler ? SpoilerStill.blurRadius : 0)
            .frame(width: Self.width, height: Self.height)
            .clipped()
            .spoilerMark(data.spoiler)
            .overlay(alignment: .topTrailing) { watchedMark }
            .overlay(alignment: .bottom) { progressBar }
            .clipShape(RoundedRectangle(cornerRadius: theme.radius.row, style: .continuous))
    }

    @ViewBuilder private var watchedMark: some View {
        if data.watched, theme.stage {
            WatchedMark().accessibilityHidden(false).accessibilityLabel("Gesehen")
        } else if data.watched {
            Image(systemName: "checkmark.circle.fill")
                .font(theme.type.font(.sectionTitle))
                .foregroundStyle(Theme.Tone.ok.color)
                .padding(theme.space.xs)
                .background(Circle().fill(Theme.Palette.badgeOnImage))
                .padding(theme.space.xs)
                .accessibilityLabel("Gesehen")
        }
    }

    @ViewBuilder private var progressBar: some View {
        if let p = data.progress, theme.stage {
            ThemeProgressBar(fraction: p)
        } else if let p = data.progress {
            ProgressView(value: p)
                .tint(theme.color.primary)
                .padding(.horizontal, theme.space.s)
                .padding(.bottom, theme.space.xs)
        }
    }
}

/// „Stille Bühne“: the free picture of an episode with the watched mark and the progress in it.
struct StageEpisodeStill: View {
    let data: EpisodeLabelData

    var body: some View {
        let size = StageMetrics.episode
        RemoteImage(url: data.thumbnail, maxPixels: 800, blur: data.spoiler ? SpoilerStill.blurRadius : 0)
            .frame(width: size.width, height: size.height)
            .clipped()
            .spoilerMark(data.spoiler)
            .overlay { if data.watched { WatchedMark() } }
            .overlay { if let p = data.progress { ThemeProgressBar(fraction: p) } }
    }
}

/// Number, title, runtime and date under a picture; moves down with the lifted picture.
struct StageEpisodeCaption: View {
    let title: String
    let detail: [String?]
    let lowered: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        let line = DesignText.metaLine(detail)
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(theme.type.stage(29, .semibold)).foregroundStyle(.white).lineLimit(1)
            Text(line.isEmpty ? " " : line).font(theme.type.stage(29, .regular)).monospacedDigit()
                .foregroundStyle(Theme.Stage.secondary).lineLimit(1)
        }
        .offset(y: lowered ? 14 : 0)
        .animation(theme.motion.focusAnimation, value: lowered)
        .accessibilityHidden(true)
    }
}

/// Task 5.3 (`episodes = liste`): today's list row (still left, title with mark or progress, two lines of text).
struct EpisodeListLabel: View {
    let data: EpisodeLabelData

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            RemoteImage(url: data.thumbnail, maxPixels: 560, blur: data.spoiler ? SpoilerStill.blurRadius : 0)
                .frame(width: 280, height: 158).clipped()
                .spoilerMark(data.spoiler)
            // Welle F-i: Farben aus den Tokens (`textRoleInRow`, Zeilenstil), kein Systemknopf mit Akzentfarbe.
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                HStack {
                    Text(data.heading).textRoleInRow(.rowTitleEmphasis)
                    if data.watched {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.Tone.ok.color)
                    } else if let p = data.progress {
                        ProgressView(value: p).frame(width: 120)
                    }
                }
                if let o = data.overview {
                    Text(o).textRoleInRow(.rowDetail).lineLimit(2).multilineTextAlignment(.leading)
                }
            }
            Spacer()
        }
    }
}

/// Whole text of one episode, for the sheet.
struct EpisodeText: Identifiable {
    let title: String
    let text: String
    var id: String { title }
}

/// What the long-press menu of an episode does.
enum EpisodeMenuAction { case watched, unwatched, watchedUpTo }

/// Long press on an episode: watched or not, everything up to it, and its whole description (the card cuts it).
struct EpisodeMenu: ViewModifier {
    let data: EpisodeLabelData
    let season: Int
    /// An episode before it is still open (`EpisodePlan.offersUpTo`).
    let offersUpTo: Bool
    let mark: (EpisodeMenuAction) -> Void
    let show: (EpisodeText) -> Void

    func body(content: Content) -> some View {
        content.contextMenu {
            if data.watched {
                Button { mark(.unwatched) } label: { Label("Als ungesehen markieren", systemImage: ActionSymbol.markUnwatched) }
            } else {
                Button { mark(.watched) } label: { Label("Als gesehen markieren", systemImage: ActionSymbol.episodeSeen) }
            }
            if offersUpTo {
                Button { mark(.watchedUpTo) } label: { Label("Alle bis hier als gesehen markieren", systemImage: ActionSymbol.seenUpTo) }
            }
            if let text = data.overview, !text.isEmpty {
                Button { show(EpisodeText(title: "S\(season) F\(data.number) · \(data.title)", text: text)) } label: {
                    Label("Beschreibung lesen", systemImage: "text.alignleft")
                }
            }
        }
    }
}
