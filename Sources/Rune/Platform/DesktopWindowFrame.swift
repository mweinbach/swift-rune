#if os(Linux) || os(Windows)
#if os(Linux)
import CRuneLinux
#else
import CRuneWin32
#endif

/// Windows and Linux apply frame requests immediately. The resulting native
/// resize preserves content motion, while a resize initiated by the user lands it.
@MainActor
final class DesktopWindowFrame {
    private var minimum: (Float, Float)
    private var maximum: (Float, Float)?
    private var move: WindowFrameMove?
    private(set) var aspectRatio: (Float, Float)?
    var anchor: ResizeAnchor = .topLeft

    init(limits: ((Float, Float), (Float, Float)?)) {
        (minimum, maximum) = limits
    }

    func setAspectRatio(_ requested: (Float, Float)?, window: OpaquePointer) {
        aspectRatio = sanitizeAspectRatio(requested)
        #if os(Windows)
        if let (width, height) = aspectRatio {
            rune_win_set_aspect_ratio(window, width, height) { rect, edge, dx, dy, w, h, minW, minH, maxW, maxH in
                Win32AspectRatio.adjustNativeSizingRect(rect, edge, dx, dy, w, h, minW, minH, maxW, maxH)
            }
        } else {
            rune_win_set_aspect_ratio(window, 0, 0, nil)
        }
        #else
        let pair = aspectRatio.flatMap(X11AspectRatio.encode)
        rune_linux_set_aspect_ratio(window, pair?.0 ?? 0, pair?.1 ?? 0)
        #endif
    }

    func setLimits(_ limits: WindowSizeLimits, window: OpaquePointer) {
        (minimum, maximum) = limits.asTuple
        let minWidth = minimum.0 > 0 ? nativeDimension(minimum.0) : 0
        let minHeight = minimum.1 > 0 ? nativeDimension(minimum.1) : 0
        let maxWidth = maximum.map { nativeDimension($0.0) } ?? 0
        let maxHeight = maximum.map { nativeDimension($0.1) } ?? 0
        #if os(Windows)
        rune_win_set_size_limits(window, minWidth, minHeight, maxWidth, maxHeight)
        #else
        rune_linux_set_size_limits(window, minWidth, minHeight, maxWidth, maxHeight)
        #endif
    }

    func drain<State>(_ runtime: Runtime<State>, window: OpaquePointer) {
        // Only macOS exposes a native document proxy and edited badge.
        _ = runtime.takeRepresentedFile()
        _ = runtime.takeDocumentEdited()
        if let anchor = runtime.takeResizeAnchor() { self.anchor = anchor }
        if let changes = runtime.takeWindowSizeLimits() {
            setLimits(WindowSizeLimits(min: changes.min, max: changes.max), window: window)
        }
        if let ratio = runtime.takeWindowAspectRatio() { setAspectRatio(ratio, window: window) }
        if let frame = runtime.takeWindowFrameRequest() { apply(frame, to: window, runtime: runtime) }
    }

    func apply<State>(_ request: WindowFrameRequest, to window: OpaquePointer, runtime: Runtime<State>) {
        guard request.hasFrameChange else { return }
        runtime.cancelFirstFitCentering()
        let size = request.size.map {
            WindowFrame.clampSizeWithAspect($0, min: minimum, max: maximum, aspectRatio: aspectRatio)
        }
        // Read geometry before the native resize, which may synchronously dispatch WM_SIZE.
        let plan = target(for: size, origin: request.origin, center: request.center, of: window)
        let content = size.map { plan?.size ?? $0 }
        let origin = plan?.origin
        if let content { move = .jumped(content) }
        #if os(Windows)
        if content != nil || origin != nil {
            rune_win_place_frame(window, origin == nil ? 0 : 1, origin?.0 ?? 0, origin?.1 ?? 0,
                                 content == nil ? 0 : 1, Double(content?.0 ?? 0), Double(content?.1 ?? 0))
        }
        #else
        if let (w, h) = content { rune_linux_set_size(window, nativeDimension(w), nativeDimension(h)) }
        if let (x, y) = origin { rune_linux_set_position(window, x, y) }
        #endif
        if request.notifies, runtime.onFrameLanded != nil {
            let frame: [Float]
            if let plan {
                frame = [plan.contentOrigin.0, plan.contentOrigin.1, plan.size.0, plan.size.1]
            } else {
                // Wayland leaves top-level positioning to the compositor.
                let viewport = runtime.windowViewport()
                frame = [runtime.windowOrigin.x, runtime.windowOrigin.y, content?.0 ?? viewport.x, content?.1 ?? viewport.y]
            }
            if runtime.pushFrameLanded(FrameLanded(frame: frame, superseded: false)) { runtime.waker.wake() }
        }
    }

    /// A native zoom supersedes the last jump even if its configure
    /// notification has not arrived yet.
    func supersedeFrameMove() { move = nil }

