import SwiftUI
import PlayerCore

/// Task 5.6 (D-19): settings layout `kacheln`. Title „Einstellungen“ with phone entry and search beside it, below the
/// nine categories in three columns, each with its current state (`SettingsCategory.summary`). A tile opens its category
/// as a page of its own; Menu there goes back to the grid, Menu on the grid leaves the settings (`leave`, N2).
struct SettingsTilesView<Header: View, Content: View>: View {
    @Binding var selected: SettingsCategory
    let leave: () -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: (SettingsCategory) -> Content
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @ObservedObject private var kit = FusionKitStore.shared
    @ObservedObject private var updater = AppUpdater.shared
    @FocusState private var focused: SettingsCategory?

    private var columns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: LookChrome.tileSpacing), count: LookChrome.tileColumns)
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: theme.space.l) {
                SettingsRootHeader(header: header)
                LazyVGrid(columns: columns, alignment: .leading, spacing: LookChrome.tileSpacing) {
                    ForEach(SettingsCategory.allCases) { c in
                        NavigationLink {
                            SettingsCategoryScreen(category: c) { content(c) }
                        } label: {
                            SettingsTileLabel(symbol: c.symbol, tint: c.tint, title: c.title, state: c.summary(model))
                        }
                        .buttonStyle(SettingsTileButtonStyle(radius: theme.chrome.tileRadius))
                        .focused($focused, equals: c)
                        .accessibilityLabel(c.title)
                        .accessibilityValue(c.summary(model))
                    }
                }
                .focusSection()
            }
            // 5.6-later: `theme.chrome.leadingExtra` (content from 150 in the sidebar) once the device shows what
            // `.sidebarAdaptable` reserves; until then every page starts at 80 (review I3).
            .padding(.vertical, theme.space.m)
        }
        .scrollClipDisabled()
        .defaultFocus($focused, selected)
        .onChange(of: focused) { _, c in if let c, c != selected { selected = c } }
        .onExitCommand(perform: leave)
    }
}

/// „Einstellungen“ with phone entry and search on the same line (tiles and list).
struct SettingsRootHeader<Header: View>: View {
    @ViewBuilder let header: () -> Header

    var body: some View {
        HStack(spacing: Theme.Space.m) {
            Text("Einstellungen").textRole(.pageTitle).accessibilityAddTraits(.isHeader)
            Spacer(minLength: Theme.Space.l)
            HStack(spacing: Theme.Space.s) { header() }.frame(width: Theme.Layout.categoryColumnWidth)
        }
        .focusSection()
    }
}

/// A category opened from a tile or the list: the same page as in the right column of `spalten`, as a page of its own.
struct SettingsCategoryScreen<Content: View>: View {
    let category: SettingsCategory
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .settingsSurface()
            .onAppear { RemoteLog.info("nav", "Einstellungen › \(category.title) (eigene Seite)") }
    }
}

/// Tile content: symbol and title at the top, the current state at the bottom.
private struct SettingsTileLabel: View {
    let symbol: String
    let tint: Color
    let title: String
    let state: String
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.s) {
            HStack(spacing: theme.space.m) {
                IconTile(symbol: symbol, color: tint)
                Text(title).textRoleInRow(.rowTitleEmphasis).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
            Text(state)
                .textRoleInRow(.rowDetail)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .padding(LookChrome.tileSpacing)
        .frame(maxWidth: .infinity, minHeight: LookChrome.tileHeight, maxHeight: LookChrome.tileHeight,
               alignment: .topLeading)
    }
}

/// Focus-aware tile surface from the theme: at rest `bg.raised`, focused white with the row text colours
/// (`textRoleInRow`), lifted by `focus.scale` with the focus shadow.
private struct SettingsTileButtonStyle: ButtonStyle {
    let radius: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        TileBody(configuration: configuration, radius: radius)
    }

    private struct TileBody: View {
        let configuration: Configuration
        let radius: CGFloat
        @Environment(\.isFocused) private var focused
        @Environment(\.theme) private var theme

        var body: some View {
            let shadow = theme.elevation.focus
            let scale: CGFloat = theme.stage && theme.still ? 1 : configuration.isPressed ? theme.focus.pressedScale : (focused ? theme.focus.scale : 1)
            configuration.label
                .background(!focused ? theme.color.raised : theme.stage && configuration.isPressed ? Theme.Stage.pressed : theme.color.rowFocused,
                            in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .scaleEffect(scale)
                .shadow(color: .black.opacity(focused ? shadow.opacity : 0),
                        radius: focused ? shadow.radius : 0, y: focused ? shadow.y : 0)
                .animation(theme.motion.focusChange(focused), value: focused)
                .animation(theme.motion.pressChange(configuration.isPressed), value: configuration.isPressed)
        }
    }
}
