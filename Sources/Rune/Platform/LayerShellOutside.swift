import Foundation

// =============================================================================
// Wayland layer-shell outside-press catcher
// (`platform/layer_shell_machine/outside.rs`, host reconcile logic from
//  `platform/layer_shell/outside.rs`, API from `overlay/options.rs` / `overlay/handle.rs`;
//  upstream `1c21eea40`)
// =============================================================================

/// Holes left out of a layer-shell overlay's outside-press catcher, in the display's logical
/// points (`OutsideArea`).
public struct OutsideArea: Sendable, Hashable {
    /// Rectangles (`[x, y, width, height]` in display-local logical points) left click-through
    /// on the catcher (for example the overlay card and its trigger bar). Each positive-area
    /// rectangle grows outward to whole points; non-finite or non-positive ones are ignored.
    public var holes: [[Float]]

    /// Click-through edge strips in top, right, bottom, left order.
    public var bands: SIMD4<Float>

    public init(holes: [[Float]] = [], bands: SIMD4<Float> = .zero) {
        self.holes = holes
        self.bands = bands
    }
}

/// Pure hole-region math, catcher lifecycle and gesture machines (`layer_shell_machine::outside`).
public enum LayerShellOutside {
    /// A `[x, y, width, height]` integer rectangle in logical points.
    public typealias IRect = [Int32]

    // MARK: Hole math

    /// Grows a display-local hole outward to whole points and clips it to `[0, 0, bounds]`;
    /// `nil` for non-finite, non-positive or out-of-bounds holes (`grow_hole`).
    public static func growHole(_ hole: [Float], bounds: (UInt32, UInt32)) -> IRect? {
        growHoleAt(hole, origin: .zero, bounds: bounds)
    }

    public static func growHoleAt(_ hole: [Float], origin: SIMD2<Double>, bounds: (UInt32, UInt32)) -> IRect? {
        guard hole.count >= 4, bounds.0 != 0, bounds.1 != 0,
              origin.x.isFinite, origin.y.isFinite else { return nil }
        let (x, y, w, h) = (hole[0], hole[1], hole[2], hole[3])
        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        let maxW = Double(min(bounds.0, UInt32(Int32.max)))
        let maxH = Double(min(bounds.1, UInt32(Int32.max)))
        func clamp(_ v: Double, _ hi: Double) -> Double { min(max(v, 0), hi) }
        let x0 = Int64(clamp((origin.x + Double(x)).rounded(.down), maxW))
        let y0 = Int64(clamp((origin.y + Double(y)).rounded(.down), maxH))
        let x1 = Int64(clamp((origin.x + Double(x) + Double(w)).rounded(.up), maxW))
        let y1 = Int64(clamp((origin.y + Double(y) + Double(h)).rounded(.up), maxH))
        guard x1 > x0, y1 > y0 else { return nil }
        return [Int32(x0), Int32(y0), Int32(x1 - x0), Int32(y1 - y0)]
    }

    /// Normalizes every hole against `bounds`, dropping empty or invalid ones (`normalize_holes`).
    public static func normalizeHoles(bounds: (UInt32, UInt32), holes: [[Float]]) -> [IRect] {
        holes.compactMap { growHole($0, bounds: bounds) }
    }

    /// Disjoint positive-area rectangles covering `[0, 0, bounds]` minus every normalized hole
    /// (`subtract_holes`).
    public static func subtractHoles(bounds: (UInt32, UInt32), holes: [[Float]]) -> [IRect] {
        subtractArea(bounds: bounds, area: AreaRef(holes: holes))
    }