    func setOuterFrame<State>(_ position: (Double, Double), size: (Float, Float),
                              window: OpaquePointer, runtime: Runtime<State>) {
        runtime.cancelFirstFitCentering()
        _ = runtime.takeWindowFrameRequest()
        supersedeFrameMove()
        var width: UInt32 = 0, height: UInt32 = 0
        #if os(Windows)
        var placement = RuneWinPlacement()
        let geometry = rune_win_frame_geometry(window, &placement, &width, &height) != 0
        #else
        var placement = RuneLinuxPlacement()
        let geometry = rune_linux_frame_geometry(window, &placement, &width, &height) != 0
        #endif
        let scale = WindowFrame.sanitizeScale(placement.scale)
        let target = WindowFrame.physicalOuterFrame(position: position, size: size, scale: scale)
        let content = WindowFrame.outerToInnerLogicalSize(
            requestedOuter: size, currentOuter: (width, height), currentInner: (placement.width, placement.height),
            scale: scale, min: minimum, max: maximum
        )
        #if os(Windows)
        guard geometry else { return }
        if placement.maximized != 0 || width != UInt32(target.width) || height != UInt32(target.height) {
            move = .jumped(content)
        }
        rune_win_set_outer_frame(window, target.x, target.y, target.width, target.height)
        // Query the actual client size after a DPI or chrome change. Some
        // window procedures deliver the resize synchronously and consume move.
        if move != nil, rune_win_placement(window, &placement) != 0, placement.width > 0, placement.height > 0 {
            move = .jumped(WindowFrame.physicalOuterSizeToLogical(
                (placement.width, placement.height), scale: placement.scale))
        }
        #else
        move = .jumped(content)
        if geometry && placement.maximized != 0 { rune_linux_toggle_maximized(window) }
        rune_linux_set_size(window, nativeDimension(content.0), nativeDimension(content.1))
        if geometry { rune_linux_set_position(window, target.x, target.y) }
        #endif
    }

    /// Positions a hidden window in its display's work area before first reveal.
    func centerBeforeShow(window: OpaquePointer, requested: WindowSizeSpec? = nil) {
        #if os(Linux)
        guard !rune_linux_is_wayland() else { return }
        if let requested, let monitors = try? DesktopDisplays.connected() {
            var x: Int32 = 0, y: Int32 = 0
            let pointer = rune_linux_desktop_pointer(&x, &y) != 0 ? (x, y) : nil
            if let display = WindowPlacementPolicy.monitor(.underPointer, among: monitors, pointer: pointer) {
                let (origin, size) = display.workArea()
                let point = WindowPlacementPolicy.centeredPhysicalPosition(
                    innerSize: requested,
                    minInnerSize: .logical(Double(minimum.0), Double(minimum.1)),
                    maxInnerSize: maximum.map { .logical(Double($0.0), Double($0.1)) },
                    workOrigin: origin, workSize: size, scale: display.scale)
                rune_linux_set_position(window, point.0, point.1)
                return
            }
        }
        #endif
        guard let origin = target(for: nil, origin: nil, center: true, of: window)?.origin else { return }
        #if os(Windows)
        rune_win_place_frame(window, 1, origin.0, origin.1, 0, 0, 0)
        #else
        rune_linux_set_position(window, origin.0, origin.1)
        #endif
    }

    func resized<State>(_ viewport: Vec2, scale: Float, runtime: Runtime<State>) {
        guard viewport.x > 0, viewport.y > 0 else { return }
        let previous = runtime.cxSettings.zoomState
        guard viewport != previous.window || scale != previous.windowScale else { return }
        if WindowFrameMove.takeJump(&move, viewport: (viewport.x, viewport.y)) {
            runtime.stepViewport(viewport, pixelScale: scale)
        } else {
            runtime.setViewport(viewport, pixelScale: scale)
        }
    }

    func place<State>(on target: DisplayTarget, placement: OverlayPlacement,
                      request: PlaceRequest? = nil, window: OpaquePointer, runtime: Runtime<State>) {
        runtime.cancelFirstFitCentering()
        #if os(Linux)
        // A Wayland compositor owns the top-level origin. Layer-shell
        // overlays have a separate output-local placement path.
        guard !rune_linux_is_wayland() else { return }
        #endif
        guard let monitors = try? DesktopDisplays.connected(), !monitors.isEmpty else { return }
        let pointer: (Int32, Int32)?
        if case let .point(x, y) = request?.pointerSample {
            pointer = (x, y)
        } else if target == .underPointer {
            var x: Int32 = 0, y: Int32 = 0
            #if os(Windows)
            pointer = rune_win_overlay_pointer(&x, &y) != 0 ? (x, y) : nil
            #else
            pointer = rune_linux_desktop_pointer(&x, &y) != 0 ? (x, y) : nil
            #endif
        } else {
            pointer = nil
        }
        let desired = request?.placementSize ?? runtime.windowViewport()
        let clamped = WindowFrame.clampSizeWithAspect(
            (desired.x, desired.y), min: minimum, max: maximum, aspectRatio: aspectRatio)
        guard let display = WindowPlacementPolicy.monitor(target, among: monitors, pointer: pointer),
              let frame = WindowPlacementPolicy.displayFrame(
                placement, size: Vec2(clamped.0, clamped.1), display: display, pointer: pointer)
        else { return }
        let size = WindowFrame.clampSizeWithAspect(frame.size, min: minimum, max: maximum, aspectRatio: aspectRatio)
        move = .jumped(size)
        #if os(Windows)
        rune_win_place_frame(window, 1, frame.origin.0, frame.origin.1, 1, Double(size.0), Double(size.1))
        #else
        rune_linux_set_size(window, nativeDimension(size.0), nativeDimension(size.1))
        rune_linux_set_position(window, frame.origin.0, frame.origin.1)
        #endif
    }

