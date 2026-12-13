// crates/rune/src/runtime/{commit/relayout,window_requests}.rs
import Foundation
#if os(Android)
import Android
#endif
import RuneMotion

/// Host constraints are in window points. Convert them after each zoom
/// change, before a fitted axis is handed to Taffy as max-content.
struct OverlayContentSizing: Equatable {
    var config = OverlaySizingConfig()
    var workArea: Vec2?
    var maxPhysDim: UInt32 = OverlaySizing.defaultMaxPhysDim

    func layoutLimits(zoom: Float, scale: Float) -> OverlaySizingConfig? {
        guard config.mode.fitsAny else { return nil }
        let limits = OverlaySizing.layoutLimits(config: config, workArea: workArea.map { ($0.x, $0.y) },
                                                 scale: scale, maxPhysDim: maxPhysDim)
        return OverlaySizingConfig(mode: config.mode, minSize: limits.0.map { ($0.0 / zoom, $0.1 / zoom) },
                                   maxSize: limits.1.map { ($0.0 / zoom, $0.1 / zoom) })
    }

    static func windowPoints(_ value: Float, zoom: Float, scale: Float) -> Float {
        max(1, ceil((value * zoom) * scale) / scale)
    }
}

extension OverlaySizingConfig {
    func applyRootSizing(_ style: inout LayoutStyle, viewport: Vec2) {
        func fit(_ dimension: Dimension) -> Dimension {
            dimension.resolve(against: nil) == nil ? .auto : dimension
        }
        func limit(_ current: Dimension, _ bound: Float?, min lower: Bool) -> Dimension {
            guard let bound, bound.isFinite, bound > 0 else { return current }
            let value = current.resolve(against: nil) ?? bound
            return .points(lower ? max(value, bound) : min(value, bound))
        }
        if mode.fitsWidth {
            style.width = fit(style.width)
            style.minWidth = limit(style.minWidth, minSize?.0, min: true)
            style.maxWidth = limit(style.maxWidth, maxSize?.0, min: false)
        } else {
            style.width = .points(viewport.x)
        }
        if mode.fitsHeight {
            style.height = fit(style.height)
            style.minHeight = limit(style.minHeight, minSize?.1, min: true)
            style.maxHeight = limit(style.maxHeight, maxSize?.1, min: false)
        } else {
            style.height = .points(viewport.y)
        }
    }
}

extension Runtime {
    var fitWidth: Bool { nativeOverlay && windowEffects.overlaySizing.config.mode.fitsWidth }

    func setOverlaySizing(_ config: OverlaySizingConfig, workArea: Vec2? = nil,
                          maxPhysDim: UInt32 = OverlaySizing.defaultMaxPhysDim) {
        let sizing = OverlayContentSizing(config: config, workArea: workArea, maxPhysDim: maxPhysDim)
        guard sizing != windowEffects.overlaySizing || config.mode.fitsHeight != fitHeight else { return }
        windowEffects.overlaySizing = sizing
        windowEffects.pendingOverlayFit = nil
        fitHeight = config.mode.fitsHeight
        cachedResizeBuild = nil
        needsCommit = true
    }

    var overlayLayoutLimits: OverlaySizingConfig? {
        guard nativeOverlay else { return nil }
        return windowEffects.overlaySizing.layoutLimits(zoom: zoom(), scale: cxSettings.zoomState.windowScale)
    }

    func requestOverlayFit(width: Float, height: Float) {
        let mode = windowEffects.overlaySizing.config.mode
        guard nativeOverlay, mode.fitsAny else { return }
        let host = cxSettings.zoomState
        func points(_ n: Float) -> Float {
            OverlayContentSizing.windowPoints(n, zoom: host.k, scale: host.windowScale)
        }
        let next = Vec2(mode.fitsWidth ? points(width) : host.window.x,
                        mode.fitsHeight ? points(height) : host.window.y)
        windowEffects.pendingOverlayFit = next == host.window ? nil : next
    }

    /// Overlay hosts own placement and consume these requests separately
    /// from ordinary animated window frame changes.
    func takeOverlayFit() -> Vec2? {
        defer { windowEffects.pendingOverlayFit = nil }
        guard let size = windowEffects.pendingOverlayFit, size != windowViewport() else { return nil }
        return size
    }
}