    public static func subtractArea(bounds: (UInt32, UInt32), area: AreaRef) -> [IRect] {
        guard bounds.0 != 0, bounds.1 != 0 else { return [] }
        let maxW = Int32(min(bounds.0, UInt32(Int32.max)))
        let maxH = Int32(min(bounds.1, UInt32(Int32.max)))
        var pieces: [[Int32]] = [[0, 0, maxW, maxH]] // [x0, y0, x1, y1]
        for hole in normalizeArea(bounds: bounds, area: area) {
            let hx0 = hole[0], hy0 = hole[1]
            let hx1 = hole[0].addingReportingOverflow(hole[2]).overflow ? Int32.max : hole[0] + hole[2]
            let hy1 = hole[1].addingReportingOverflow(hole[3]).overflow ? Int32.max : hole[1] + hole[3]
            var next: [[Int32]] = []
            next.reserveCapacity(pieces.count)
            for p in pieces {
                let (rx0, ry0, rx1, ry1) = (p[0], p[1], p[2], p[3])
                if hx1 <= rx0 || hx0 >= rx1 || hy1 <= ry0 || hy0 >= ry1 {
                    next.append(p)
                    continue
                }
                if hy0 > ry0 { next.append([rx0, ry0, rx1, hy0]) }
                if hy1 < ry1 { next.append([rx0, hy1, rx1, ry1]) }
                let my0 = max(ry0, hy0), my1 = min(ry1, hy1)
                if hx0 > rx0 && my1 > my0 { next.append([rx0, my0, hx0, my1]) }
                if hx1 < rx1 && my1 > my0 { next.append([hx1, my0, rx1, my1]) }
            }
            pieces = next
            if pieces.isEmpty { break }
        }
        coalescePieces(&pieces)
        return pieces.map { [$0[0], $0[1], $0[2] - $0[0], $0[3] - $0[1]] }
    }

    /// Merges `[x0, y0, x1, y1]` rectangles sharing an exact edge, then sorts (`coalesce_pieces`).
    static func coalescePieces(_ pieces: inout [[Int32]]) {
        var merged = true
        while merged {
            merged = false
            outer: for i in pieces.indices {
                for j in (i + 1)..<pieces.count {
                    let a = pieces[i], b = pieces[j]
                    if a[0] == b[0] && a[2] == b[2] && (a[3] == b[1] || b[3] == a[1]) {
                        pieces[i] = [a[0], min(a[1], b[1]), a[2], max(a[3], b[3])]
                        pieces.swapAt(j, pieces.count - 1)
                        pieces.removeLast()
                        merged = true
                        break outer
                    }
                    if a[1] == b[1] && a[3] == b[3] && (a[2] == b[0] || b[2] == a[0]) {
                        pieces[i] = [min(a[0], b[0]), a[1], max(a[2], b[2]), a[3]]
                        pieces.swapAt(j, pieces.count - 1)
                        pieces.removeLast()
                        merged = true
                        break outer
                    }
                }
            }
        }
        pieces.sort { $0.lexicographicallyPrecedes($1) }
    }

    /// `(x, y)` lies inside `[0, bounds)` and outside every grown hole (`point_outside_holes`).
    public static func pointOutsideHoles(bounds: (UInt32, UInt32), grownHoles: [IRect], x: Float, y: Float) -> Bool {
        guard x.isFinite, y.isFinite, bounds.0 != 0, bounds.1 != 0 else { return false }
        let px = Double(x), py = Double(y)
        if px < 0 || py < 0 || px >= Double(bounds.0) || py >= Double(bounds.1) { return false }
        return !grownHoles.contains { h in
            guard h.count >= 4 else { return false }
            let x0 = Double(h[0]), y0 = Double(h[1])
            return px >= x0 && py >= y0 && px < x0 + Double(h[2]) && py < y0 + Double(h[3])
        }
    }

    // MARK: Catcher surface lifecycle

    /// Lifecycle of the companion catcher surface (`LifecycleState`).
    public enum LifecycleState: Sendable, Equatable {
        case inactive
        /// Created on `output`, committed bufferless; awaiting its first non-zero configure.
        case configuring(output: UInt32)
        /// Mapped on `output` at logical `size` with its last committed input region.
        case mapped(output: UInt32, width: UInt32, height: UInt32, committedRects: [IRect])
        /// Owning overlay closed, lost its output, failed or dropped.
        case ended

        public var hasSurface: Bool {
            switch self {
            case .configuring, .mapped: return true
            case .inactive, .ended: return false
            }
        }

        public var mappedSize: (UInt32, UInt32)? {
            if case let .mapped(_, w, h, _) = self { return (w, h) }
            return nil
        }

        public var output: UInt32? {
            switch self {
            case .configuring(let output), .mapped(let output, _, _, _): output
            case .inactive, .ended: nil
            }
        }

        public var isEnded: Bool { self == .ended }
    }

    /// Input to the lifecycle machine (`LifecycleEvent`).
    public enum LifecycleEvent: Sendable, Equatable {
        case sync(overlayReady: Bool, output: UInt32?, holes: [[Float]]?, protocolsAvailable: Bool)
        case configure(width: UInt32, height: UInt32, holes: [[Float]])
        case syncArea(overlayReady: Bool, output: UInt32?, area: AreaRef?, protocolsAvailable: Bool)
        case configureArea(width: UInt32, height: UInt32, area: AreaRef)
        case catcherClosed
        case end
    }

