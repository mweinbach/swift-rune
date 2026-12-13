#if os(macOS) || os(iOS)
import CoreGraphics
import QuartzCore

extension NativeViewMask {
    @MainActor
    func install(on layer: CALayer) {
        if case .none = plan {
            layer.mask = nil
            return
        }
        let path = CGMutablePath()
        func add(_ r: Rect, _ radii: Rect = .zero) {
            let left = CGFloat(r.x), top = CGFloat(r.y), right = CGFloat(r.x + r.z), bottom = CGFloat(r.y + r.w)
            if radii == .zero {
                path.addRect(CGRect(x: left, y: top, width: CGFloat(r.z), height: CGFloat(r.w)))
                return
            }
            path.move(to: CGPoint(x: left + CGFloat(radii.x), y: top))
            for (x, y, nextX, nextY, radius) in [
                (right, top, right, bottom, radii.y), (right, bottom, left, bottom, radii.z),
                (left, bottom, left, top, radii.w), (left, top, right, top, radii.x)
            ] {
                let corner = CGPoint(x: x, y: y)
                if radius > 0 {
                    path.addArc(tangent1End: corner, tangent2End: CGPoint(x: nextX, y: nextY), radius: CGFloat(radius))
                } else {
                    path.addLine(to: corner)
                }
            }
            path.closeSubpath()
        }
        switch plan {
        case .none, .fullyOccluded: break
        case .evenOdd:
            path.addRect(layer.bounds)
            for cutout in cutouts { add(cutout.rect, cutout.radii) }
        case .visible(let parts):
            for part in parts { add(part) }
        }
        let shape = CAShapeLayer()
        #if os(macOS)
        shape.isGeometryFlipped = !layer.contentsAreFlipped()
        #endif
        shape.frame = layer.bounds
        shape.contentsScale = layer.contentsScale
        shape.fillRule = plan == .evenOdd ? .evenOdd : .nonZero
        shape.path = path
        layer.mask = shape
    }
}
#endif
