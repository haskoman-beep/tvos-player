import SwiftUI
import UIKit

/// Loading states of „Stille Bühne“. The motion runs in the render server (Core Animation), so it costs the main thread
/// nothing and goes on smoothly while a player or a page is being built.

/// Graphite surface of a loading card. All of them breathe in step: the phase comes from the clock, not from when the
/// card appeared. `still`: no breathing.
struct StageBreath: UIViewRepresentable {
    let still: Bool

    func makeUIView(context: Context) -> StageBreathView { StageBreathView() }
    func updateUIView(_ v: StageBreathView, context: Context) { v.breathes = !still }
}

final class StageBreathView: UIView {
    private let plate = CALayer()
    private static let half = 0.9
    var breathes = false { didSet { if breathes != oldValue { update() } } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        plate.backgroundColor = UIColor(Theme.Stage.skeleton).cgColor
        plate.opacity = 0.72
        layer.addSublayer(plate)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        plate.frame = bounds
        CATransaction.commit()
    }

    override func didMoveToWindow() { super.didMoveToWindow(); update() }

    private func update() {
        plate.removeAnimation(forKey: "breath")
        guard breathes, window != nil else { return }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = 0.56; a.toValue = 0.86
        a.duration = Self.half
        a.autoreverses = true
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.isRemovedOnCompletion = false
        let now = plate.convertTime(CACurrentMediaTime(), from: nil)
        a.beginTime = (now / (2 * Self.half)).rounded(.down) * 2 * Self.half
        plate.add(a, forKey: "breath")
    }
}

/// Thin white bar without a known share: a piece of it runs along the track.
struct StageRunningBar: UIViewRepresentable {
    func makeUIView(context: Context) -> StageRunningBarView { StageRunningBarView() }
    func updateUIView(_ v: StageRunningBarView, context: Context) {}
}

final class StageRunningBarView: UIView {
    private let piece = CALayer()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        clipsToBounds = true
        backgroundColor = UIColor(white: 1, alpha: 0.16)
        piece.backgroundColor = UIColor.white.cgColor
        layer.addSublayer(piece)
    }
    required init?(coder: NSCoder) { nil }

    override func layoutSubviews() { super.layoutSubviews(); run() }
    override func didMoveToWindow() { super.didMoveToWindow(); run() }

    private func run() {
        layer.cornerRadius = bounds.height / 2
        piece.removeAnimation(forKey: "run")
        let w = bounds.width * 0.34
        CATransaction.begin(); CATransaction.setDisableActions(true)
        piece.frame = CGRect(x: -w, y: 0, width: w, height: bounds.height)
        piece.cornerRadius = bounds.height / 2
        CATransaction.commit()
        guard window != nil, w > 0 else { return }
        let a = CABasicAnimation(keyPath: "position.x")
        a.fromValue = -w / 2; a.toValue = bounds.width + w / 2
        a.duration = 1.3
        a.repeatCount = .infinity
        a.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        a.isRemovedOnCompletion = false
        piece.add(a, forKey: "run")
    }
}

/// Card of the player while it starts or buffers: the step, its share and a white bar.
struct StageLoadingCard: View {
    /// nil: only the bar (buffering).
    let text: String?
    let percent: Int?
    @Environment(\.theme) private var theme

    static let bar = CGSize(width: 340, height: 5)

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        VStack(spacing: 20) {
            // Without motion the bar cannot run, so words say it.
            if let line = text ?? (theme.still ? "Wird geladen …" : nil) {
                Text(percent.map { "\(line) · \($0) %" } ?? line)
                    .font(theme.type.stage(29, .semibold)).monospacedDigit().foregroundStyle(.white)
                    .multilineTextAlignment(.center)
            }
            if let percent {
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.16))
                    Capsule().fill(.white).frame(width: Self.bar.width * CGFloat(min(100, max(0, percent))) / 100)
                }
                .clipShape(Capsule())
                .frame(width: Self.bar.width, height: Self.bar.height)
            } else if !theme.still {
                StageRunningBar().frame(width: Self.bar.width, height: Self.bar.height)
            }
        }
        .padding(.horizontal, 40).padding(.vertical, text == nil ? 26 : 30)
        .background(theme.plate(.overlay), in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.20), lineWidth: 1) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text ?? "Wird geladen")
        .accessibilityValue(percent.map { "\($0) %" } ?? "")
    }
}

/// Three rows in the shape of sources while the list is still loading.
struct StageSourceSkeleton: View {
    static let height: CGFloat = 150
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: theme.space.m) {
            ForEach(Array([0.85, 0.65, 0.50].enumerated()), id: \.offset) { i, opacity in
                row(i).opacity(opacity)
            }
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }

    private func row(_ i: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Stage.radius, style: .continuous)
        return HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 18) { pill(260 - CGFloat(i) * 30, 26); pill(150, 18) }
                .frame(width: 300, alignment: .leading)
            VStack(alignment: .leading, spacing: 18) { pill(420 + CGFloat(i) * 60, 20); pill(720 - CGFloat(i) * 80, 18) }
            Spacer(minLength: 0)
            pill(110, 26)
        }
        .padding(.horizontal, theme.space.m).padding(.vertical, 26)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: Self.height, alignment: .top)
        .background(Theme.Stage.skeleton, in: shape)
        .overlay { shape.strokeBorder(.white.opacity(0.14), lineWidth: 1) }
    }

    private func pill(_ w: CGFloat, _ h: CGFloat) -> some View {
        Capsule().fill(.white.opacity(0.16)).frame(width: w, height: h)
    }
}
