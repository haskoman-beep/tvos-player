import SwiftUI
import PlayerCore

/// Last searches per profile, on this Apple TV only: not in the backup, not synced; removed with the profile.
enum SearchHistoryStore {
    private static func key(_ profile: UUID) -> String { "searchhistory.\(profile.uuidString)" }

    static func load(_ profile: UUID) -> SearchHistory {
        SearchHistory(UserDefaults.standard.stringArray(forKey: key(profile)) ?? [])
    }

    static func save(_ h: SearchHistory, for profile: UUID) {
        if h.texts.isEmpty { UserDefaults.standard.removeObject(forKey: key(profile)) }
        else { UserDefaults.standard.set(h.texts, forKey: key(profile)) }
    }
}

/// Start view of the search page: the last searches as buttons, below them the popular titles of the week.
struct SearchStart: View {
    let history: SearchHistory
    let popular: [MetaPreview]
    let onPick: (String) -> Void
    let onClear: () -> Void
    @FocusState private var focusedText: String?
    @FocusState private var focusedTitle: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.Space.xl) {
            if !history.texts.isEmpty {
                section("Zuletzt gesucht") {
                    ScrollView(.horizontal) {
                        HStack(spacing: Theme.Space.m) {
                            ForEach(history.texts, id: \.self) { t in
                                Button { onPick(t) } label: { chip(t) }.focused($focusedText, equals: t)
                            }
                            Button(action: onClear) { chip("Verlauf löschen", symbol: ActionSymbol.delete) }
                        }
                        .buttonStyle(ThemeTileButtonStyle())
                        .padding(.horizontal, Theme.Space.edge)
                        .padding(.vertical, Theme.Space.s)
                    }
                    .scrollClipDisabled()
                    .focusSection()
                    // Down from the wide field: the newest search, not the button in the middle (which may be „löschen“).
                    .defaultFocus($focusedText, history.texts.first, priority: .userInitiated)
                }
            }
            if !popular.isEmpty {
                section("Beliebt diese Woche") {
                    Strip(kind: .poster) {
                        ForEach(popular) { m in
                            NavigationLinkish(route: .detail(m), onActivate: { $0 }, label: PosterCard(item: m))
                                .tileMenu(m)
                                .focused($focusedTitle, equals: m.id)
                                .hiddenUnlessWhole()
                        }
                    }
                    .focusSection()
                    .defaultFocus($focusedTitle, popular.first?.id, priority: .userInitiated)
                }
            }
        }
    }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: Theme.Space.s) {
            Text(title).textRole(.sectionTitle).padding(.leading, Theme.Space.edge).accessibilityAddTraits(.isHeader)
            content()
        }
    }

    private func chip(_ text: String, symbol: String? = nil) -> some View {
        HStack(spacing: Theme.Space.s) {
            if let symbol { Image(systemName: symbol) }
            Text(text).lineLimit(1)
        }
        .font(.callout)
        .frame(maxWidth: 420)
        .fixedSize()
        .padding(.horizontal, Theme.Space.s)
    }
}
