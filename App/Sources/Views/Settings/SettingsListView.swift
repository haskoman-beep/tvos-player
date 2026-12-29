import SwiftUI
import PlayerCore

/// Task 5.6 (D-19): settings layout `liste`. One centred column (`LookChrome.listWidth`): title „Einstellungen“ with
/// phone entry and search, then one row per category with its current state. A row opens its category as a page of its
/// own; Menu there goes back to the row, Menu on the list leaves the settings (`leave`, N2).
struct SettingsListView<Header: View, Content: View>: View {
    @Binding var selected: SettingsCategory
    let leave: () -> Void
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: (SettingsCategory) -> Content
    @Environment(AppModel.self) private var model
    @ObservedObject private var kit = FusionKitStore.shared
    @ObservedObject private var updater = AppUpdater.shared
    @FocusState private var focused: SettingsCategory?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: Theme.Space.xs) {
                SettingsRootHeader(header: header).padding(.bottom, Theme.Space.s)
                ForEach(SettingsCategory.allCases) { c in
                    let state = SettingsRowAccessory.valueChevron(c.summary(model))
                    NavigationLink {
                        SettingsCategoryScreen(category: c) { content(c) }
                    } label: {
                        SettingsRowLabel(symbol: c.symbol, tint: c.tint, title: c.title, accessory: state, reserveDetailSpace: false)
                    }
                    .buttonStyle(ThemeRowButtonStyle(minHeight: Theme.Layout.categoryRowMinHeight, maxWidth: .infinity))
                    .focused($focused, equals: c)
                    .settingsRowAccessibility(title: c.title, detail: nil, accessory: state)
                }
            }
            .frame(width: LookChrome.listWidth, alignment: .leading)
            .padding(.vertical, Theme.Space.m)
            .frame(maxWidth: .infinity)
        }
        .scrollClipDisabled()
        .defaultFocus($focused, selected)
        .onChange(of: focused) { _, c in if let c, c != selected { selected = c } }
        .onExitCommand(perform: leave)
    }
}