    private struct Plan {
        var origin: (Int32, Int32)?
        var contentOrigin: (Float, Float)
        var size: (Float, Float)
    }

    private func coordinate(_ value: Float) -> Int32 {
        Int32(max(Double(Int32.min), min(Double(Int32.max), Double(value).rounded())))
    }

    private func workArea(_ bounds: [Float]) -> [Float] {
        let x = coordinate(bounds[0] + bounds[2] / 2)
        let y = coordinate(bounds[1] + bounds[3] / 2)
        #if os(Windows)
        var area = RuneWinPopupWorkArea()
        guard rune_win_panel_work_area(x, y, &area) != 0 else { return bounds }
        #else
        var area = RuneLinuxPopupWorkArea()
        guard rune_linux_popup_work_area(x, y, &area) else { return bounds }
        #endif
        guard area.right > area.left, area.bottom > area.top else { return bounds }
        return [Float(area.left), Float(area.top),
                Float(area.right) - Float(area.left), Float(area.bottom) - Float(area.top)]
    }

    private func target(for size: (Float, Float)?, origin: (Float, Float)?, center: Bool,
                        of window: OpaquePointer) -> Plan? {
        var outerWidth: UInt32 = 0, outerHeight: UInt32 = 0
        #if os(Windows)
        var placement = RuneWinPlacement()
        let available = rune_win_frame_geometry(window, &placement, &outerWidth, &outerHeight)
        #else
        var placement = RuneLinuxPlacement()
        let available = rune_linux_frame_geometry(window, &placement, &outerWidth, &outerHeight)
        #endif
        guard available != 0, placement.display_width > 0, placement.display_height > 0 else { return nil }
        let scale = placement.scale > 0 && placement.scale.isFinite ? Float(placement.scale) : 1
        let current = [Float(placement.x), Float(placement.y), Float(outerWidth), Float(outerHeight)]
        let insetX = max(0, Float(placement.content_x) - current[0])
        let insetY = max(0, Float(placement.content_y) - current[1])
        let chrome = (max(0, Float(outerWidth) - Float(placement.width)),
                      max(0, Float(outerHeight) - Float(placement.height)))
        let outer = size.map { ($0.0 * scale + chrome.0, $0.1 * scale + chrome.1) }
        let outerOrigin = center ? nil : origin.map { ($0.0 * scale - insetX, $0.1 * scale - insetY) }
        var visible = workArea([Float(placement.display_x), Float(placement.display_y),
                                Float(placement.display_width), Float(placement.display_height)])
        if let outerOrigin, let screens = try? DesktopDisplays.connected() {
            let areas = screens.map { screen in
                let bounds = [Float(screen.position.0), Float(screen.position.1),
                              Float(screen.size.0), Float(screen.size.1)]
                return (bounds, workArea(bounds))
            }
            let rect = [outerOrigin.0, outerOrigin.1, outer?.0 ?? current[2], outer?.1 ?? current[3]]
            visible = WindowFrame.pickVisibleArea(rect: rect, screens: areas) ?? visible
        }
        let aspect = aspectRatio.map { WindowAspectConstraint(ratio: $0, chrome: chrome) }
        #if os(Windows)
        let target = Win32Placement.snappedTarget(
            current: current, origin: outerOrigin, outer: outer,
            minOuter: (minimum.0 * scale + chrome.0, minimum.1 * scale + chrome.1),
            center: center, visible: visible, anchor: anchor, aspect: aspect
        )
        #else
        let target = WindowFrame.target(
            current: current, origin: outerOrigin, outer: outer,
            minOuter: (minimum.0 * scale + chrome.0, minimum.1 * scale + chrome.1),
            center: center, visible: visible, anchor: anchor, aspect: aspect
        )
        #endif
        let moved = target[0] != current[0] || target[1] != current[1]
        return Plan(
            origin: moved ? (coordinate(target[0]), coordinate(target[1])) : nil,
            contentOrigin: ((target[0] + insetX) / scale, (target[1] + insetY) / scale),
            size: (max(minimum.0, (target[2] - chrome.0) / scale), max(minimum.1, (target[3] - chrome.1) / scale))
        )
    }
}
#endif
