import SwiftUI
import PlayerCore

/// What the fixed place beside the rows says about the focused row.
struct SettingsPaneInfo: Equatable {
    /// One option of „Mein Look“; `raw` = the value offered by the focused row of its list (nil = the current one).
    struct Look: Equatable {
        let key: String
        var raw: String? = nil
        /// The row opens a subpage; the option only stands for its picture.
        var isPage = false
    }

    let title: String
    var detail: String? = nil
    var look: Look? = nil
}

/// One per settings page. The rows write, only `SettingsPaneView` reads, so a focus change redraws no row but the two
/// that change.
@MainActor @Observable final class SettingsPaneModel {
    private(set) var info: SettingsPaneInfo?
    @ObservationIgnored private var owner: UUID?

    func show(_ info: SettingsPaneInfo?, from id: UUID) {
        owner = id
        if self.info != info { self.info = info }
    }

    /// The row lost the focus. The next one has often written already, then nothing changes.
    func leave(_ id: UUID) {
        guard owner == id else { return }
        owner = nil
        info = nil
    }
}

private struct SettingsPaneKey: EnvironmentKey {
    static let defaultValue: SettingsPaneModel? = nil
}

extension EnvironmentValues {
    /// Set by `SettingsPage`: rows then stay one line high and explain themselves in the pane. nil elsewhere
    /// (`settingsSurface` and the confirmation reset it), there a row carries its text itself.
    var settingsPane: SettingsPaneModel? {
        get { self[SettingsPaneKey.self] }
        set { self[SettingsPaneKey.self] = newValue }
    }
}

/// Inside a row label (it needs the button's `isFocused`): tells the pane what the row is about.
struct SettingsPaneWriter: ViewModifier {
    /// nil: the row already says everything itself, the pane keeps to the page.
    let info: SettingsPaneInfo?
    @Environment(\.settingsPane) private var pane
    @Environment(\.isFocused) private var focused
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: focused, initial: true) { old, now in
                if now { pane?.show(info, from: id) } else if old { pane?.leave(id) }
            }
            .onChange(of: info) { _, i in if focused { pane?.show(i, from: id) } }
            .onDisappear { pane?.leave(id) }
    }
}

/// Right of the rows: picture (options of „Mein Look“), name, explanation and the choices. Without a focused row the
/// page's own summary and facts (`title` nil: nothing, they stand on the page). Never focusable; VoiceOver reads the same text as the row's hint.
struct SettingsPaneView: View {
    let pane: SettingsPaneModel
    let title: String?
    let summary: String?
    let facts: [String]
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: theme.space.m) {
            if let info = pane.info {
                let entry = info.look.flatMap { LookOptionCatalog.entry($0.key) }
                if let look = info.look, LookPreview.has(look.key) { LookPreview(profile: preview(look), key: look.key) }
                Text(info.title).textRole(.sectionTitle).lineLimit(3)
                if let d = info.detail, !d.isEmpty { Text(d).textRole(.rowDetail) }
                if let entry, let look = info.look, look.raw == nil, !look.isPage {
                    Text("Auswahl: " + entry.choices.map(\.label).joined(separator: ", ")).textRole(.rowDetail)
                }
            } else if let title {
                Text(title).textRole(.sectionTitle).lineLimit(3)
                if let summary, !summary.isEmpty { Text(summary).textRole(.rowDetail) }
                ForEach(facts.filter { !$0.isEmpty }, id: \.self) { Text($0).textRole(.rowDetail) }
            }
        }
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: Theme.Layout.paneWidth, alignment: .topLeading)
        .padding(.top, theme.space.m)
        .accessibilityHidden(true)
    }

    /// The profile with the offered value set, on a copy: nothing is stored.
    private func preview(_ look: SettingsPaneInfo.Look) -> Profile {
        var p = model.profile
        if let raw = look.raw { p.setLook(look.key, to: raw) }
        return p
    }
}
