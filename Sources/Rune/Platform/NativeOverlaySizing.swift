// SPDX-License-Identifier: MIT
import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// Immutable geometry for one native overlay placement. A compositor's
/// stretched dimension belongs to the output, so it never replaces the
/// client dimension an app will get back when it turns spanning off.
struct NativeOverlaySizing: Equatable {
    var config: OverlaySizingConfig
    var target: OverlayPlacement?
    var stretched: CompositorSizedAxes
    var workArea: Vec2
    var scale: Float
    var wholePoints: Bool
    var maxPhysDim: UInt32

    init(options: OverlayOptions, workArea: Vec2, scale: Float,
         stretched: CompositorSizedAxes = .none, wholePoints: Bool = false,
         maxPhysDim: UInt32 = OverlaySizing.defaultMaxPhysDim) {
        target = options.legacyPlacement
        self.workArea = workArea
        self.stretched = target == .fullDisplay ? .both : stretched
        self.wholePoints = wholePoints
        self.scale = scale.isFinite && scale > 0 ? scale : 1
        self.maxPhysDim = max(1, maxPhysDim)
        config = options.sizingConfig
        config.mode = config.mode.withoutCompositorAxes(self.stretched)
    }

    func base(_ at: OverlayGeometry.Placement, options: OverlayOptions, liveSize: Vec2?) -> Vec2 {
        if case let .rect(rect) = target {
            return Vec2(max(1, rect.width), max(1, rect.height))
        }
        let size = WaylandLayerSizing.stretchedBaseSize(
            stretched: stretched, canvasSize: (at.size.x, at.size.y),
            liveSize: liveSize.map { ($0.x, $0.y) }, area: (workArea.x, workArea.y),
            insets: WaylandLayerSizing.spanInsetsForPlacement(
                at: at, placement: target, spanInsets: options.waylandLayer.spanInsets))
        return Vec2(size.0, size.1)
    }

    func resolved(base: Vec2, measured: Vec2) -> Vec2 {
        let fitted = OverlaySizing.resolveContentSize(
            config: config, placement: target, fixedSize: (base.x, base.y),
            measured: (measured.x, measured.y), workArea: (workArea.x, workArea.y),
            scale: scale, maxPhysDim: maxPhysDim)
        let value = Vec2(fitted.0, fitted.1)
        guard wholePoints else { return value }
        // GtkWindow accepts integer logical points even on a HiDPI monitor.
        return Vec2(config.mode.fitsWidth ? ceil(value.x) : value.x,
                    config.mode.fitsHeight ? ceil(value.y) : value.y)
    }

    func clientSize(current: Vec2, fitted: Vec2) -> Vec2 {
        Vec2(stretched.width ? current.x : fitted.x,
             stretched.height ? current.y : fitted.y)
    }

    func fittedTarget(size: Vec2) -> OverlayPlacement? {
        guard case let .rect(rect) = target, config.mode.fitsAny else { return target }
        return .rect(.fromXYWH(rect.left, rect.top, config.mode.fitsWidth ? size.x : rect.width,
                               config.mode.fitsHeight ? size.y : rect.height))
    }
}
