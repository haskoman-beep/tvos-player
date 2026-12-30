import SwiftUI
import Combine
import PlayerCore

/// Besetzung, ähnliche Titel und „Über“ (alles aus dem einen TMDB-Abruf).
struct DetailExtras: View {
    @Environment(\.navigate) private var navigate
    @Environment(AppModel.self) var model
    let info: LocalizedMeta
    let isSeries: Bool
    /// Task 5.3: width of the cast row (layout „zentriert“: 860), nil = the page width.
    var castWidth: CGFloat? = nil
    @Environment(\.theme) private var theme
    /// The other films of the title's series (`TMDBClient.otherParts`).
    @State private var parts: [MetaPreview] = []

    /// Similar titles without the films already listed as parts of the series.
    private var similarTitles: [MetaPreview] {
        let known = Set(parts.map(\.rowKey))
        return known.isEmpty ? info.recommendations : info.recommendations.filter { !known.contains($0.rowKey) }
    }

    /// Wave F-k: vertical room of „Ähnliche Titel“ (`.card` lift of a 360 pt poster + quality strip below).
    private var similarPadding: CGFloat {
        let strip = model.profile.appearance.titles.posterBadges == .bottom ? PosterQualityBadges.bandHeight : 0
        return Theme.Focus.cardRowPadding(height: FocusHeadroom.tallest([.poster], cardScale: 1, posterExtra: strip),
                                          minimum: Theme.Focus.tileRowPadding)
    }

    /// Wave F-k: „Plaketten: Ähnliche Titel n/m mit Qualität“ (source cache, filled by the visible-tile prefetch).
    /// Once per page and count (`CollectionRowLog`, keyed by the page's titles), after the count rested 2 s.
    private func noteSimilarBadges() {
        let m = model, recs = info.recommendations
        guard !recs.isEmpty else { return }
        CollectionRowLog.noteLater(row: "badges|similar|" + recs.prefix(3).map(\.id).joined(separator: ",")) {
            let a = m.profile.appearance
            let n = recs.filter { PosterBadgeStats.hasBadges(QualityBadgeCache.shared.best(for: $0, model: m), settings: a.badges) }.count
            return PosterBadgeStats.logLine(row: "Ähnliche Titel", withQuality: n, total: recs.count, placement: a.titles.posterBadges)
        }
    }

    var body: some View {
        Group { if theme.stage { stageSections } else { classicSections } }
            .task(id: info.filmSeries) {
                guard let series = info.filmSeries, let tmdb = model.tmdb else { parts = []; return }
                let found = (try? await tmdb.otherParts(of: series, than: info.tmdbID)) ?? []
                if !Task.isCancelled { parts = found }
            }
    }

    private var sections: [DetailSection] {
        DetailSection.order(cast: showsCast, studios: !info.studioLogos.isEmpty, series: info.filmSeries != nil && !parts.isEmpty,
                            similar: !similarTitles.isEmpty, about: !aboutRows.isEmpty)
    }

    private func title(_ s: DetailSection) -> String {
        switch s {
        case .studios: isSeries ? "Sender & Studios" : "Studios"
        case .cast: "Besetzung"
        case .series: info.filmSeries?.name ?? ""
        case .similar: "Ähnliche Titel"
        case .about: "Über"
        }
    }

    @ViewBuilder private func content(_ s: DetailSection) -> some View {
        switch s {
        case .studios: studios
        case .cast: cast
        case .series: posterRow(parts, key: "series", title: title(.series))
        case .similar: similar
        case .about: about
        }
    }

    /// Lift room the rows of a section have above and below themselves.
    private func room(_ s: DetailSection) -> CGFloat {
        switch s {
        case .studios, .cast: Theme.Focus.tileRowPadding
        case .series, .similar: similarPadding
        case .about: 0
        }
    }

    private var classicSections: some View {
        VStack(alignment: .leading, spacing: Theme.Space.l) {
            ForEach(sections, id: \.self) { s in
                SectionHeading(title: title(s))
                content(s)
            }
        }
    }

