import SwiftUI

/// Light from above on a graphite surface of „Stille Bühne“: a fine edge, brighter at the top.
struct StageEdge<S: InsettableShape>: View {
    let shape: S
    var width: CGFloat = 1
    var top = 0.28
    var bottom = 0.08

    var body: some View {
        shape.strokeBorder(LinearGradient(colors: [.white.opacity(top), .white.opacity(bottom)], startPoint: .top, endPoint: .bottom),
                           lineWidth: width)
            .allowsHitTesting(false)
    }
}

/// Surface behind a control of „Stille Bühne“: graphite with its edge at rest, white in focus, darker while pressed.
/// The shadow belongs to the focused one alone and appears at once (no animated shadow in long rows).
struct StagePlate<S: InsettableShape>: View {
    let shape: S
    let rest: Color
    let focused: Bool
    var pressed = false
    var edge = true
    var edgeWidth: CGFloat = 1
    var edgeTop = 0.28
    var edgeBottom = 0.08
    @Environment(\.theme) private var theme

    private var fill: Color {
        guard focused else { return rest }
        guard pressed else { return .white }
        return theme.still ? Theme.Stage.pressedStill : Theme.Stage.pressed
    }

    var body: some View {
        ZStack {
            if focused { shape.fill(.black).shadow(color: .black.opacity(0.4), radius: 20, y: 10).transition(.identity) }
            shape.fill(fill)
            if edge, !focused { StageEdge(shape: shape, width: edgeWidth, top: edgeTop, bottom: edgeBottom) }
        }
    }
}

extension View {
    /// The light edge on „Stille Bühne“; nothing in „Klassisch“.
    func stageEdge<S: InsettableShape>(_ shape: S) -> some View { modifier(StageEdgeModifier(shape: shape)) }
}

private struct StageEdgeModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.theme) private var theme

    func body(content: Content) -> some View {
        content.overlay { if theme.stage { StageEdge(shape: shape) } }
    }
}