    /// Protocol work requested by a lifecycle transition (`LifecycleEffect`).
    public enum LifecycleEffect: Sendable, Equatable {
        case create(output: UInt32)
        case map(width: UInt32, height: UInt32, inputRects: [IRect])
        case resize(width: UInt32, height: UInt32, inputRects: [IRect])
        case updateRegion(inputRects: [IRect])
        case destroy
    }

    /// Advances `state` on `event` (`step_lifecycle`).
    public static func stepLifecycle(_ state: inout LifecycleState, _ event: LifecycleEvent) -> Effects<LifecycleEffect> {
        switch event {
        case .end:
            let had = state.hasSurface
            state = .ended
            return had ? .one(.destroy) : .none
        case .catcherClosed:
            switch state {
            case .configuring, .mapped:
                state = .inactive
                return .one(.destroy)
            case .inactive, .ended:
                return .none
            }
        case let .configure(width, height, holes):
            return stepLifecycle(&state, .configureArea(width: width, height: height, area: AreaRef(holes: holes)))
        case let .configureArea(width, height, area):
            guard width != 0, height != 0 else { return .none }
            switch state {
            case let .configuring(output):
                let rects = subtractArea(bounds: (width, height), area: area)
                state = .mapped(output: output, width: width, height: height, committedRects: rects)
                return .one(.map(width: width, height: height, inputRects: rects))
            case let .mapped(output, w, h, committed):
                let rects = subtractArea(bounds: (width, height), area: area)
                if w == width && h == height && committed == rects { return .none }
                state = .mapped(output: output, width: width, height: height, committedRects: rects)
                return .one(.resize(width: width, height: height, inputRects: rects))
            case .inactive, .ended:
                return .none
            }
        case let .sync(overlayReady, output, holes, protocolsAvailable):
            return stepLifecycle(&state, .syncArea(overlayReady: overlayReady, output: output,
                area: holes.map { AreaRef(holes: $0) }, protocolsAvailable: protocolsAvailable))
        case let .syncArea(overlayReady, output, area, protocolsAvailable):
            if state == .ended { return .none }
            let want: (UInt32, AreaRef)?
            if overlayReady, let output, let area { want = (output, area) } else { want = nil }
            switch state {
            case .inactive:
                if let out = want?.0, protocolsAvailable {
                    state = .configuring(output: out)
                    return .one(.create(output: out))
                }
                return .none
            case let .configuring(cur):
                guard let out = want?.0 else {
                    state = .inactive
                    return .one(.destroy)
                }
                if cur == out { return .none }
                if protocolsAvailable {
                    state = .configuring(output: out)
                    return .two(.destroy, .create(output: out))
                }
                state = .inactive
                return .one(.destroy)
            case let .mapped(cur, w, h, committed):
                guard let wanted = want else {
                    state = .inactive
                    return .one(.destroy)
                }
                let (out, area) = wanted
                if cur != out {
                    if protocolsAvailable {
                        state = .configuring(output: out)
                        return .two(.destroy, .create(output: out))
                    }
                    state = .inactive
                    return .one(.destroy)
                }
                let rects = subtractArea(bounds: (w, h), area: area)
                if committed == rects { return .none }
                state = .mapped(output: cur, width: w, height: h, committedRects: rects)
                return .one(.updateRegion(inputRects: rects))
            case .ended:
                return .none
            }
        }
    }

    // MARK: Gesture filtering

    enum Contact: Sendable, Equatable {
        case idle
        case pointerArmed(button: PointerButton, x: Float, y: Float)
        case touchArmed(id: Int32, x: Float, y: Float)
        case cancelled(buttons: [PointerButton], touches: [Int32])
    }

    /// Pure gesture state for the catcher surface (`GestureState`).
    public struct GestureState: Sendable, Equatable {
        var hover: (x: Float, y: Float)?
        var contact: Contact = .idle

        public init() {}

        public static func == (lhs: GestureState, rhs: GestureState) -> Bool {
            lhs.hover?.x == rhs.hover?.x && lhs.hover?.y == rhs.hover?.y && lhs.contact == rhs.contact
        }

        /// True when `id` belongs to a touch that started on the catcher (`owns_touch`).
        public func ownsTouch(_ id: Int32) -> Bool {
            switch contact {
            case let .touchArmed(armed, _, _): return armed == id
            case let .cancelled(_, touches): return touches.contains(id)
            case .idle, .pointerArmed: return false
            }
        }
    }

