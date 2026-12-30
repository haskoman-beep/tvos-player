import SwiftUI
import PlayerCore

/// Bibliothek (Spec §5, §7a.5): one list at a time as a grid (Weiterschauen, Merkliste, Verlauf), chosen in the bar on
/// top, with its own order; „TorBox“ shows the user's files.
struct LibraryView: View {
    @Environment(AppModel.self) var model
    /// nil until the first appearance picked one.
    @State private var section: LibrarySection?
    @State private var watchlist: [MetaPreview]?
    @State private var watchlistFailed = false
    @State private var retry = 0
    @FocusState private var focusedSection: LibrarySection?
    /// Last order per list, on this Apple TV.
    @AppStorage("library.sort.continueWatching") private var sortContinue = LibrarySort.recent
    @AppStorage("library.sort.watchlist") private var sortWatchlist = LibrarySort.recent
    @AppStorage("library.sort.history") private var sortHistory = LibrarySort.recent
    /// Fokus-Entprellung wie auf der Startseite (ohne Hero): treibt das Vorladen der Quellen.
    @State private var focus = HomeFocus()

    private static let historyLimit = 500

    var body: some View {
        let connected = model.isConnected("trakt") || model.isConnected("simkl")
        let lists: [LibrarySection: [MetaPreview]] = [
            .continueWatching: model.progress.continueWatching(limit: 200).map(\.item),
            .watchlist: watchlist ?? [],
            .history: model.progress.history(limit: Self.historyLimit).map(\.item),
        ]
        let current = section ?? start(lists, connected: connected)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Theme.Space.l) {
                HStack(spacing: Theme.Space.m) {
                    ChoiceBar(values: sections, selected: current, title: { $0.label(count: lists[$0]?.count) }, focus: $focusedSection) {
                        section = $0
                        RemoteLog.info("bibliothek", "Liste \($0.title)")
                    }
                    Spacer(minLength: 0)
                    if (lists[current]?.count ?? 0) > 1 { sortMenu(current) }
                }
                .padding(.horizontal, Theme.Space.edge)
                .focusSection()
                // The section holds the sort menu too: into it, always the chosen list, not what lies nearest.
                .defaultFocus($focusedSection, current, priority: .userInitiated)
                if current == .files {
                    TorBoxFilesRow()
                } else if let items = lists[current], !items.isEmpty {
                    LibraryGrid(items: sort(current).wrappedValue.apply(items), section: current,
                                targets: current == .continueWatching ? model.progress.resumeTargets(limit: 200) : [:])
                        // Another list or order starts at its first poster.
                        .id("\(current.rawValue)|\(sort(current).wrappedValue.rawValue)")
                } else {
                    hint(current, connected: connected).padding(.horizontal, Theme.Space.edge)
                }
            }
            .padding(.vertical, Theme.Space.edgeVertical)
        }
        // A1: dunkler, ruhiger Grund wie die Bedienseiten.
        .settingsSurface()
        .environment(focus)
        .onAppear { if section == nil { section = start(lists, connected: connected) } }
        .task(id: "\(model.profile.id)|\(connected)|\(retry)|\(model.catalogStamp(.list(.watchlist)))") {
            guard connected else { watchlist = nil; return }
            let load = await model.loadItems(.watchlist)
            guard !Task.isCancelled else { return }
            watchlist = load.items
            watchlistFailed = load.failed
        }
    }

    private var sections: [LibrarySection] {
        let files = model.profile.apiKeys["torbox"]?.isEmpty == false
        return LibrarySection.allCases.filter { $0 != .files || files }
    }

    /// The first list that has something in it.
    private func start(_ lists: [LibrarySection: [MetaPreview]], connected: Bool) -> LibrarySection {
        if lists[.continueWatching]?.isEmpty == false { return .continueWatching }
        return connected ? .watchlist : .history
    }

    private func sort(_ s: LibrarySection) -> Binding<LibrarySort> {
        switch s {
        case .watchlist: $sortWatchlist
        case .history: $sortHistory
        case .continueWatching, .files: $sortContinue
        }
    }

    private func sortMenu(_ s: LibrarySection) -> some View {
        let chosen = sort(s)
        return Menu {
            Picker("Reihenfolge", selection: chosen) {
                ForEach(LibrarySort.allCases, id: \.self) { Text($0.title(in: s)).tag($0) }
            }
        } label: {
            HStack(spacing: Theme.Space.xs) {
                Text(chosen.wrappedValue.title(in: s))
                Image(systemName: "chevron.down").imageScale(.small)
            }
        }
        .menuStyle(.button)
        .buttonStyle(ThemeActionButtonStyle())
        .accessibilityLabel("Reihenfolge")
        .accessibilityValue(chosen.wrappedValue.title(in: s))
    }

    @ViewBuilder private func hint(_ s: LibrarySection, connected: Bool) -> some View {
        switch s {
        case .watchlist where !connected:
            LibraryHint(text: "Die Merkliste kommt aus Trakt oder Simkl (Einstellungen → \(SettingsCategory.profile.title)).")
        case .watchlist where watchlist == nil:
            ProgressView()
        case .watchlist where watchlistFailed:
            Button("Laden fehlgeschlagen – erneut versuchen") { retry += 1 }.buttonStyle(ThemeActionButtonStyle())
        case .watchlist: LibraryHint(text: "Noch nichts gemerkt. Lange auf ein Poster drücken, dann „Auf die Merkliste“.")
        case .history: LibraryHint(text: "Noch nichts zu Ende gesehen.")
        case .continueWatching, .files: LibraryHint(text: "Nichts angefangen.")
        }
    }
}

