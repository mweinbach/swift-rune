#if !os(WASI)
import Foundation

/// Keeps macOS traffic lights at an app-configured origin across AppKit relayouts
/// and supports RTL right-side mirroring (#836).
public enum RuneTrafficLights {
    /// Pure geometry helper for traffic-light x-origins (`traffic_lights.rs` + #836 RTL).
    public static func computeOrigins(
        x: CGFloat,
        y: CGFloat,
        pitch: CGFloat,
        buttonWidths: [CGFloat],
        parentWidth: CGFloat,
        rtl: Bool
    ) -> [CGPoint] {
        buttonWidths.enumerated().map { idx, width in
            let at = x + CGFloat(idx) * pitch
            let posX = rtl ? (parentWidth - at - width) : at
            return CGPoint(x: posX, y: y)
        }
    }

    /// Pure geometry helper for `titlebar_inset` (`window/mac.rs` + #836 RTL).
    public static func computeTitlebarInset(
        windowWidth: CGFloat,
        zoomFrameInWindow: CGRect,
        fullScreen: Bool,
        fullSizeContent: Bool,
        zoomHidden: Bool,
        rtl: Bool
    ) -> Float {
        if fullScreen || !fullSizeContent || zoomHidden {
            return 0.0
        }
        if rtl {
            return Float(max(0.0, windowWidth - zoomFrameInWindow.origin.x))
        }
        return Float(max(0.0, zoomFrameInWindow.origin.x + zoomFrameInWindow.size.width))
    }
}
#endif