    /// Input to the gesture machine (`GestureEvent`).
    public enum GestureEvent: Sendable, Equatable {
        case pointerEnter(x: Float, y: Float)
        case pointerMotion(x: Float, y: Float)
        case pointerLeave
        case pointerButton(PointerButton, pressed: Bool)
        case touchDown(id: Int32, x: Float, y: Float)
        case touchMotion(id: Int32, x: Float, y: Float)
        case touchUp(id: Int32)
        case touchCancel
        /// Re-evaluate an in-flight press against the new input region.
        case invalidate
        /// Catcher destroyed, overlay hid or seat lost: clear hover and all contacts.
        case reset
    }

    /// Output of the gesture machine (`GestureEffect`).
    public enum GestureEffect: Sendable, Equatable {
        case press(PointerButton)
    }

    private static func pushUnique<T: Equatable>(_ list: inout [T], _ item: T) {
        if !list.contains(item) { list.append(item) }
    }

    private static func collapsed(_ contact: Contact) -> Contact {
        if case let .cancelled(b, t) = contact, b.isEmpty, t.isEmpty { return .idle }
        return contact
    }

    /// Advances `state` on `event` against `bounds` and `grownHoles` (`step_gesture`).
    public static func stepGesture(
        _ state: inout GestureState,
        _ event: GestureEvent,
        bounds: (UInt32, UInt32),
        grownHoles: [IRect]
    ) -> Effects<GestureEffect> {
        func outside(_ x: Float, _ y: Float) -> Bool {
            pointOutsideHoles(bounds: bounds, grownHoles: grownHoles, x: x, y: y)
        }
        switch event {
        case let .pointerEnter(x, y), let .pointerMotion(x, y):
            state.hover = (x, y)
            if case let .pointerArmed(button, _, _) = state.contact {
                state.contact = .pointerArmed(button: button, x: x, y: y)
            }
            return .none
        case .pointerLeave:
            state.hover = nil
            switch state.contact {
            case .pointerArmed:
                state.contact = .idle
            case let .cancelled(_, touches):
                state.contact = collapsed(.cancelled(buttons: [], touches: touches))
            case .idle, .touchArmed:
                break
            }
            return .none
        case let .pointerButton(button, true):
            guard let hover = state.hover else { return .none }
            switch state.contact {
            case .idle:
                state.contact = outside(hover.x, hover.y)
                    ? .pointerArmed(button: button, x: hover.x, y: hover.y)
                    : .cancelled(buttons: [button], touches: [])
            case let .pointerArmed(first, _, _):
                var buttons = [first]
                pushUnique(&buttons, button)
                state.contact = .cancelled(buttons: buttons, touches: [])
            case let .touchArmed(id, _, _):
                state.contact = .cancelled(buttons: [button], touches: [id])
            case .cancelled(var buttons, let touches):
                pushUnique(&buttons, button)
                state.contact = .cancelled(buttons: buttons, touches: touches)
            }
            return .none
        case let .pointerButton(button, false):
            switch state.contact {
            case let .pointerArmed(armed, px, py) where armed == button:
                let (x, y) = state.hover.map { ($0.x, $0.y) } ?? (px, py)
                state.contact = .idle
                return outside(x, y) ? .one(.press(button)) : .none
            case let .pointerArmed(armed, _, _):
                state.contact = .cancelled(buttons: [armed], touches: [])
                return .none
            case let .cancelled(buttons, touches):
                state.contact = collapsed(.cancelled(buttons: buttons.filter { $0 != button }, touches: touches))
                return .none
            case .idle, .touchArmed:
                return .none
            }
        case let .touchDown(id, x, y):
            switch state.contact {
            case .idle:
                state.contact = outside(x, y) ? .touchArmed(id: id, x: x, y: y) : .cancelled(buttons: [], touches: [id])
            case let .touchArmed(first, _, _):
                var touches = [first]
                pushUnique(&touches, id)
                state.contact = .cancelled(buttons: [], touches: touches)
            case let .pointerArmed(button, _, _):
                state.contact = .cancelled(buttons: [button], touches: [id])
            case .cancelled(let buttons, var touches):
                pushUnique(&touches, id)
                state.contact = .cancelled(buttons: buttons, touches: touches)
            }
            return .none
        case let .touchMotion(id, x, y):
            if case let .touchArmed(armed, _, _) = state.contact, armed == id {
                state.contact = .touchArmed(id: id, x: x, y: y)
            }
            return .none
        case let .touchUp(id):
            switch state.contact {
            case let .touchArmed(armed, x, y) where armed == id:
                state.contact = .idle
                return outside(x, y) ? .one(.press(.primary)) : .none
            case let .cancelled(buttons, touches):
                state.contact = collapsed(.cancelled(buttons: buttons, touches: touches.filter { $0 != id }))
                return .none
            case .idle, .pointerArmed, .touchArmed:
                return .none
            }
        case .touchCancel:
            switch state.contact {
            case .touchArmed:
                state.contact = .idle
            case let .cancelled(buttons, _):
                state.contact = collapsed(.cancelled(buttons: buttons, touches: []))
            case .idle, .pointerArmed:
                break
            }
            return .none
        case .invalidate:
            switch state.contact {
            case let .pointerArmed(button, x, y):
                if !outside(x, y) { state.contact = .cancelled(buttons: [button], touches: []) }
            case let .touchArmed(id, x, y):
                if !outside(x, y) { state.contact = .cancelled(buttons: [], touches: [id]) }
            case .idle, .cancelled:
                break
            }
            return .none
        case .reset:
            state.hover = nil
            state.contact = .idle
            return .none
        }
    }
}

