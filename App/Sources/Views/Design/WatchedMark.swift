import SwiftUI

/// Task 5.1 (D-23): "gesehen" mark at the top trailing corner of a card (black check on a white circle).
/// VoiceOver reads it through the card's value (`CardLayout.accessibilityValue`), so the mark itself is hidden.
struct WatchedMark: View {
    @Environment(\.theme) private var theme

    var body: some View {
        if theme.stage { stage } else { classic }
    }

    /// Dark disc, white ring, white tick: as sharp on a white poster as on a black one.
    private var stage: some View {
        Image(systemName: "checkmark").font(.system(size: 20, weight: .bold)).foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(theme.plate(.mark), in: Circle())
            .overlay { Circle().strokeBorder(.white, lineWidth: 2) }
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var classic: some View {
        Image(systemName: "checkmark.circle.fill").font(.title3)
            .symbolRenderingMode(.palette).foregroundStyle(Color.black, Color.white)
            .shadow(radius: 4).padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