    /// Stage: a heading stands close to its row and far from the row above it. The rows bring room for the lift of a
    /// focused card; it counts as part of these gaps.
    private var stageSections: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(sections, id: \.self) { s in stageSection(title(s), room: room(s)) { content(s) } }
        }
    }

    /// `room`: lift room the content has above and below itself.
    private func stageSection<C: View>(_ title: String, room: CGFloat, @ViewBuilder content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHeading(title: title)
            content().padding(.top, StageMetrics.headingGap - room).padding(.bottom, StageMetrics.sectionGap - room)
        }
    }

    private var showsCast: Bool { !info.cast.isEmpty && theme.detail.cast != .aus }

    /// Task 5.3: `detail.cast` (circles, cards, one text line or off; `CastRow`).
    private var cast: some View {
        CastRow(cast: info.cast, style: theme.detail.cast)
            .frame(maxWidth: castWidth, alignment: .leading)
            // Layout „zentriert“: the narrow row can be entered from the whole page width.
            .frame(maxWidth: .infinity, alignment: .leading)
            .focusSection()
    }

    /// Build 7: focusable plates → studio page; the log line comes after the logo lookups.
    private var studios: some View {
        StudioRow(studios: info.studioLogos, titleID: info.tmdbID, fromSeries: isSeries)
    }

    /// Wave F-k: same room for the card lift as the home rows (poster at factor 1), at least 44.
    private func posterRow(_ titles: [MetaPreview], key: String, title: String) -> some View {
        WholeCardRow(gap: 40, padding: similarPadding) {
            ForEach(titles) { m in
                NavigationLinkish(route: .detail(m), onActivate: { $0 }, label: PosterCard(item: m))
                    .modifier(RestPrefetch(route: .detail(m)))
                    .tileMenu(m)   // Wave L
                    .wholeCard()
            }
        }
        // Wave F-k R1: these tiles prefetch their sources too (badge); log line per page, after 2 s of rest.
        .environment(\.prefetchRow, PrefetchRow(key: key, title: title))
        .environment(\.dimsWatchedCards, true)
    }

    private var similar: some View {
        posterRow(similarTitles, key: "similar", title: "Ähnliche Titel")
        .task(id: info.recommendations.map(\.id)) { noteSimilarBadges() }
        .onReceive(QualityBadgeCache.shared.stored) { ids in
            // Wave F-k R2 (m5): only when one of these titles got its sources (P3: batched IDs).
            guard info.recommendations.contains(where: { QualityBadgeCache.shared.match(ids, for: $0, model: model) != nil }) else { return }
            noteSimilarBadges()
        }
    }

    private var about: some View {
        Button {} label: {
            Grid(alignment: .leading, horizontalSpacing: 40, verticalSpacing: 14) {
                ForEach(aboutRows, id: \.0) { r in
                    GridRow {
                        Text(r.0).foregroundStyle(.secondary)
                        Text(r.1)
                    }
                }
            }
            .font(.callout).padding(36).frame(maxWidth: 1400, alignment: .leading)
        }
        .modifier(CardButtonStyleModifier(plate: true))
    }

    private var aboutRows: [(String, String)] {
        var r: [(String, String)] = []
        func add(_ k: String, _ v: String?) { if let v, !v.isEmpty { r.append((k, v)) } }
        add("Originaltitel", info.originalTitle)
        add(isSeries ? "Erstausstrahlung" : "Erschienen", info.releaseDate.flatMap(Self.germanDate))
        add(isSeries ? "Idee" : "Regie", info.creators.prefix(3).joined(separator: ", "))
        add("Drehbuch", info.writers.prefix(3).joined(separator: ", "))
        add(isSeries ? "Sender / Studio" : "Studio", info.studios.joined(separator: ", "))
        add("Land", info.countries.joined(separator: ", "))
        if let s = info.seasons { add("Umfang", "\(s) Staffel\(s == 1 ? "" : "n")" + (info.episodes.map { " · \($0) Folgen" } ?? "")) }
        add("Budget", info.budget.map(Self.money))
        add("Einspielergebnis", info.revenue.map(Self.money))
        add("Status", info.status.map(Self.statusText))
        return r
    }

    static func germanDate(_ s: String) -> String? {
        ISODate.germanDay(s)
    }

    static func money(_ v: Int) -> String {
        v >= 1_000_000 ? String(format: "%.0f Mio. $", Double(v) / 1_000_000) : "\(v) $"
    }

    static func statusText(_ s: String) -> String {
        switch s {
        case "Released": "Erschienen"
        case "Returning Series": "Läuft noch"
        case "Ended": "Beendet"
        case "Canceled": "Abgesetzt"
        case "In Production": "In Produktion"
        case "Post Production": "In Postproduktion"
        case "Planned": "Geplant"
        default: s
        }
    }
}

/// Wave F-p: a resting tile outside the home page („Ähnliche Titel“) fetches its sources like a home tile, so its
/// detail page shows the tech badges from the source cache at once.
private struct RestPrefetch: ViewModifier {
    @Environment(AppModel.self) var model
    let route: Route
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .onChange(of: focused) { _, f in
                if f { StreamPrefetcher.shared.requestAfterRest(route, model: model) } else { StreamPrefetcher.shared.cancelRest(route) }
            }
            // R1: the tile goes away with focus on it (page left within 350 ms): no stale request.
            .onDisappear { StreamPrefetcher.shared.cancelRest(route) }
    }
}
