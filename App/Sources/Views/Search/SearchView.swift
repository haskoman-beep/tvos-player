import SwiftUI
import Combine
import PlayerCore

/// Suche über TMDB (Filme, Serien, Personen). Before the input: `SearchStart`.
struct SearchView: View {
    @Environment(AppModel.self) var model
    @Environment(\.theme) private var theme
    @State private var query = ""
    /// Hits, state and the rule that only the newest search may set them (PlayerCore).
    @State private var search = SearchState()
    /// Raised by the keyboard's search key and „Erneut suchen“: searches at once.
    @State private var submits = 0
    @State private var handledSubmits = 0
    /// Start view: last searches of the profile and the popular titles of the week.
    @State private var history = SearchHistory()
    @State private var popular: [MetaPreview] = []
    /// What `popular` was loaded for.
    @State private var popularKey: StartKey?
    /// The focused hit, and the one to enter the hits on: the best one, later the one left last.
    @FocusState private var hit: String?
    @State private var lastHit: String?

    private struct SearchKey: Equatable { var query: String; var submits: Int }
    private struct StartKey: Equatable { var profile: UUID; var key: String?; var language: String? }

    private var startKey: StartKey {
        StartKey(profile: model.profile.id, key: model.profile.apiKeys["tmdb"], language: model.tmdb?.language)
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Theme.Space.xl) {
                TextField("Film, Serie oder Person suchen", text: $query)
                    .onSubmit { submits += 1 }
                    // Without the focus the system field is darker than the ground: a light plate keeps it visible.
                    .background(theme.color.row, in: Capsule())
                    .padding(.horizontal, Theme.Space.edge)
                if model.tmdb == nil { Text("Für die Suche fehlt der TMDB-Key (Einstellungen → \(SettingsCategory.profile.title)).").foregroundStyle(.secondary).padding(.leading, Theme.Space.edge) }
                switch search.phase {
                case .searching: ProgressView().padding(.leading, Theme.Space.edge)
                case .empty: Text("Keine Treffer für „\(search.text)“.").foregroundStyle(.secondary).padding(.leading, Theme.Space.edge)
                case .failed:
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Die Suche hat nicht geklappt. Prüfe Internetverbindung und TMDB-Key.").foregroundStyle(.secondary)
                        Button("Erneut suchen") { submits += 1 }
                    }
                    .padding(.leading, Theme.Space.edge)
                case .idle:
                    SearchStart(history: history, popular: popular, onPick: { query = $0; submits += 1 },
                                onClear: { store(SearchHistory()) })
                case .shown: EmptyView()
                }
                if search.peopleFirst { people }
                hits
                if !search.peopleFirst { people }
            }
            .padding(.vertical, 40)
        }
        // The same quiet ground as library, calendar and settings.
        .settingsSurface()
        .task(id: startKey) {
            history = SearchHistoryStore.load(model.profile.id)
            // The task also runs on the way back from a detail page: the row stays, the focus is on one of its cards.
            let key = startKey
            if popularKey == key, !popular.isEmpty { return }
            popular = []
            guard let tmdb = model.tmdb else { return }
            do {
                let hits = try await tmdb.trending()
                if !Task.isCancelled { popular = hits; popularKey = key }
            } catch {
                // The page works without this row; the reason is in the log.
                if !Task.isCancelled { RemoteLog.info("suche", "Beliebte Titel nicht geladen") }
            }
        }
        // One task for typing and the search key: a new text or press cancels the search before it.
        .task(id: SearchKey(query: query, submits: submits)) {
            // Tippen entprellen: erst nach kurzer Pause suchen.
            if submits == handledSubmits {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
            }
            let submitted = submits != handledSubmits
            handledSubmits = submits
            await run()
            if submitted, !Task.isCancelled, search.phase == .shown { remember(search.text) }
        }
    }

    private var hits: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(240), spacing: Theme.Space.l), count: 6), alignment: .leading, spacing: 50) {
            ForEach(search.items) { m in
                NavigationLinkish(route: .detail(m), onActivate: { remember(search.text); return $0 }, label: PosterCard(item: m))
                    .focused($hit, equals: m.id)
                    .tileMenu(m)   // Wave L
            }
        }
        .padding(.horizontal, Theme.Space.edge)
        .focusSection()
        .defaultFocus($hit, search.items.first { $0.id == lastHit }?.id ?? search.items.first?.id, priority: .userInitiated)
        .onChange(of: hit) { _, id in if let id { lastHit = id } }
        .onChange(of: search.items.map(\.id)) { lastHit = nil }
    }

    @ViewBuilder private var people: some View {
        if !search.people.isEmpty {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                SectionHeading(title: "Personen")
                CastRow(cast: search.people, style: .kreise, entersAtStart: true)
            }
            .padding(.horizontal, Theme.Space.edge)
            .focusSection()
        }
    }

    private func remember(_ text: String) {
        var h = history
        h.add(text)
        if h != history { store(h) }
    }

    private func store(_ h: SearchHistory) {
        history = h
        SearchHistoryStore.save(h, for: model.profile.id)
    }

    private func run() async {
        guard let tmdb = model.tmdb else { search.clear(); return }
        guard let token = search.begin(text: query, context: "\(model.profile.id)|\(tmdb.language)") else { return }
        let answer = try? await tmdb.searchAll(search.text)
        guard !Task.isCancelled else { return }
        search.finish(token, answer: answer)
    }
}
