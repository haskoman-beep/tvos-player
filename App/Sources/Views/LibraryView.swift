import SwiftUI
import PlayerCore

/// Bibliothek (Spec §5, §7a.5): Weiterschauen, Merkliste, Verlauf.
struct LibraryView: View {
    @Environment(AppModel.self) var model
    @State private var continueRow = HomeRow(content: .list(.continueWatching), style: .landscape)
    @State private var watchlistRow = HomeRow(content: .list(.watchlist), style: .poster)
    /// Fokus-Entprellung wie auf der Startseite (ohne Hero): treibt das Vorladen der Quellen.
    @State private var focus = HomeFocus()

    var body: some View {
        let watchlist = model.isConnected("trakt") || model.isConnected("simkl")
        // Ohne Weiterschauen, Merkliste und Verlauf gäbe es nichts zu fokussieren (Zurück schlösse die App):
        // dann ist der Merklisten-Hinweis das Fokusziel.
        let nothingToFocus = !watchlist && model.progress.continueWatching().isEmpty && model.progress.history().isEmpty
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: Theme.Space.xl) {
                HomeRowView(row: continueRow, onActivate: { $0 }, entersAtStart: true)
                if watchlist {
                    HomeRowView(row: watchlistRow, onActivate: { $0 })
                } else {
                    LibraryHint(title: "Merkliste", text: "Die Merkliste kommt aus Trakt oder Simkl (Einstellungen → \(SettingsCategory.profile.title)).")
                        .quietFocusTarget(nothingToFocus)
                }
                HistoryRow()
                TorBoxFilesRow()
            }
            .padding(.vertical, Theme.Space.edgeVertical)
        }
        // A1: dunkler, ruhiger Grund wie die Bedienseiten.
        .settingsSurface()
        .environment(focus)
    }
}

/// Verlauf: lokal zu Ende gesehene Titel, neueste zuerst (Trakt/Simkl-Verlauf folgt später).
private struct HistoryRow: View {
    @Environment(AppModel.self) var model

    var body: some View {
        let items = model.progress.history().map(\.item)
        if items.isEmpty {
            LibraryHint(title: "Verlauf", text: "Noch nichts zu Ende gesehen.")
        } else {
            VStack(alignment: .leading, spacing: Theme.Space.s) {
                SectionHeading(title: "Verlauf").padding(.leading, Theme.Space.edge)
                Strip(kind: .poster) {
                    ForEach(items) { m in
                        NavigationLinkish(route: .detail(m), onActivate: { $0 }, label: PosterCard(item: m))
                            .tileMenu(m)   // Wave L
                            .hiddenUnlessWhole()
                    }
                }
                // Reached from any card above, also when no poster lies straight below it.
                .focusSection()
            }
        }
    }
}

private struct LibraryHint: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            SectionHeading(title: title)
            Text(text).quietHintStyle().frame(height: 120)
        }
        .padding(.leading, Theme.Space.edge)
    }
}
