#if os(macOS)
import AppKit

/// A square photograph can extend past the window, but its contrast must
/// fall away before the lyrics and the playback labels.
struct ImmersiveCover: Equatable {
    let frame: CGRect
    let fadesLeft: Bool
    let fadesTop: Bool
    let controlsStart: CGFloat?

    init(layout: ImmersivePlayerLayout, size: CGSize, hasColumn: Bool, controlsHidden: Bool) {
        let side = min(size.height * 1.06, size.width * (hasColumn ? 0.61 : 1.04)).rounded()
        let x = (layout.artwork.midX - side / 2).rounded()
        // Raise the focal point above the transport, retaining the same
        // framing when the controls disappear.
        let y = (size.height / 2 - 0.56 * side).rounded()
        frame = CGRect(x: x, y: y, width: side, height: side)
        fadesLeft = x > 0
        fadesTop = y > 0
        controlsStart = controlsHidden ? nil : (layout.metadata.minY - y) / max(1, side)
    }

    /// Normalized coordinates, top to bottom. Keep the centre sharp and
    /// leave the original moving background in the outer edges.
    func mask(flipped: Bool = false) -> CAGradientLayer {
        let horizontal = CAGradientLayer()
        horizontal.frame = CGRect(origin: .zero, size: frame.size)
        horizontal.startPoint = CGPoint(x: 0, y: 0.5)
        horizontal.endPoint = CGPoint(x: 1, y: 0.5)
        horizontal.locations = [0, 0.07, 0.21, 0.60, 0.76, 0.88, 1]
        let alpha: [CGFloat] = [fadesLeft ? 0 : 1, fadesLeft ? 0.42 : 1, 1, 1, 0.72, 0.19, 0]
        horizontal.colors = alpha.map { NSColor.black.withAlphaComponent($0).cgColor }
        let vertical = CAGradientLayer()
        vertical.frame = horizontal.bounds
        vertical.startPoint = CGPoint(x: 0.5, y: flipped ? 0 : 1)
        vertical.endPoint = CGPoint(x: 0.5, y: flipped ? 1 : 0)
        let end = min(1, max(0.52, controlsStart ?? 1))
        vertical.locations = [0, 0.08, 0.22, 0.64 * end, 0.84 * end, end].map { NSNumber(value: Double($0)) }
        let stops: [CGFloat] = [fadesTop ? 0 : 0.66, fadesTop ? 0.38 : 0.91, 1, 1, 0.65, 0]
        vertical.colors = stops.map { NSColor.black.withAlphaComponent($0).cgColor }
        horizontal.mask = vertical
        return horizontal
    }
}
#endif
