import SwiftUI
import PlayerCore

extension SettingsCategory {
    /// Current state in one line: tiles, list and the pane of the category page show the same text.
    @MainActor func summary(_ model: AppModel) -> String {
        let p = model.profile, d = model.device
        switch self {
        case .profile:
            return SettingsSummary.profile(name: p.name, trakt: model.isConnected("trakt"), simkl: model.isConnected("simkl"))
        case .addons:
            return SettingsSummary.addonsPage(count: p.addons.count, timeoutSeconds: p.addonTimeout)
        case .sources:
            return SettingsSummary.sources(order: p.sources.order, prefetch: p.appearance.prefetchStreams,
                                           instantPlay: p.player.instantPlay)
        case .home:
            return SettingsSummary.home(rows: p.home.rows.count, fusionKit: FusionKitStore.shared.settings.enabled)
        case .appearance:
            return SettingsSummary.look(p)
        case .playback:
            return SettingsSummary.playback(autoplayNext: p.autoplayNext, diskCache: p.diskCache)
        case .audio:
            return SettingsSummary.audio(audioPriority: p.audioPriority, subtitles: p.subtitleMode)
        case .picture:
            return SettingsSummary.picture(soundSystemEARC: d.audioShaping.hasEARCReceiver,
                                           keepsMode: d.displayMode.keepModeBetweenEpisodes,
                                           dolbyVisionForced: d.displayMode.panelPresentsDolbyVision,
                                           alwaysStereo: d.audioShaping.safeStereo)
        case .system:
            let updater = AppUpdater.shared
            var checked: UpdateState?
            if case .checked(let s) = updater.phase { checked = s }
            return SettingsSummary.system(build: updater.current.build, update: .of(checked))
        }
    }
}