/// The posters of one list. Its own view: a focus step redraws the grid only and never sorts the lists again.
private struct LibraryGrid: View {
    @Environment(AppModel.self) private var model
    let items: [MetaPreview]
    let section: LibrarySection
    let targets: [String: WatchProgress]
    @FocusState private var focusedID: String?

    var body: some View {
        let a = model.profile.appearance
        let scale = a.cardSize.scale
        let tile = PosterSize.tileSize(.poster, scale: scale)
        let spacing = PosterSize.spacing(scale: scale)
        let band = a.titles.posterBadges == .bottom ? PosterQualityBadges.bandHeight : 0
        let columns = GenreGrid.columns(width: 1920 - 2 * Theme.Space.edge, tileWidth: tile.width, spacing: spacing)
        let rowGap = Theme.Focus.cardRowPadding(height: FocusHeadroom.tallest([.poster], cardScale: scale, posterExtra: band),
                                                minimum: Theme.Space.l * scale)
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(tile.width), spacing: spacing), count: columns),
                         alignment: .leading, spacing: rowGap) {
            ForEach(items) { m in
                let route = targets[m.id].map { HomeRowView.resumeRoute(m, $0) } ?? .detail(m)
                NavigationLinkish(route: route, onActivate: { $0 }, label: PosterCard(item: m).equatable())
                    .tileMenu(m, inContinueRow: section == .continueWatching, inWatchlistRow: section == .watchlist, resume: route.resumeRequest) {
                        focusNeighbour(of: m.id)
                    }
                    .focused($focusedID, equals: m.id)
                    .zIndex(focusedID == m.id ? 1 : 0)
            }
        }
        .padding(.horizontal, Theme.Space.edge)
        .focusSection()
        .defaultFocus($focusedID, items.first?.id, priority: .userInitiated)
        .environment(\.cardScale, scale)
        .environment(\.imageDecodeScaleCap, GridImageScale.cap)
        .environment(\.prefetchRow, PrefetchRow(key: "library|\(section.rawValue)", title: "Bibliothek \(section.title)"))
    }

    /// The card leaves the grid through its menu: the focus goes on to the next one, as in the home rows.
    private func focusNeighbour(of id: String) {
        guard let i = items.firstIndex(where: { $0.id == id }), let n = TileMenuAction.neighbour(removing: i, count: items.count) else { return }
        let target = items[n].id
        Task { @MainActor in
            // The closing menu gives the focus back to the card that is leaving, on tvOS 26 also after the neighbour
            // had it: watch for a second. Any other card means the user moved on.
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(100))
                if let now = focusedID, now != id, now != target { return }
                if focusedID != target { focusedID = target }
            }
        }
    }
}

private struct LibraryHint: View {
    let text: String

    var body: some View { Text(text).quietHintStyle().frame(height: 120) }
}
