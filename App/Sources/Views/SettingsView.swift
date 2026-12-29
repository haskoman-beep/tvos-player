import SwiftUI
import PlayerCore

/// Wave S: categories, order, groups and scope live in PlayerCore (`SettingsCategory`, `SettingsGroup`);
/// the app adds symbol and tile colour.
extension SettingsCategory {
    var symbol: String {
        switch self {
        case .profile: "person.crop.circle"
        case .addons: "puzzlepiece.extension"
        case .sources: "list.bullet.rectangle"
        case .home: "house"
        case .appearance: "paintpalette"
        case .playback: "play.rectangle"
        case .audio: "captions.bubble"
        case .picture: "tv.and.hifispeaker.fill"
        case .system: "gearshape.2"
        }
    }

    /// Kategoriefarbe der Symbolkacheln (F-0 `Theme.CategoryTint`).
    var tint: Color {
        switch self {
        case .profile: Theme.CategoryTint.profile.color
        case .addons: Theme.CategoryTint.addons.color
        case .sources: Theme.CategoryTint.sources.color
        case .home: Theme.CategoryTint.home.color
        case .appearance: Theme.CategoryTint.appearance.color
        case .playback: Theme.CategoryTint.playback.color
        case .audio: Theme.CategoryTint.audio.color
        case .picture: Theme.CategoryTint.picture.color
        case .system: Theme.CategoryTint.system.color
        }
    }
}

/// Einstellungen des aktiven Profils (jedes Profil ist komplett eigenständig).
/// Task 5.6 (D-19): three layouts from the look (`global.settingsLayout`), all with the same entries
/// (`SettingsLayoutTree`) and the same category pages:
/// - `spalten` (today): left phone entry, search and the categories (groups set apart by a gap), right the rows of the
///   focused category and the explanation of the focused row. Focus and Menu: `CategoryList` (fix-einstellungen):
///   Menu from the content to the active category, from the column `leave`.
/// - `kacheln`: title and a grid of tiles; a tile opens its category as a page of its own (`SettingsTilesView`).
/// - `liste`: one centred list of the categories, opened the same way (`SettingsListView`).
/// Subpages live in the NavigationStack and close themselves first.
struct SettingsView: View {
    @Environment(AppModel.self) var model
    @Binding var selected: SettingsCategory
    /// Zurück in der obersten Ebene: verlässt die Einstellungen (RootView wechselt zum Start-Tab, N2).
    /// Ohne Standardwert (fix-einstellungen Minor 1): ein vergessener Aufrufer fiele sonst still in ein No-op.
    /// Task 5.6: gets the level for the log line (column, tile grid or list).
    let leave: (String) -> Void
    /// The two columns answer the Menu handler of the `TabView` through this (right column → active category).
    let menuStep: CategoryMenuStep
    @Environment(\.theme) private var theme
    /// Layout drawn last, and whether the root is on screen: a new layout waits until no subpage is open
    /// (`SettingsLayoutTree.shown`), else the link of the open page would leave the root and pop it.
    @State private var latched: LookSettingsLayout?
    @State private var rootVisible = false

    private var layout: LookSettingsLayout {
        SettingsLayoutTree.shown(latched: latched, current: theme.chrome.settingsLayout, rootVisible: rootVisible)
    }

    var body: some View {
        layoutBody(layout)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .settingsSurface()
            .onChange(of: selected) { _, c in RemoteLog.info("nav", "Einstellungen: Kategorie \(c.title)") }
            .onAppear {
                rootVisible = true
                adopt(theme.chrome.settingsLayout)
            }
            .onDisappear { rootVisible = false }
            .onChange(of: theme.chrome.settingsLayout) { _, l in if rootVisible { adopt(l) } }
    }

