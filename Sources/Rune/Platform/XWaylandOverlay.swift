// SPDX-License-Identifier: MIT
import RuneMotion

/// XWayland fallbacks start unmapped. A surface opened as a click-through
/// HUD cannot start intercepting the mouse after a later options update.
/// GTK owns the X event source for the life of the surface.
struct XWaylandOverlayInput: Equatable {
    private(set) var shown = false
    private(set) var watching = false
    private(set) var requested: OverlayInput
    private let canWatch: Bool

    init(input: OverlayInput, hasWake: Bool) {
        canWatch = input != .none && hasWake
        requested = canWatch ? input : .none
    }

    var active: OverlayInput { shown ? requested : .none }
    var acceptsRegions: Bool { active == .regions }

    mutating func setInput(_ input: OverlayInput) {
        requested = canWatch ? input : .none
        if shown && requested != .none { watching = true }
    }

    /// Returns whether the owner needs to discard old input, publish the
    /// selected shape and map the window.
    mutating func show() -> Bool {
        guard !shown else { return false }
        shown = true
        watching = requested != .none
        return true
    }

    mutating func hide() {
        shown = false
        watching = false
    }
}

/// GTK reports coordinates in integer-scaled widget units, whereas an
/// XWayland desktop can publish a fractional DPI. A single factor is used
/// for layout, backing size, absolute input and the X Shape rectangles.
struct XWaylandOverlayScale: Equatable {
    let scale: Float
    let pointsPerUnit: Float

    init(gtkScale: Int32, desktop: Float?, fractional120: UInt32 = 0) {
        if fractional120 != 0 {
            // Wayland viewports scale the backing independently. Input and
            // placement already arrive in the compositor's logical units.
            scale = Float(fractional120) / Float(LayerShellSurfaceScale.fractionalDenominator)
            pointsPerUnit = 1
            return
        }
        let gtk = Float(max(1, gtkScale))
        if let desktop, desktop.isFinite, desktop > 0 {
            scale = min(max(desktop, 1), 4)
        } else {
            scale = gtk
        }
        pointsPerUnit = gtk / scale
    }

    func point(_ x: Float, _ y: Float) -> Vec2 {
        Vec2(x * pointsPerUnit, y * pointsPerUnit)
    }

    func size(_ width: Int32, _ height: Int32) -> Vec2 {
        point(Float(width), Float(height))
    }
}

extension XWaylandMonitorSelection {
    /// Output indices belong to a single GDK display. Match the tracked
    /// Wayland output by geometry before using its local sample on X11.
    static func trackedMonitor(_ monitors: [RandrMonitor], outputCount: Int,
                               geometry: SIMD4<Int32>, scale: Int32, xftScale: Float) -> Int? {
        guard geometry.z > 0, geometry.w > 0 else { return nil }
        if outputCount == 1 && monitors.count == 1 { return 0 }
        let x = Double(geometry.x), y = Double(geometry.y)
        let w = Double(geometry.z), h = Double(geometry.w), k = Double(max(1, scale))
        let hint = DisplayHint(physicalBounds: [x, y, x + w * k, y + h * k],
                               logicalBounds: [x, y, x + w, y + h])
        return resolveRequestedMonitor(monitors: monitors, hint: hint, xftScale: xftScale)
    }
}

#if os(Linux)
import CRuneLinux

extension XWaylandMonitorSelection {
    /// GDK and SDL have independent output enumerations. Match the
    /// requested Wayland output against the X11 connection by identity,
    /// connector and geometry before falling back to primary.
    static func fallbackIndex(_ window: OpaquePointer, native: NativeDisplayId,
                              screen: DisplayInfo?, scale: Float) -> Int32? {
        let key: NativeIdentity
        switch native {
        case let .x11Output(output): key = .x11Output(output)
        case let .x11Crtc(crtc): key = .x11Crtc(crtc)
        case let .wayland(name): key = .wayland(name)
        default: return nil
        }
        let hint = screen.map {
            DisplayHint.fromGeometry(native: key, name: $0.name, position: $0.position, size: $0.size, scale: $0.scale)
        } ?? DisplayHint(native: key)
        return resolveRequestedMonitor(monitors: x11Monitors(window), hint: hint, xftScale: scale)
            .flatMap(Int32.init(exactly:))
    }

    /// Prefer the compositor's last logical position when it belongs to
    /// this output. An enter or focus event supplies a monitor with no point.
    @MainActor static func trackedPointer(_ window: OpaquePointer, scale: Float)
        -> (monitor: Int32, point: (Float, Float)?)? {
        let count = max(0, rune_overlay_wayland_monitor_count())
        guard count > 0 else { return nil }
        let display = LinuxLayerShellPlacementState.displayKey
        guard let output = WaylandPointerTrackers.resolveUnderPointerOutput(
            display: display, connected: Array(0..<UInt32(count)), primary: nil)
        else { return nil }
        let point = WaylandPointerTrackers.pointerPosition(display: display, outputId: output)
        if count == 1 && rune_overlay_monitor_count(window) == 1 { return (0, point) }
        var logical = RuneOverlayRect(), outputScale: Int32 = 0
        guard rune_overlay_wayland_monitor(Int32(output), &logical, &outputScale) != 0,
              let monitor = trackedMonitor(x11Monitors(window, geometryOnly: true), outputCount: Int(count),
                  geometry: SIMD4(logical.x, logical.y, logical.width, logical.height),
                  scale: outputScale, xftScale: scale) else { return nil }
        return (Int32(monitor), point)
    }

    private static func x11Monitors(_ window: OpaquePointer, geometryOnly: Bool = false) -> [RandrMonitor] {
        (0..<max(0, rune_overlay_monitor_count(window))).map { index -> RandrMonitor in
            var monitor = RuneOverlayXMonitor()
            let valid = geometryOnly ? rune_overlay_x11_monitor_geometry(window, index, &monitor)
                                     : rune_overlay_x11_monitor(window, index, &monitor)
            guard valid != 0 else { return RandrMonitor(bounds: []) }
            let bounds = [monitor.x, monitor.y, monitor.x + monitor.width, monitor.y + monitor.height]
            if geometryOnly { return RandrMonitor(bounds: bounds) }
            let name = withUnsafeBytes(of: monitor.name) { bytes in
                String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
            }
            return RandrMonitor(
                bounds: bounds,
                primary: monitor.primary != 0, names: name.isEmpty ? [] : [name],
                outputs: monitor.output == 0 ? [] : [monitor.output],
                crtcs: monitor.crtc == 0 ? [] : [monitor.crtc])
        }
    }
}
#endif
