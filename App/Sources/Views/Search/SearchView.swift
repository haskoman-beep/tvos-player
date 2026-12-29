import SwiftUI
import Combine
import PlayerCore

/// Suche über TMDB (Filme + Serien).
struct SearchView: View {
    @Environment(AppModel.self) var model
    @State private var query = ""
    /// Hits, state and the rule that only the newest search may set them (PlayerCore).
    @State private var search = SearchState()
    /// Raised by the keyboard's search key and „Erneut suchen“: searches at once.
    @State private var submits = 0
    @State private var handledSubmits = 0

    private struct SearchKey: Equatable { var query: String; var submits: Int }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 30) {
                TextField("Film oder Serie suchen", text: $query)
                    .onSubmit { submits += 1 }
                    .padding(.horizontal, 60)
                if model.tmdb == nil { Text("Für die Suche fehlt der TMDB-Key (Einstellungen → \(SettingsCategory.profile.title)).").foregroundStyle(.secondary).padding(.leading, 60) }
                switch search.phase {
                case .searching: ProgressView().padding(.leading, 60)
                case .empty: Text("Keine Treffer für „\(search.text)“.").foregroundStyle(.secondary).padding(.leading, 60)
                case .failed:
                    VStack(alignment: .leading, spacing: 20) {
                        Text("Die Suche hat nicht geklappt. Prüfe Internetverbindung und TMDB-Key.").foregroundStyle(.secondary)
                        Button("Erneut suchen") { submits += 1 }
                    }
                    .padding(.leading, 60)
                case .idle, .shown: EmptyView()
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(240), spacing: 40), count: 6), alignment: .leading, spacing: 50) {
                    ForEach(search.items) { m in
                        NavigationLinkish(route: .detail(m), onActivate: { $0 }, label: PosterCard(item: m))
                            .tileMenu(m)   // Wave L
                    }
                }
                .padding(.horizontal, 60)
            }
            .padding(.vertical, 40)
        }
        // One task for typing and the search key: a new text or press cancels the search before it.
        .task(id: SearchKey(query: query, submits: submits)) {
            // Tippen entprellen: erst nach kurzer Pause suchen.
            if submits == handledSubmits {
                try? await Task.sleep(for: .milliseconds(600))
                guard !Task.isCancelled else { return }
            }
            handledSubmits = submits
            await run()
        }
    }

    private func run() async {
        guard let tmdb = model.tmdb else { search.clear(); return }
        guard let token = search.begin(text: query, context: "\(model.profile.id)|\(tmdb.language)") else { return }
        let hits = try? await tmdb.search(search.text)
        guard !Task.isCancelled else { return }
        search.finish(token, hits: hits)
    }
}
