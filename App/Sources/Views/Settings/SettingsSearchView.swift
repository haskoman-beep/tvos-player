import SwiftUI
import PlayerCore

/// „Einstellung suchen“: hits of `SettingsSearch` with their place. A hit opens its settings page as a page of its own
/// with the focus on the row (`settingsTarget`); Menu there goes back to the hit.
struct SettingsSearchView: View {
    static let title = "Einstellung suchen"
    static let detail = "Direkt zur Zeile"
    @State private var query = ""

    var body: some View {
        let hits = SettingsSearch.search(query)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("Zum Beispiel „Nachtmodus“, „Receiver“ oder „Schrift“.").textRole(.rowDetail)
                } else if hits.isEmpty {
                    Text("Nichts gefunden für „\(query)“.").textRole(.rowDetail)
                }
                ForEach(hits) { e in
                    SettingsLinkRow(symbol: e.category.symbol, tint: e.category.tint, title: e.title,
                                    detail: DesignText.metaLine([e.path, e.note]), detailAlwaysVisible: true) {
                        SettingsTargetScreen(entry: e)
                    }
                }
            }
            .frame(maxWidth: Theme.Layout.contentMaxWidth, alignment: .leading)
            .padding(.horizontal, Theme.Space.edge)
            .padding(.vertical, Theme.Space.edgeVertical)
            .frame(maxWidth: .infinity)   // else the page is only as wide as the rows and the tab behind shows at the sides
        }
        .settingsSurface()
        .searchable(text: $query, prompt: Self.title)
        .onAppear { RemoteLog.info("nav", "Einstellungen › Suche") }
    }
}

/// The category page of a hit, opened from the search.
private struct SettingsTargetScreen: View {
    let entry: SettingsSearchEntry

    var body: some View {
        Group {
            if let page = entry.page {
                AppearanceSubpage(page: page, keepsTarget: true)
            } else {
                SettingsCategoryContent(category: entry.category)
            }
        }
            .environment(\.settingsTarget, entry.rowKey)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .settingsSurface()
            .onAppear { RemoteLog.info("nav", "Einstellungen › Suche › \(entry.path) › \(entry.title)") }
    }
}

/// Row the focus goes to when a settings page was opened from the search (`SettingsSearchEntry.rowKey`); nil elsewhere.
private struct SettingsTargetKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    var settingsTarget: String? {
        get { self[SettingsTargetKey.self] }
        set { self[SettingsTargetKey.self] = newValue }
    }
}

/// On every settings row (`settingsRowAccessibility`): takes the focus once when the row is the target.
struct SettingsTargetModifier: ViewModifier {
    let key: String
    @Environment(\.settingsTarget) private var target

    func body(content: Content) -> some View {
        // Neither the target nor a row's key changes while a page is shown, so a row keeps its identity.
        if target == key { content.modifier(TakeFocusOnce()) } else { content }
    }

    private struct TakeFocusOnce: ViewModifier {
        @FocusState private var focused: Bool
        /// Not again when a subpage closes: the focus then returns to the row it came from.
        @State private var done = false

        func body(content: Content) -> some View {
            content
                .focused($focused)
                .task {
                    guard !done else { return }
                    done = true
                    // The page takes its default focus during the push; ask until the row has it (at most 0.6 s).
                    for _ in 0..<12 {
                        focused = true
                        try? await Task.sleep(for: .milliseconds(50))
                        if focused || Task.isCancelled { return }
                    }
                    RemoteLog.info("nav", "Einstellungen › Suche: Zeile bekam den Fokus nicht")
                }
        }
    }
}
