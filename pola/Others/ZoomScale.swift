import CoreGraphics
import Foundation

/// Maps zoom factors to positions along the zoom chips, so a drag follows the finger from stop to
/// stop. Zoom is spaced logarithmically: each point of travel changes the framing by the same ratio.
nonisolated struct ZoomScale: Equatable {
    /// Zoom factors of the chips, ascending.
    let stops: [CGFloat]

    /// 0 at the first chip, 1 at the second and so on. Past the last chip each doubling is one chip.
    func position(of factor: CGFloat) -> CGFloat {
        guard let first = stops.first, let last = stops.last, factor > first else { return 0 }
        guard factor < last, let upper = stops.firstIndex(where: { $0 > factor }), upper > 0 else {
            return CGFloat(stops.count - 1) + log2(factor / last)
        }
        let lower = stops[upper - 1]
        return CGFloat(upper - 1) + log2(factor / lower) / log2(stops[upper] / lower)
    }

    func factor(at position: CGFloat) -> CGFloat {
        guard let first = stops.first, let last = stops.last, position > 0 else { return stops.first ?? 1 }
        let lower = Int(position.rounded(.down))
        guard lower < stops.count - 1 else {
            return last * pow(2, position - CGFloat(stops.count - 1))
        }
        guard lower >= 0 else { return first }
        return stops[lower] * pow(stops[lower + 1] / stops[lower], position - CGFloat(lower))
    }
}
