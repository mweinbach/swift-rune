#if !os(WASI)
import Foundation

enum MacWindowGeometry {
    /// AppKit coordinates grow upwards. The first addressable row belongs
    /// to the display below the pointer when the pointer sits on a seam.
    static func contains(_ frame: CGRect, point: CGPoint) -> Bool {
        point.x >= frame.minX && point.x < frame.maxX &&
            point.y > frame.minY && point.y <= frame.maxY
    }

    static func displayScale(
        for frame: CGRect, fallback: CGFloat,
        screens: [(frame: CGRect, scale: CGFloat)]
    ) -> CGFloat {
        func bounds(_ rect: CGRect) -> [Double] {
            [Double(rect.minX), Double(rect.minY), Double(rect.width), Double(rect.height)]
        }
        let selected = OverlayGeometry.scaleUnder(
            frame: bounds(frame), displays: screens.map { (bounds($0.frame), Double($0.scale)) }
        )
        guard let selected, selected.isFinite, selected > 0 else { return fallback }
        return CGFloat(selected)
    }

    static func physical(_ points: CGFloat, scale: CGFloat) -> Int32 {
        let value = (points * scale).rounded()
        if value.isNaN { return 0 }
        if value >= CGFloat(Int32.max) { return Int32.max }
        if value <= CGFloat(Int32.min) { return Int32.min }
        return Int32(value)
    }
}
#endif
