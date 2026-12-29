import SwiftUI
import PlayerCore

/// Kalender (Spec §7a.3): Folgen der Serien aus Weiterschauen und Merkliste, gestern bis 14 Tage voraus, nach Tag.
struct CalendarView: View {
    @Environment(AppModel.self) var model
    @State private var episodes: [UpcomingEpisode] = []
    @ObservedObject private var revision = UpcomingRevision.shared   // Sendezeiten kommen nachträglich (Welle C-d)
    @State private var loaded = false
    @FocusState private var tile: String?
    @FocusState private var headerFocused: Bool
    /// Kacheln sind in dieser Ansicht schon einmal erschienen (Fokus-Übergabe von der Kopfzeile nur beim ersten Mal).
    @State private var tilesShown = false

    var body: some View {
        let days = Upcoming.days(episodes, today: Date(), calendar: Upcoming.localCalendar)
        let showTiles = model.tmdb != nil && loaded && !days.isEmpty
        let firstTile = showTiles ? days.first?.items.first?.id : nil
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: Theme.Space.l) {
                // Kopfzeile mit Titel und Lade-/Hinweiszeile = festes Fokusziel der Seite (bleibt in allen Zuständen
                // dasselbe). Ohne Fokussierbares im Inhalt (Laden, Hinweis) schlösse Zurück sonst die App.
                VStack(alignment: .leading, spacing: Theme.Space.l) {
                    Text("Kalender").textRole(.pageTitle).padding(.leading, Theme.Space.edge)
                        .accessibilityAddTraits(.isHeader)
                    if model.tmdb == nil {
                        CalendarHint(text: "TMDB-Key fehlt (Einstellungen → \(SettingsCategory.profile.title)).")
                    } else if !loaded {
                        ProgressView().padding(.leading, Theme.Space.edge)
                    } else if days.isEmpty {
                        CalendarHint(text: "Keine neuen Folgen in den nächsten 14 Tagen")
                    }
                }
                .quietFocusTarget()
                .focused($headerFocused)
                if showTiles {
                    ForEach(days, id: \.label) { day in
                        HStack(alignment: .top, spacing: Theme.Space.m) {
                            CalendarDayLabel(label: day.label).frame(width: Theme.Layout.calendarDayWidth, alignment: .leading)
                            VStack(spacing: Theme.Space.s) {
                                ForEach(day.items) { e in
                                    CalendarRow(episode: e)
                                        .focused($tile, equals: e.id)
                                        .tileMenu(e.seriesPreview)   // Wave L
                                }
                            }
                        }
                        .padding(.horizontal, Theme.Space.edge)
                    }
                }
            }
            .padding(.vertical, Theme.Space.edgeVertical)
        }
        // A1: dunkler, ruhiger Grund wie die Bedienseiten.
        .settingsSurface()
        // Mit Kacheln führt der Weg aus der Seitenleiste auf die erste Kachel, nicht auf die Kopfzeile.
        .defaultFocus($tile, firstTile, priority: .userInitiated)
        // Fokus lag beim Laden auf der Kopfzeile: beim ersten Erscheinen der Kacheln einmal auf die erste Kachel.
        // Nur dieses eine Mal, wer später per ▲ auf die Kopfzeile geht, bleibt dort.
        .onChange(of: showTiles) { _, shown in
            guard shown, !tilesShown else { return }
            tilesShown = true
            guard let firstTile, tile == nil, headerFocused else { return }
            DispatchQueue.main.async {
                guard tile == nil, headerFocused else { return }
                tile = firstTile
                RemoteLog.info("kalender", "Fokus von der Kopfzeile auf die erste Kachel")
            }
        }
        // A-B-5: `catalogWake` also rises when a new local day began, so the window (yesterday … +14) moves along.
        .task(id: "\(model.profile.id)|\(revision.value)|\(model.catalogWake)") {
            episodes = await model.upcoming()
            loaded = true
        }
    }
}

