import SwiftUI
import PlayerCore

/// Kategorie „Startseite“ (Plan §2.2): Verwalter „Reihen & Collections“, Fusion-Kit, Import am Handy.
/// Reihen ordnen, hinzufügen und ausblenden passiert im Verwalter (Welle F-b2); Importe laufen über die Handy-Seite.
struct HomeSettings: View {
    @Environment(AppModel.self) var model
    /// Phase 0b: the link count below follows the store (the model no longer re-renders this page for it).
    @ObservedObject private var linkStore = CollectionLinkStore.shared

    var body: some View {
        let n = model.profile.home.rows.count
        NavigationLink { HomeManagerView() } label: {
            SettingsRowLabel(symbol: "rectangle.stack", tint: Theme.CategoryTint.home.color, title: "Reihen & Collections",
                             detail: "Reihenfolge, Stil, hinzufügen und ausblenden",
                             accessory: .valueChevron(n == 1 ? "1 Reihe" : "\(n) Reihen"), reserveDetailSpace: false)
        }
        .buttonStyle(ThemeRowButtonStyle())
        .settingsRowAccessibility(title: "Reihen & Collections", detail: nil, accessory: .value(n == 1 ? "1 Reihe" : "\(n) Reihen"))
        FusionKitSettingsView()
        // One way in for imports: by phone, or a link that can be fetched again later.
        let links = linkStore.links.count
        NavigationLink { CollectionLinksPage() } label: {
            SettingsRowLabel(symbol: "square.and.arrow.down", tint: Theme.CategoryTint.home.color, title: "Collections importieren",
                             detail: "Am Handy oder als Link: Widget-Export, Preview Pack, Collection-Export, TMDB- oder Trakt-Liste",
                             accessory: links == 0 ? .chevron : .valueChevron(links == 1 ? "1 Link" : "\(links) Links"),
                             reserveDetailSpace: false)
        }
        .buttonStyle(ThemeRowButtonStyle())
        .settingsRowAccessibility(title: "Collections importieren", detail: nil, accessory: .chevron)
        // Wave F-o: sound of the focus video on tiles (once per focus, at most about 12 s), default off.
        SettingsToggleRow(symbol: "speaker.wave.2", tint: Theme.CategoryTint.home.color, title: "Ton bei Kachel-Animation",
                          detail: "Spielt den Ton eines importierten Kachel-Videos einmal pro Fokus (höchstens etwa 12 s) – z. B. aus einem Preview Pack.",
                          reserveDetailSpace: false, isOn: model.binding(\.appearance.tileAnimationSound))
    }
}
