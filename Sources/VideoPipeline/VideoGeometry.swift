import CaptureContracts
import CoreGraphics

struct VideoLayout: Equatable {
    /// Drawable pixels, origin top left. Extends past the drawable for fill and oversized 1:1.
    var destination: CGRect
    /// Visible part of the source, normalized.
    var source: CGRect
    /// Drawable pixels per source pixel.
    var scaleX: Double
    var scaleY: Double

    var isIntegerScale: Bool {
        func whole(_ value: Double) -> Bool { value >= 1 && abs(value - value.rounded()) < 1e-6 }
        return whole(scaleX) && whole(scaleY)
    }
}

enum VideoGeometry {
    static func layout(sourceWidth: Int, sourceHeight: Int, crop: CropInsets, aspect: AspectOverride,
                       scaling: ScalingMode, drawableWidth: Int, drawableHeight: Int) -> VideoLayout? {
        guard sourceWidth > 0, sourceHeight > 0, drawableWidth > 0, drawableHeight > 0 else { return nil }
        let left = min(max(crop.left, 0), sourceWidth - 1)
        let top = min(max(crop.top, 0), sourceHeight - 1)
        let width = Double(max(sourceWidth - left - max(crop.right, 0), 1))
        let height = Double(max(sourceHeight - top - max(crop.bottom, 0), 1))
        let ratio: Double = switch aspect {
        case .source: width / height
        case .ratio16x9: 16.0 / 9
        case .ratio4x3: 4.0 / 3
        case .ratio21x9: 21.0 / 9
        }
        let boundsW = Double(drawableWidth), boundsH = Double(drawableHeight)
        // Picture size at 1:1: source lines are kept, the width follows the aspect.
        let nativeW = aspect == .source ? width : height * ratio

        func fitted() -> (Double, Double) {
            boundsW / boundsH > ratio ? ((boundsH * ratio).rounded(), boundsH) : (boundsW, (boundsW / ratio).rounded())
        }
        let size: (Double, Double)
        switch scaling {
        case .fit:
            size = fitted()
        case .fill:
            size = boundsW / boundsH > ratio ? (boundsW, (boundsW / ratio).rounded()) : ((boundsH * ratio).rounded(), boundsH)
        case .integer:
            let factor = min(boundsW / nativeW, boundsH / height).rounded(.down)
            size = factor >= 1 ? ((nativeW * factor).rounded(), height * factor) : fitted()
        case .oneToOne:
            size = (nativeW.rounded(), height)
        }
        let destination = CGRect(x: ((boundsW - size.0) / 2).rounded(.down), y: ((boundsH - size.1) / 2).rounded(.down),
                                 width: size.0, height: size.1)
        let source = CGRect(x: Double(left) / Double(sourceWidth), y: Double(top) / Double(sourceHeight),
                            width: width / Double(sourceWidth), height: height / Double(sourceHeight))
        return VideoLayout(destination: destination, source: source, scaleX: size.0 / width, scaleY: size.1 / height)
    }
}