    @ViewBuilder private func layoutBody(_ l: LookSettingsLayout) -> some View {
        switch l {
        case .spalten:
            CategoryList(items: SettingsCategory.allCases, selected: $selected,
                         entry: { CategoryEntry(title: $0.title, symbol: $0.symbol, tint: $0.tint) },
                         groupLabel: { $0.startsGroup && $0 != SettingsCategory.allCases.first ? .gap : nil },
                         menuStep: menuStep,
                         compact: true,
                         onExit: { leave("Kategorienspalte") },
                         header: { headerTiles },
                         content: { content($0) })
        case .kacheln:
            SettingsTilesView(selected: $selected, leave: { leave("Kachelraster") }, header: { headerTiles }, content: { content($0) })
        case .liste:
            SettingsListView(selected: $selected, leave: { leave("Liste") }, header: { headerTiles }, content: { content($0) })
        }
    }

    private func adopt(_ l: LookSettingsLayout) {
        if let latched, latched != l { RemoteLog.info("nav", "Einstellungs-Layout \(latched.rawValue) → \(l.rawValue)") }
        latched = l
    }

    /// Kopf: nur Knöpfe als Wurzeln, kein Container (Vorgabe von `CategoryList`: `.focused` gilt dann für jeden).
    @ViewBuilder private var headerTiles: some View {
        phoneTile
        searchTile
    }

    private var searchTile: some View {
        NavigationLink {
            SettingsSearchView()
        } label: {
            SettingsHeaderTileLabel(symbol: "magnifyingglass", title: "Suchen")
        }
        .buttonStyle(ThemeRowButtonStyle(minHeight: Theme.Layout.compactRowMinHeight, maxWidth: .infinity, verticalPadding: Theme.Space.xs))
        .settingsRowAccessibility(title: SettingsSearchView.title, detail: SettingsSearchView.detail, accessory: .chevron)
    }

    private var phoneTile: some View {
        NavigationLink {
            PhoneInputView()
        } label: {
            SettingsHeaderTileLabel(symbol: "qrcode", title: "Handy")
        }
        .buttonStyle(ThemeRowButtonStyle(minHeight: Theme.Layout.compactRowMinHeight, maxWidth: .infinity, verticalPadding: Theme.Space.xs))
        .settingsRowAccessibility(title: "Am Handy einrichten", detail: "Addons, Schlüssel, Importe", accessory: .chevron)
    }

    private func content(_ c: SettingsCategory) -> some View { SettingsCategoryContent(category: c) }
}

/// Short label of the two buttons above the categories (VoiceOver reads the full name).
private struct SettingsHeaderTileLabel: View {
    let symbol: String
    let title: String

    var body: some View {
        HStack(spacing: Theme.Space.s) {
            IconTile(symbol: symbol, color: Theme.CategoryTint.system.color)
            Text(title).textRoleInRow(.rowTitle).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// The page of one category (all layouts and the hits of the settings search).
struct SettingsCategoryContent: View {
    let category: SettingsCategory

    var body: some View {
        switch category {
        case .profile: ProfileSettings()
        case .addons: AddonSettings()
        case .sources: SourceCategorySettings()
        case .home: HomeCategorySettings()
        case .appearance: AppearanceSettings()
        case .playback: PlaybackSettings()
        case .audio: AudioSettings()
        case .picture: PictureSoundSettings()
        case .system: SystemSettings()
        }
    }
}

extension AppModel {
    /// Bindung an ein Feld des aktiven Profils; Änderungen laufen über `update` (speichert sofort).
    func binding<T>(_ kp: WritableKeyPath<Profile, T>) -> Binding<T> {
        Binding(get: { self.profile[keyPath: kp] }, set: { v in self.update { $0[keyPath: kp] = v } })
    }

    /// Wave S round 2: binding into the device settings (Bild & Ton), not the profile.
    func deviceBinding<T>(_ kp: WritableKeyPath<DeviceSettings, T>) -> Binding<T> {
        Binding(get: { self.device[keyPath: kp] }, set: { v in self.updateDevice { $0[keyPath: kp] = v } })
    }
}

extension AccentChoice {
    var color: Color {
        switch self {
        case .blue: .blue
        case .purple: .purple
        case .pink: .pink
        case .orange: .orange
        case .green: .green
        case .white: .white
        }
    }

    /// Name wie in der Zusammenfassung (PlayerCore `SettingsSummary.accentName`).
    var label: String { SettingsSummary.accentName(self) }
}
