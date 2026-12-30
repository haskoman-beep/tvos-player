import SwiftUI
import UIKit
import PlayerCore

/// Menu bar of „Stille Bühne“: the system bar stays (its focus, its way back, `TabBarGuard`), only its colours change:
/// graphite plate, a white capsule with dark text in focus, a quiet light field on the open tab. „Klassisch“ never
/// touches the bar; after a change of the look it gets back what it had.
struct StageTabBar: ViewModifier {
    @Environment(\.theme) private var theme
    @State private var original: UITabBarAppearance?

    private var on: Bool { theme.stage && theme.chrome.navigation == .oben }

    func body(content: Content) -> some View {
        content.task(id: on) {
            guard on || original != nil else { return }
            // The bar exists a moment after the tab view; `styled` in RootView also builds a new one with the navigation.
            for _ in 0..<20 {
                if let bar = HomeTopEdgeWatch.tabBarController()?.tabBar { apply(bar); return }
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
            }
            RemoteLog.info("nav", "Menüleiste nicht gefunden, bleibt im Systemlook")
        }
    }

    private func apply(_ bar: UITabBar) {
        guard on else {
            if let original { bar.standardAppearance = original; bar.scrollEdgeAppearance = nil }
            original = nil
            return
        }
        if original == nil { original = bar.standardAppearance }
        let look = UITabBarAppearance(barAppearance: bar.standardAppearance)
        look.configureWithTransparentBackground()
        look.backgroundColor = UIColor(theme.plate(.bar))
        // No own `selectionIndicatorTintColor`: tvOS uses it for the focused tab too, which must stay white.
        look.selectionIndicatorTintColor = nil
        for item in [look.stackedLayoutAppearance, look.inlineLayoutAppearance, look.compactInlineLayoutAppearance] {
            for state in [item.normal, item.selected] {
                state.iconColor = .white
                state.titleTextAttributes = [.foregroundColor: UIColor.white]
            }
            item.focused.iconColor = UIColor(Theme.Stage.ink)
            item.focused.titleTextAttributes = [.foregroundColor: UIColor(Theme.Stage.ink)]
        }
        bar.standardAppearance = look
        bar.scrollEdgeAppearance = look
    }
}
