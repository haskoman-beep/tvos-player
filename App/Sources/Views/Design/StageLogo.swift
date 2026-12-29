import SwiftUI
import PlayerCore

/// Title logo of the stage: fitted into `field` after its transparent border is cut off, so every logo starts at the
/// same line and has the size it looks like. A logo that arrives fades in; one that is cached stands at once.
struct StageLogo: View {
    let url: String
    let field: CGSize
    var onFailure: (String) -> Void = { _ in }
    @Environment(\.theme) private var theme
    @State private var shown: (url: String, image: UIImage)?

    init(url: String, field: CGSize, onFailure: @escaping (String) -> Void = { _ in }) {
        self.url = url
        self.field = field
        self.onFailure = onFailure
        _shown = State(initialValue: TrimmedLogos.cached(url).map { (url, $0) })
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            if let shown, shown.url == url {
                Image(uiImage: shown.image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: field.width, maxHeight: field.height, alignment: .bottomLeading)
                    .id(url)
                    .transition(.opacity)
            }
        }
        .frame(width: field.width, height: field.height, alignment: .bottomLeading)
        .task(id: url) {
            if shown?.url == url { return }
            let image = await TrimmedLogos.image(url)
            guard !Task.isCancelled else { return }
            guard let image else { return onFailure(url) }
            withAnimation(theme.motion.gated(.easeOut(duration: 0.2))) { shown = (url, image) }
        }
    }
}

@MainActor enum TrimmedLogos {
    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>()
        c.countLimit = 24
        return c
    }()

    static func cached(_ url: String) -> UIImage? { cache.object(forKey: url as NSString) }

    static func image(_ url: String) async -> UIImage? {
        if let c = cached(url) { return c }
        guard let u = URL(string: url),
              let full = await ImagePipeline.shared.image(u, target: ImageTarget(width: 1280, height: 512, fit: true)) else { return nil }
        let cut = await Task.detached(priority: .userInitiated) { trimmed(full) }.value
        cache.setObject(cut, forKey: url as NSString)
        return cut
    }

    /// The picture without its transparent border; unchanged when it has none or cannot be read.
    nonisolated static func trimmed(_ image: UIImage) -> UIImage {
        guard let source = image.cgImage else { return image }
        // A small copy is enough to find the border.
        let w = min(source.width, 320)
        let h = max(1, source.height * w / max(1, source.width))
        var alpha = [UInt8](repeating: 0, count: w * h)
        let drawn = alpha.withUnsafeMutableBytes { raw -> Bool in
            guard let c = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                    space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
            else { return false }
            c.draw(source, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn, let box = AlphaBounds.of(alpha, width: w, height: h, threshold: 24) else { return image }
        let sx = CGFloat(source.width) / CGFloat(w), sy = CGFloat(source.height) / CGFloat(h)
        let rect = CGRect(x: CGFloat(box.minX) * sx, y: CGFloat(box.minY) * sy,
                          width: CGFloat(box.maxX - box.minX + 1) * sx, height: CGFloat(box.maxY - box.minY + 1) * sy).integral
        guard let cut = source.cropping(to: rect) else { return image }
        return UIImage(cgImage: cut, scale: image.scale, orientation: image.imageOrientation)
    }
}