// MARK: - Host-side catcher reconcile (`platform/layer_shell/outside.rs`)

/// Native protocol work for a catcher surface. The Linux host implements it with a
/// gtk-layer-shell window; tests use a recorder.
public protocol LayerShellOutsideWire {
    /// Creates the catcher surface (all edges anchored, size 0x0, exclusive zone -1, no keyboard)
    /// on `output` with `namespace`. Returns `false` on failure.
    mutating func createCatcher(output: UInt32, namespace: String) -> Bool
    /// Maps or resizes the catcher at logical `(width, height)` with `inputRects`.
    mutating func mapCatcher(width: UInt32, height: UInt32, inputRects: [LayerShellOutside.IRect]) -> Bool
    /// Applies `inputRects` and commits the catcher alone.
    mutating func updateCatcherRegion(_ inputRects: [LayerShellOutside.IRect])
    /// Destroys every catcher object.
    mutating func destroyCatcher()
}

/// Host-side catcher state mirroring `layer_shell::outside::Catcher` + `reconcile_catcher`.
public struct LayerShellOutsideCatcher: Sendable, Equatable {
    public var namespace: String?
    public private(set) var desired: OutsideArea?
    public var holeContext: CatcherHoleContext?

    private func area(output: UInt32?, size: (UInt32, UInt32)) -> LayerShellOutside.AreaRef? {
        guard let desired, namespace != nil else { return nil }
        guard let output, let holeContext else {
            return LayerShellOutside.AreaRef(holes: desired.holes, bands: desired.bands)
        }
        return LayerShellOutside.areaForCatcher(desired, context: holeContext, targetOutput: output, catcherSize: size)
    }

    private func normalized(_ size: (UInt32, UInt32)) -> [LayerShellOutside.IRect] {
        guard let area = area(output: lifecycle.output, size: size) else { return [] }
        return LayerShellOutside.normalizeArea(bounds: size, area: area)
    }
    public private(set) var lifecycle: LayerShellOutside.LifecycleState = .inactive
    public private(set) var gesture = LayerShellOutside.GestureState()
    public private(set) var grownHoles: [LayerShellOutside.IRect] = []

    public init(namespace: String? = nil, area: OutsideArea? = nil) {
        self.namespace = namespace
        self.desired = area
    }

    /// A press survives a region update when its contact remains outside.
    public mutating func setOutside(_ area: OutsideArea?) {
        desired = area
        if area == nil { _ = stepGesture(.reset) }
    }

    /// Feeds a pointer/touch event on the catcher; returns caught outside presses
    /// (`State::step_catcher_gesture`).
    public mutating func stepGesture(_ event: LayerShellOutside.GestureEvent) -> [PointerButton] {
        guard let bounds = lifecycle.mappedSize else {
            _ = LayerShellOutside.stepGesture(&gesture, event, bounds: (0, 0), grownHoles: [])
            return []
        }
        return LayerShellOutside.stepGesture(&gesture, event, bounds: bounds, grownHoles: grownHoles).map {
            switch $0 { case let .press(button): return button }
        }
    }

