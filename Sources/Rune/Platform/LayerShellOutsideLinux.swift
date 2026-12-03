#if os(Linux)
import CRuneLinux
import Foundation

/// gtk-layer-shell catcher wire for `LayerShellOutsideCatcher` (`platform/layer_shell/outside.rs`,
/// `1c21eea40`). `createCatcher`'s `output` is the GDK monitor index.
struct LinuxOutsideWire: LayerShellOutsideWire {
    let window: OpaquePointer

    mutating func createCatcher(output: UInt32, namespace: String) -> Bool {
        rune_overlay_outside_create(window, namespace, Int32(clamping: output)) != 0
    }

    mutating func mapCatcher(width: UInt32, height: UInt32, inputRects: [LayerShellOutside.IRect]) -> Bool {
        let rects = Self.cRects(inputRects)
        return rects.withUnsafeBufferPointer {
            rune_overlay_outside_map(window, $0.baseAddress, Int32(clamping: $0.count)) != 0
        }
    }

    mutating func updateCatcherRegion(_ inputRects: [LayerShellOutside.IRect]) {
        _ = mapCatcher(width: 0, height: 0, inputRects: inputRects)
    }

    mutating func destroyCatcher() {
        rune_overlay_outside_destroy(window)
    }

    static func cRects(_ rects: [LayerShellOutside.IRect]) -> [RuneOverlayRect] {
        rects.compactMap { r in
            r.count >= 4 ? RuneOverlayRect(x: r[0], y: r[1], width: r[2], height: r[3]) : nil
        }
    }
}

/// Linux overlay host glue for layer-shell placement, pointer tracking and the outside catcher.
@MainActor final class LinuxLayerShellPlacementState {
    /// The single GTK display's tracker key.
    static let displayKey: UInt = 0

    var catcher = LayerShellOutsideCatcher()

    init() {}
    /// Output-local origin of the overlay's layer surface, when derivable.
    var layerOrigin: Vec2?
    var monitorIndex: Int32 = -1
    private var reconciling = false
    private var pendingConfigure: (UInt32, UInt32)?
    private var pendingClosed = false

    /// `DisplayTarget.underPointer` on Wayland: tracked pointer output → focused output, else the
    /// C side falls back to the primary monitor (`resolve_under_pointer_output`).
    static func underPointerIndex(window: OpaquePointer) -> Int32? {
        let count = max(0, Int(rune_overlay_monitor_count(window)))
        let outputs = (0..<count).map { UInt32($0) }
        return WaylandPointerTrackers.resolveUnderPointerOutput(display: displayKey, connected: outputs, primary: nil)
            .map { Int32(clamping: $0) }
    }

    /// Pointer in monitor-local logical points for `.atPointer`.
    func pointer(window: OpaquePointer, layerBackend: Bool) -> (Float, Float)? {
        if layerBackend {
            return WaylandPointerTrackers.pointerPosition(
                display: Self.displayKey, outputId: monitorIndex >= 0 ? UInt32(monitorIndex) : nil)
        }
        var x = 0.0, y = 0.0
        return rune_overlay_pointer_local(window, &x, &y) != 0 ? (Float(x), Float(y)) : nil
    }

    /// Records pointer/touch motion on the overlay's layer surface (`note_window_motion`).
    func notePointer(_ point: Vec2) {
        guard monitorIndex >= 0 else { return }
        let output = UInt32(monitorIndex)
        if let origin = layerOrigin {
            WaylandPointerTrackers.recordPointerMotion(display: Self.displayKey, outputId: output,
                                                       position: (origin.x + point.x, origin.y + point.y))
        } else {
            WaylandPointerTrackers.recordPointerEnter(display: Self.displayKey, outputId: output)
        }
    }

    func reconcile(window: OpaquePointer, options: OverlayOptions, shown: Bool, closing: Bool) {
        catcher.namespace = options.outsideNamespace
        if catcher.desired != options.outsideArea { catcher.setOutside(options.outsideArea) }
        var wire = LinuxOutsideWire(window: window)
        reconciling = true
        catcher.reconcile(
            overlayReady: shown,
            closing: closing,
            output: monitorIndex >= 0 ? UInt32(monitorIndex) : nil,
            protocolsAvailable: rune_overlay_supports_outside(window) != 0,
            wire: &wire
        )
        reconciling = false
        drain(window: window)
    }

    private func drain(window: OpaquePointer) {
        var wire = LinuxOutsideWire(window: window)
        if pendingClosed {
            pendingClosed = false
            catcher.catcherClosed(wire: &wire)
        }
        if let size = pendingConfigure {
            pendingConfigure = nil
            catcher.configured(width: size.0, height: size.1, wire: &wire)
        }
    }

    /// Handles a catcher event; returns caught outside presses to deliver.
    func receive(_ event: RuneOverlayEvent, window: OpaquePointer) -> [PointerButton] {
        // Catcher configure/close may arrive re-entrantly from GTK while a reconcile mutates
        // `catcher`; queue them like upstream `pending_events`.
        if reconciling, event.kind != RuneOverlayOutsideConfigure, event.kind != RuneOverlayOutsideClosed { return [] }
        switch event.kind {
        case RuneOverlayOutsideConfigure:
            pendingConfigure = (UInt32(clamping: event.width), UInt32(clamping: event.height))
            if !reconciling { drain(window: window) }
            return []
        case RuneOverlayOutsideClosed:
            pendingClosed = true
            if !reconciling { drain(window: window) }
            return []
        case RuneOverlayOutsideMotion:
            let (x, y) = (Float(event.x), Float(event.y))
            if monitorIndex >= 0 {
                WaylandPointerTrackers.recordPointerMotion(display: Self.displayKey, outputId: UInt32(monitorIndex), position: (x, y))
            }
            return catcher.stepGesture(event.active != 0 ? .pointerEnter(x: x, y: y) : .pointerMotion(x: x, y: y))
        case RuneOverlayOutsideLeave:
            return catcher.stepGesture(.pointerLeave)
        case RuneOverlayOutsideButton:
            let button: PointerButton
            switch event.code {
            case 1: button = .primary
            case 2: button = .middle
            case 3: button = .secondary
            case 8: button = .back
            case 9: button = .forward
            default: return []
            }
            return catcher.stepGesture(.pointerButton(button, pressed: event.active != 0))
        case RuneOverlayOutsideTouch:
            let id = Int32(event.code), x = Float(event.x), y = Float(event.y)
            switch event.active {
            case 1: return catcher.stepGesture(.touchDown(id: id, x: x, y: y))
            case 2: return catcher.stepGesture(.touchMotion(id: id, x: x, y: y))
            case 0: return catcher.stepGesture(.touchUp(id: id))
            default: return catcher.stepGesture(.touchCancel)
            }
        default:
            return []
        }
    }
}
#endif
