import SwiftUI

/// Task 5.1 (D-23): progress bar at the bottom of a card (continue watching): white on white 30 %, 6 pt, inset 10.
/// One view instead of the inline capsules of `CardStateOverlay`.
struct ThemeProgressBar: View {
    /// 0…1; values outside are clamped.
    let fraction: Double
    @Environment(\.theme) private var theme

    var body: some View {
        if theme.stage { stage } else { classic }
    }

    private var stage: some View {
        StageBar(fraction: fraction)
            .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 34)
            .background { LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .top, endPoint: .bottom) }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
    }

    private var classic: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3))
                Capsule().fill(Color.white).frame(width: g.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .frame(maxHeight: .infinity, alignment: .bottom)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