/// Hinweis statt Kacheln (kein TMDB-Key, keine Folgen); wird hell, solange die Kopfzeile den Fokus hat.
private struct CalendarHint: View {
    let text: String
    var body: some View {
        Text(text).quietHintStyle().frame(height: 120).padding(.leading, Theme.Space.edge)
    }
}

/// Day in the left column: „Heute“, „Mi 26.11.“ (weekday and date on two lines).
private struct CalendarDayLabel: View {
    let label: String

    var body: some View {
        let parts = label.split(separator: " ", maxSplits: 1).map(String.init)
        VStack(alignment: .leading, spacing: 0) {
            Text(parts.first ?? "").textRole(.sectionTitle)
            if parts.count > 1 { Text(parts[1]).textRole(.rowDetail) }
        }
        .padding(.top, Theme.Space.m)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isHeader)
    }
}

/// One episode: still (else the series backdrop or poster), series, „S2 F5 · Titel“ and the air time where known.
private struct CalendarRow: View {
    let episode: UpcomingEpisode
    @Environment(\.navigate) private var navigate

    var body: some View {
        Button { navigate(.detail(episode.seriesPreview)) } label: { CalendarRowLabel(episode: episode) }
            .buttonStyle(ThemeRowButtonStyle(minHeight: 0, maxWidth: .infinity, verticalPadding: Theme.Space.xs))
            .accessibilityElement(children: .combine)
    }
}

private struct CalendarRowLabel: View {
    let episode: UpcomingEpisode

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            FallbackImage(urls: [episode.still, episode.background, episode.poster], maxPixels: 480)
                .frame(width: 178, height: 100)
                .background(Theme.Palette.surface)   // an empty picture stays visible on the white focus
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.badge, style: .continuous))
            VStack(alignment: .leading, spacing: Theme.Space.xs / 2) {
                Text(episode.seriesName).textRoleInRow(.rowTitleEmphasis).lineLimit(1)
                Text(episode.detailLabel).textRoleInRow(.rowDetail).lineLimit(1)
            }
            Spacer(minLength: Theme.Space.m)
            if let time = episode.airTime { Text(time).textRoleInRow(.rowDetail).monospacedDigit() }
        }
        // The picture sits closer to the plate's edge than text would.
        .padding(.leading, -Theme.Space.s)
    }
}

/// Kachel der Reihe „Heute neu“: Serie mit Folge als Label (`releaseInfo`, z. B. „S2 F5“).
struct UpcomingTodayCard: View {
    let item: MetaPreview
    var landscape = false
    /// Task 5.1: series name on the picture (off when the home row shows the title below the card).
    var titleOnPicture = true
    /// Kartengröße aus der Darstellung (von `Strip` gesetzt, sonst 1); nur Querformat, Hochformat skaliert `PosterCard` selbst.
    @Environment(\.cardScale) private var scale

    var body: some View {
        Group {
            if landscape {
                let size = Theme.Tile.size(.landscape, scale)
                FallbackImage(urls: [item.background, item.poster], maxPixels: 900)
                    .frame(width: size.width, height: size.height).clipped()
                    .overlay(alignment: .bottomLeading) {
                        if titleOnPicture {
                            ZStack(alignment: .bottomLeading) {
                                ImageScrim()   // Task 5.1 (D-8)
                                Text(item.name).textRole(.rowTitleEmphasis).shadow(radius: 6)
                                    .padding(.horizontal, Theme.Space.s).padding(.bottom, Theme.Space.m)
                            }
                        }
                    }
            } else {
                // Hochformat wie alle Poster-Reihen: Kartengröße, Aufklappen, Scroll-Anker.
                // Die Fortschritts-Kapsel oben links würde das Folgen-Label verdecken → ausgeblendet.
                PosterCard(item: item)
                    .environment(\.hidesCardTopLabel, true)
            }
        }
        .overlay(alignment: .topLeading) {
            if let label = item.releaseInfo {
                ThemeBadge(kind: .status(nil, onImage: true), text: label).padding(Theme.Space.xs)
            }
        }
    }
}
