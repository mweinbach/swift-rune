#if os(Linux)
import CRuneLinux
import Foundation

/// gtk-layer-shell catcher wire for `LayerShellOutsideCatcher` (`platform/layer_shell/outside.rs`,
/// `1c21eea40`). `createCatcher`'s `output` is the GDK monitor index.
struct LinuxOutsideWire: LayerShellOutsideWire {
    let window: OpaquePointer
    let output: Int32
    let layer: WaylandLayer
    let zone: Int32

    mutating func createCatcher(output: UInt32, namespace: String) -> Bool {
        rune_overlay_outside_create_output(window, namespace, Int32(clamping: output), layer.rawValue, zone) != 0
    }

    mutating func mapCatcher(width: UInt32, height: UInt32, inputRects: [LayerShellOutside.IRect]) -> Bool {
        let rects = Self.cRects(inputRects)
        return rects.withUnsafeBufferPointer {
            rune_overlay_outside_map_output(window, output, $0.baseAddress, Int32(clamping: $0.count)) != 0
        }
    }

    mutating func updateCatcherRegion(_ inputRects: [LayerShellOutside.IRect]) {
        _ = mapCatcher(width: 0, height: 0, inputRects: inputRects)
    }

    mutating func destroyCatcher() {
        rune_overlay_outside_destroy_output(window, output)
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

    private var catchers: [UInt32: LayerShellOutsideCatcher] = [:]
    private var closedOutputs = Set<UInt32>()
    private var frameLayout = OverlayFrameLayout()
    private var overlayZone: Int32 = 0
    private var catcherLayer = WaylandLayer.overlay
    private var warned = false

    init() {}
    /// Output-local origin of the overlay's layer surface, when derivable.
    var layerOrigin: Vec2?
    var monitorIndex: Int32 = -1 {
        didSet {
            if oldValue != monitorIndex { clearConfigure() }
        }
    }

    func clearConfigure() {
        frameLayout.recordConfigure(width: 0, height: 0)
    }

    /// Keep only axes already controlled by the compositor. Switching a
    /// horizontal bar to a vertical dock starts with the new output span.
    var configuredSpan: Vec2? {
        let size = frameLayout.configuredSize
        let requested = frameLayout.requestedSize
        let live = Vec2(requested.x == 0 ? Float(size.x) : 0,
                        requested.y == 0 ? Float(size.y) : 0)
        return live == .zero ? nil : live
    }
    private var reconciling = false
    private var pending: [RuneOverlayEvent] = []

    func reset() {
        catchers.removeAll()
        closedOutputs.removeAll()
        frameLayout = OverlayFrameLayout()
        monitorIndex = -1
        overlayZone = 0
        pending.removeAll()
        warned = false
    }

    func recordPlace(_ geometry: LayerShellPlacement.Geometry) {
        layerOrigin = geometry.origin
        overlayZone = geometry.exclusiveZone
        frameLayout.recordPlace(geometry)
    }

    func recordConfigure(_ width: Int32, _ height: Int32) -> Bool {
        let before = frameLayout.effectiveSize
        frameLayout.recordConfigure(width: UInt32(clamping: width), height: UInt32(clamping: height))
        return frameLayout.effectiveSize != before
    }

    private func wire(_ window: OpaquePointer, _ output: UInt32) -> LinuxOutsideWire {
        LinuxOutsideWire(window: window, output: Int32(clamping: output), layer: catcherLayer,
                         zone: LayerShellOutside.catcherExclusiveZone(overlayZone))
    }

    /// `DisplayTarget.underPointer` on Wayland: tracked pointer output → focused output, else the
    /// C side falls back to the primary monitor (`resolve_under_pointer_output`).
    static func underPointerIndex(window: OpaquePointer) -> Int32? {
        let count = max(0, Int(rune_overlay_monitor_count(window)))
        let outputs = (0..<count).map { UInt32($0) }
        return WaylandPointerTrackers.resolveUnderPointerOutput(display: displayKey, connected: outputs, primary: nil)
            .map { Int32(clamping: $0) }
    }

    /// The global X11 sample can be projected outside the chosen output.
    /// Wayland only provides a sample for the actual target output.
    func pointer(window: OpaquePointer, layerBackend: Bool, projectOutside: Bool = false) -> (Float, Float)? {
        if layerBackend {
            return WaylandPointerTrackers.pointerPosition(
                display: Self.displayKey, outputId: monitorIndex >= 0 ? UInt32(monitorIndex) : nil)
        }
        var x = 0.0, y = 0.0
        let known = projectOutside ? rune_overlay_pointer_projected(window, &x, &y)
                                   : rune_overlay_pointer_local(window, &x, &y)
        return known != 0 ? (Float(x), Float(y)) : nil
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
        guard !reconciling else { return }
        let enabled = shown && !closing && options.outsideNamespace != nil && options.outsideArea != nil
        if !enabled && catchers.isEmpty { closedOutputs.removeAll(); return }
        reconciling = true
        defer { drain(window: window); reconciling = false }
        let own = monitorIndex >= 0 ? UInt32(monitorIndex) : nil
        let count = options.outsideAllOutputs ? max(0, rune_overlay_monitor_count(window)) : 0
        let targets = enabled ? LayerShellOutside.targetOutputs(allOutputs: options.outsideAllOutputs,
            overlayOutput: own, connectedOutputs: (0..<count).map { UInt32($0) }) : []
        closedOutputs.formIntersection(targets)
        let supported = rune_overlay_supports_outside(window) != 0
        catcherLayer = LayerShellOutside.catcherLayer(options.waylandLayer.layer, override: options.outsideLayer)
        let context = CatcherHoleContext(frame: options.outsideHoleFrame, layout: frameLayout,
                                         overlayExclusiveZone: overlayZone, overlayOutput: own)
        #if DEBUG
        if context.takeReserveWarning(&warned, holes: options.outsideArea?.holes ?? []) {
            RuneStandardIO.error("Rune ignored overlay-local outside holes because the overlay reserves space. Edge bands still apply.\n")
        }
        #endif
        for id in Array(catchers.keys) where !targets.contains(id) || closedOutputs.contains(id) {
            var client = wire(window, id)
            if var current = catchers.removeValue(forKey: id) {
                current.end(wire: &client)
            }
        }
        for id in targets where !closedOutputs.contains(id) {
            var client = wire(window, id)
            var catcher = catchers[id] ?? LayerShellOutsideCatcher(namespace: options.outsideNamespace)
            catcher.holeContext = context
            if catcher.desired != options.outsideArea { catcher.setOutside(options.outsideArea) }
            if catcher.lifecycle.hasSurface {
                rune_overlay_outside_place_output(window, client.output, client.layer.rawValue, client.zone)
            }
            catcher.reconcile(overlayReady: true, closing: false, output: id,
                              protocolsAvailable: supported, wire: &client)
            if catcher.lifecycle.hasSurface {
                catchers[id] = catcher
            } else if supported {
                closedOutputs.insert(id)
                catchers.removeValue(forKey: id)
            }
        }
    }

    /// GTK may synchronously signal configure from gtk_widget_show. Wait
    /// until the matching Swift slot has left its mutating create path.
    private func drain(window: OpaquePointer) {
        while !pending.isEmpty {
            let events = pending
            pending.removeAll(keepingCapacity: true)
            for event in events {
                guard let id = UInt32(exactly: event.monitor_index),
                      var catcher = catchers[id] else { continue }
                var client = wire(window, id)
                if event.kind == RuneOverlayOutsideClosed {
                    closedOutputs.insert(id)
                    catcher.catcherClosed(wire: &client)
                } else {
                    catcher.configured(width: UInt32(clamping: event.width), height: UInt32(clamping: event.height),
                                       wire: &client)
                }
                if catcher.lifecycle.hasSurface { catchers[id] = catcher }
                else { catchers.removeValue(forKey: id) }
            }
        }
    }

    func receive(_ event: RuneOverlayEvent, window: OpaquePointer) -> [PointerButton] {
        if event.kind == RuneOverlayOutsideConfigure || event.kind == RuneOverlayOutsideClosed {
            pending.append(event)
            if !reconciling {
                reconciling = true
                drain(window: window)
                reconciling = false
            }
            return []
        }
        guard !reconciling, let id = UInt32(exactly: event.monitor_index),
              var catcher = catchers[id] else { return [] }
        defer { catchers[id] = catcher }
        switch event.kind {
        case RuneOverlayOutsideMotion:
            let (x, y) = (Float(event.x), Float(event.y))
            WaylandPointerTrackers.recordPointerMotion(display: Self.displayKey, outputId: id, position: (x, y))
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