    /// Reconciles the catcher with the overlay's readiness, output and protocol support,
    /// applying effects through `wire`. Returns whether any protocol work was sent.
    @discardableResult
    public mutating func reconcile<W: LayerShellOutsideWire>(
        overlayReady: Bool,
        closing: Bool,
        output: UInt32?,
        protocolsAvailable: Bool,
        wire: inout W
    ) -> Bool {
        if closing { return end(wire: &wire) }
        let input = area(output: output, size: lifecycle.mappedSize ?? (0, 0))
        let effects = LayerShellOutside.stepLifecycle(
            &lifecycle,
            .syncArea(overlayReady: overlayReady, output: output, area: input, protocolsAvailable: protocolsAvailable)
        )
        return apply(effects, wire: &wire)
    }

    /// The catcher's own configure arrived with logical `(width, height)`.
    @discardableResult
    public mutating func configured<W: LayerShellOutsideWire>(width: UInt32, height: UInt32, wire: inout W) -> Bool {
        let input = area(output: lifecycle.output, size: (width, height)) ?? .init()
        let effects = LayerShellOutside.stepLifecycle(&lifecycle, .configureArea(width: width, height: height, area: input))
        return apply(effects, wire: &wire)
    }

    /// The compositor closed the catcher: clears the desired area so it is not recreated this turn.
    @discardableResult
    public mutating func catcherClosed<W: LayerShellOutsideWire>(wire: inout W) -> Bool {
        desired = nil
        return apply(LayerShellOutside.stepLifecycle(&lifecycle, .catcherClosed), wire: &wire)
    }

    /// Permanently tears down the catcher when the overlay surface ends (`end_catcher`).
    @discardableResult
    public mutating func end<W: LayerShellOutsideWire>(wire: inout W) -> Bool {
        apply(LayerShellOutside.stepLifecycle(&lifecycle, .end), wire: &wire)
    }

    private mutating func destroyObjects<W: LayerShellOutsideWire>(wire: inout W) {
        grownHoles = []
        _ = stepGesture(.reset)
        wire.destroyCatcher()
    }

    private mutating func apply<W: LayerShellOutsideWire>(_ effects: Effects<LayerShellOutside.LifecycleEffect>, wire: inout W) -> Bool {
        var sent = false
        for effect in effects {
            switch effect {
            case let .create(output):
                if let namespace, wire.createCatcher(output: output, namespace: namespace) {
                    sent = true
                } else {
                    _ = LayerShellOutside.stepLifecycle(&lifecycle, .catcherClosed)
                    destroyObjects(wire: &wire)
                }
            case let .map(width, height, rects):
                if wire.mapCatcher(width: width, height: height, inputRects: rects) {
                    grownHoles = normalized((width, height))
                } else {
                    _ = LayerShellOutside.stepLifecycle(&lifecycle, .catcherClosed)
                    destroyObjects(wire: &wire)
                }
                sent = true
            case let .resize(width, height, rects):
                _ = wire.mapCatcher(width: width, height: height, inputRects: rects)
                grownHoles = normalized((width, height))
                _ = stepGesture(.invalidate)
                sent = true
            case let .updateRegion(rects):
                wire.updateCatcherRegion(rects)
                if let size = lifecycle.mappedSize {
                    grownHoles = normalized(size)
                    _ = stepGesture(.invalidate)
                }
                sent = true
            case .destroy:
                destroyObjects(wire: &wire)
                sent = true
            }
        }
        return sent
    }
}

// MARK: - Builder & handle API

extension ConfiguredOverlay {
    /// Registers a Wayland layer-shell outside-press catcher with its own compositor `namespace`
    /// and `onPress` callback, activated via `OverlayHandle.setOutside` (`ConfiguredOverlay::outside`).
    /// `onPress` runs when a press begins on the catcher outside its holes and releases there
    /// cleanly (a single-finger tap reports `.primary`). Elsewhere `setOutside` does nothing.
    public func outside(_ namespace: String, onPress: @escaping (inout State, PointerButton, inout Tx) -> Void) -> Self {
        var copy = self
        copy.options.outsideNamespace = namespace
        copy.onOutsidePress = onPress
        return copy
    }
}

extension OverlayHandle {
    /// Sets or clears the active outside-press catcher area (requires `ConfiguredOverlay.outside`).
    /// Retained across hide/show until the next call; the latest call in one turn wins
    /// (`OverlayHandle::set_outside`).
    public func setOutside(_ area: OutsideArea?) {
        updateLayerShellOptions(outside: true) { $0.outsideArea = area }
    }

    /// Latest requested outside-press area.
    public var outsideArea: OutsideArea? { layerShellOptions.outsideArea }
}
