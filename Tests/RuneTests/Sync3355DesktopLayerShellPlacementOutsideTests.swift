import Foundation
import RuneMotion
import Testing
@testable import Rune

/// Ports of upstream `layer_shell_machine/outside_tests.rs` plus the host reconcile logic in
/// `layer_shell/outside.rs` and the `outside` / `set_outside` API (`1c21eea40`).
@Suite("Sync3355DesktopLayerShellPlacementOutsideTests")
struct Sync3355DesktopLayerShellPlacementOutsideTests {
    typealias O = LayerShellOutside

    @Test("growHole expands fractional rects outward and clamps")
    func growHole() {
        #expect(O.growHole([10.3, 20.8, 100.2, 50.1], bounds: (1920, 1080)) == [10, 20, 101, 51])
        #expect(O.growHole([-10.5, -2.0, 30.2, 12.1], bounds: (100, 100)) == [0, 0, 20, 11])
        #expect(O.growHole([90.4, 95.1, 50.0, 20.0], bounds: (100, 100)) == [90, 95, 10, 5])
        #expect(O.growHole([0, 0, 0, 10], bounds: (100, 100)) == nil)
        #expect(O.growHole([0, 0, -5, 10], bounds: (100, 100)) == nil)
        #expect(O.growHole([.nan, 0, 10, 10], bounds: (100, 100)) == nil)
        #expect(O.growHole([0, .infinity, 10, 10], bounds: (100, 100)) == nil)
        #expect(O.growHole([200, 0, 10, 10], bounds: (100, 100)) == nil)
        #expect(O.growHole([0, 0, 10, 10], bounds: (0, 100)) == nil)
    }

    private func assertExactComplement(_ bounds: (UInt32, UInt32), _ holes: [[Float]]) {
        let grown = O.normalizeHoles(bounds: bounds, holes: holes)
        let rects = O.subtractHoles(bounds: bounds, holes: holes)
        for (i, r) in rects.enumerated() {
            #expect(r[2] > 0 && r[3] > 0)
            #expect(r[0] >= 0 && r[1] >= 0 && r[0] + r[2] <= Int32(bounds.0) && r[1] + r[3] <= Int32(bounds.1))
            for o in rects[(i + 1)...] {
                let disjoint = r[0] + r[2] <= o[0] || o[0] + o[2] <= r[0] || r[1] + r[3] <= o[1] || o[1] + o[3] <= r[1]
                #expect(disjoint)
            }
        }
        var mismatches = 0
        for py in 0..<Int32(bounds.1) {
            for px in 0..<Int32(bounds.0) {
                let inHole = grown.contains { px >= $0[0] && py >= $0[1] && px < $0[0] + $0[2] && py < $0[1] + $0[3] }
                let covered = rects.filter { px >= $0[0] && py >= $0[1] && px < $0[0] + $0[2] && py < $0[1] + $0[3] }.count
                if covered != (inHole ? 0 : 1) { mismatches += 1 }
            }
        }
        #expect(mismatches == 0)
    }

    @Test("subtractHoles matches the exact complement across geometries")
    func subtractHoles() {
        #expect(O.subtractHoles(bounds: (1920, 1080), holes: []) == [[0, 0, 1920, 1080]])
        #expect(O.subtractHoles(bounds: (1920, 1080), holes: [[0, 0, 1920, 1080]]).isEmpty)
        assertExactComplement((40, 30), [[10.2, 8.7, 15.1, 10.4]])
        assertExactComplement((40, 30), [[0, 0, 40, 4], [20, 5, 12, 14]])
        assertExactComplement((32, 24), [[-4, 2, 12.5, 10], [5, 6, 14, 12], [24, 18, 20, 20], [.nan, 0, 5, 5]])
        assertExactComplement((20, 20), [[0, 0, 12, 20], [10, 0, 10, 20]])
        #expect(O.subtractHoles(bounds: (20, 20), holes: [[0, 0, 12, 20], [10, 0, 10, 20]]).isEmpty)
        // Coalescing merges the side strips of a full-height hole and sorts lexicographically.
        #expect(O.subtractHoles(bounds: (10, 10), holes: [[0, 4, 10, 2]]) == [[0, 0, 10, 4], [0, 6, 10, 4]])
    }

    @Test("Lifecycle waits for overlay readiness, output and protocols, then maps and updates")
    func lifecycleFlow() {
        var s = O.LifecycleState.inactive
        let holes: [[Float]] = [[100, 50, 300, 200]]

        #expect(O.stepLifecycle(&s, .sync(overlayReady: false, output: 3, holes: holes, protocolsAvailable: true)).isEmpty)
        #expect(s == .inactive)
        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: nil, holes: holes, protocolsAvailable: true)).isEmpty)
        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: 3, holes: holes, protocolsAvailable: false)).isEmpty)
        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: 3, holes: holes, protocolsAvailable: true)).array == [.create(output: 3)])
        #expect(s == .configuring(output: 3))

        #expect(O.stepLifecycle(&s, .configure(width: 0, height: 0, holes: holes)).isEmpty)
        #expect(s == .configuring(output: 3))

        let expected = O.subtractHoles(bounds: (1920, 1080), holes: holes)
        #expect(O.stepLifecycle(&s, .configure(width: 1920, height: 1080, holes: holes)).array
            == [.map(width: 1920, height: 1080, inputRects: expected)])
        #expect(s.mappedSize?.0 == 1920 && s.mappedSize?.1 == 1080)

        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: 3, holes: holes, protocolsAvailable: true)).isEmpty)

        let holes2: [[Float]] = [[200, 50, 300, 200]]
        let expected2 = O.subtractHoles(bounds: (1920, 1080), holes: holes2)
        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: 3, holes: holes2, protocolsAvailable: true)).array
            == [.updateRegion(inputRects: expected2)])

        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: 7, holes: holes2, protocolsAvailable: true)).array
            == [.destroy, .create(output: 7)])
        #expect(s == .configuring(output: 7))

        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: 7, holes: nil, protocolsAvailable: true)).array == [.destroy])
        #expect(s == .inactive)
    }

    @Test("End and catcher-closed destroy once and block creation after end")
    func lifecycleEnd() {
        var s = O.LifecycleState.inactive
        let holes: [[Float]] = []
        _ = O.stepLifecycle(&s, .sync(overlayReady: true, output: 1, holes: holes, protocolsAvailable: true))
        #expect(O.stepLifecycle(&s, .catcherClosed).array == [.destroy])
        #expect(s == .inactive)
        #expect(O.stepLifecycle(&s, .catcherClosed).isEmpty)

        _ = O.stepLifecycle(&s, .sync(overlayReady: true, output: 1, holes: holes, protocolsAvailable: true))
        #expect(O.stepLifecycle(&s, .end).array == [.destroy])
        #expect(s.isEnded)
        #expect(O.stepLifecycle(&s, .end).isEmpty)
        #expect(O.stepLifecycle(&s, .sync(overlayReady: true, output: 1, holes: holes, protocolsAvailable: true)).isEmpty)
    }

    @Test("Exhaustive lifecycle sequences balance creates and destroys")
    func exhaustiveLifecycle() {
        let a: [[Float]] = [[10, 10, 50, 50]]
        let b: [[Float]] = [[20, 20, 50, 50]]
        let events: [O.LifecycleEvent] = [
            .sync(overlayReady: true, output: 1, holes: a, protocolsAvailable: true),
            .sync(overlayReady: true, output: 2, holes: b, protocolsAvailable: true),
            .sync(overlayReady: true, output: 1, holes: nil, protocolsAvailable: true),
            .configure(width: 800, height: 600, holes: a),
            .catcherClosed,
            .end,
        ]
        var failures = 0
        func walk(_ state: O.LifecycleState, _ live: Int, _ creates: Int, _ destroys: Int, _ depth: Int) {
            if live > 1 || state.hasSurface != (live == 1) || creates != destroys + live || (state.isEnded && live != 0) {
                failures += 1
                return
            }
            if depth == 0 {
                var end = state
                var endLive = live, endDestroys = destroys
                for effect in O.stepLifecycle(&end, .end) {
                    if effect == .destroy, endLive == 1 { endLive -= 1; endDestroys += 1 } else { failures += 1 }
                }
                if endLive != 0 || creates != endDestroys { failures += 1 }
                return
            }
            for ev in events {
                var next = state
                var nl = live, nc = creates, nd = destroys
                for effect in O.stepLifecycle(&next, ev) {
                    switch effect {
                    case .create:
                        if state.isEnded || nl != 0 { failures += 1 }
                        nl += 1; nc += 1
                    case .destroy:
                        if nl != 1 { failures += 1 }
                        nl -= 1; nd += 1
                    case .map, .resize, .updateRegion:
                        if nl != 1 { failures += 1 }
                    }
                }
                walk(next, nl, nc, nd, depth - 1)
            }
        }
        walk(.inactive, 0, 0, 0, 4)
        #expect(failures == 0)
    }

    @Test("Gesture fires on a clean pointer release and cancels on interference or drags into holes")
    func pointerGestures() {
        let bounds: (UInt32, UInt32) = (1000, 800)
        let holes = O.normalizeHoles(bounds: bounds, holes: [[200, 200, 300, 200]])
        var g = O.GestureState()
        func step(_ e: O.GestureEvent) -> [O.GestureEffect] { O.stepGesture(&g, e, bounds: bounds, grownHoles: holes).array }

        #expect(step(.pointerEnter(x: 50, y: 50)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)) == [.press(.primary)])

        #expect(step(.pointerButton(.secondary, pressed: true)).isEmpty)
        #expect(step(.pointerButton(.secondary, pressed: false)) == [.press(.secondary)])

        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(step(.pointerMotion(x: 250, y: 250)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)).isEmpty)

        #expect(step(.pointerMotion(x: 50, y: 50)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(step(.pointerButton(.secondary, pressed: true)).isEmpty)
        #expect(step(.pointerButton(.secondary, pressed: false)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)).isEmpty)

        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        // New holes invalidate only contacts they cover.
        #expect(step(.invalidate).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)) == [.press(.primary)])
        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(O.stepGesture(&g, .invalidate, bounds: bounds, grownHoles: [[45, 45, 10, 10]]).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)) == [.press(.primary)])

        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(step(.pointerLeave).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)).isEmpty)

        #expect(step(.pointerEnter(x: 50, y: 50)).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(step(.reset).isEmpty)
        #expect(step(.pointerButton(.primary, pressed: false)).isEmpty)
    }

    @Test("Gesture handles single-touch taps, multi-touch cancel and drags into holes")
    func touchGestures() {
        let bounds: (UInt32, UInt32) = (1000, 800)
        let holes = O.normalizeHoles(bounds: bounds, holes: [[200, 200, 300, 200]])
        var g = O.GestureState()
        func step(_ e: O.GestureEvent) -> [O.GestureEffect] { O.stepGesture(&g, e, bounds: bounds, grownHoles: holes).array }

        #expect(step(.touchDown(id: 1, x: 50, y: 50)).isEmpty)
        #expect(g.ownsTouch(1))
        #expect(!g.ownsTouch(2))
        #expect(step(.touchUp(id: 1)) == [.press(.primary)])
        #expect(!g.ownsTouch(1))

        #expect(step(.touchDown(id: 2, x: 50, y: 50)).isEmpty)
        #expect(step(.touchMotion(id: 2, x: 300, y: 300)).isEmpty)
        #expect(step(.touchUp(id: 2)).isEmpty)

        #expect(step(.touchDown(id: 3, x: 50, y: 50)).isEmpty)
        #expect(step(.touchDown(id: 4, x: 80, y: 80)).isEmpty)
        #expect(g.ownsTouch(3) && g.ownsTouch(4))
        #expect(step(.touchUp(id: 4)).isEmpty)
        #expect(step(.touchUp(id: 3)).isEmpty)
        #expect(!g.ownsTouch(3) && !g.ownsTouch(4))

        #expect(step(.touchDown(id: 5, x: 50, y: 50)).isEmpty)
        #expect(step(.touchCancel).isEmpty)
        #expect(!g.ownsTouch(5))
        #expect(step(.touchUp(id: 5)).isEmpty)
    }

    // MARK: - Host reconcile (`layer_shell/outside.rs`)

    private struct RecordingWire: LayerShellOutsideWire {
        enum Call: Equatable {
            case create(UInt32, String)
            case map(UInt32, UInt32, [O.IRect])
            case region([O.IRect])
            case destroy
        }
        var calls: [Call] = []
        var failCreate = false
        mutating func createCatcher(output: UInt32, namespace: String) -> Bool {
            calls.append(.create(output, namespace)); return !failCreate
        }
        mutating func mapCatcher(width: UInt32, height: UInt32, inputRects: [O.IRect]) -> Bool {
            calls.append(.map(width, height, inputRects)); return true
        }
        mutating func updateCatcherRegion(_ inputRects: [O.IRect]) { calls.append(.region(inputRects)) }
        mutating func destroyCatcher() { calls.append(.destroy) }
    }

    @Test("Catcher reconcile creates on show, maps on configure, updates holes, delivers presses and ends")
    func catcherReconcile() {
        var wire = RecordingWire()
        var c = LayerShellOutsideCatcher(namespace: "rune-menu")
        func sync(_ ready: Bool, closing: Bool = false) -> Bool {
            c.reconcile(overlayReady: ready, closing: closing, output: 0, protocolsAvailable: true, wire: &wire)
        }
        func gesture(_ e: O.GestureEvent) -> [PointerButton] { c.stepGesture(e) }
        func configure(_ w: UInt32, _ h: UInt32) -> Bool { c.configured(width: w, height: h, wire: &wire) }
        // No area yet: nothing created.
        var sent = sync(true)
        #expect(!sent)
        c.setOutside(OutsideArea(holes: [[10, 10, 20, 20]]))
        sent = sync(true)
        #expect(sent)
        #expect(wire.calls == [.create(0, "rune-menu")])
        sent = configure(100, 50)
        #expect(sent)
        #expect(wire.calls.last == .map(100, 50, O.subtractHoles(bounds: (100, 50), holes: [[10, 10, 20, 20]])))
        #expect(c.grownHoles == [[10, 10, 20, 20]])

        // Press outside the hole fires; inside does not.
        #expect(gesture(.pointerEnter(x: 80, y: 40)).isEmpty)
        #expect(gesture(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(gesture(.pointerButton(.primary, pressed: false)) == [.primary])
        #expect(gesture(.pointerMotion(x: 15, y: 15)).isEmpty)
        #expect(gesture(.pointerButton(.primary, pressed: true)).isEmpty)
        #expect(gesture(.pointerButton(.primary, pressed: false)).isEmpty)

        // A region update away from the press preserves it. Covering it cancels it.
        #expect(gesture(.pointerMotion(x: 80, y: 40)).isEmpty)
        #expect(gesture(.pointerButton(.primary, pressed: true)).isEmpty)
        c.setOutside(OutsideArea(holes: [[0, 0, 50, 50]]))
        sent = sync(true)
        #expect(sent)
        #expect(gesture(.pointerButton(.primary, pressed: false)) == [.primary])
        #expect(wire.calls.last == .region(O.subtractHoles(bounds: (100, 50), holes: [[0, 0, 50, 50]])))
        #expect(c.grownHoles == [[0, 0, 50, 50]])
        #expect(gesture(.pointerButton(.primary, pressed: true)).isEmpty)
        c.setOutside(OutsideArea(holes: [[70, 30, 25, 20]]))
        #expect(sync(true))
        #expect(gesture(.pointerButton(.primary, pressed: false)).isEmpty)

        // Hide destroys; show recreates; close ends permanently.
        sent = sync(false)
        #expect(sent)
        #expect(wire.calls.last == .destroy)
        #expect(c.grownHoles.isEmpty)
        sent = sync(true)
        #expect(sent)
        #expect(wire.calls.last == .create(0, "rune-menu"))
        sent = sync(true, closing: true)
        #expect(sent)
        #expect(wire.calls.last == .destroy)
        #expect(c.lifecycle.isEnded)
        sent = sync(true)
        #expect(!sent)
    }

    @Test("Catcher without namespace, protocols or a successful create stays inactive")
    func catcherGuards() {
        var wire = RecordingWire()
        var noNamespace = LayerShellOutsideCatcher(area: OutsideArea())
        var sent = noNamespace.reconcile(overlayReady: true, closing: false, output: 0, protocolsAvailable: true, wire: &wire)
        #expect(!sent)
        var noProtocols = LayerShellOutsideCatcher(namespace: "n", area: OutsideArea())
        sent = noProtocols.reconcile(overlayReady: true, closing: false, output: 0, protocolsAvailable: false, wire: &wire)
        #expect(!sent)
        #expect(wire.calls.isEmpty)

        var failing = RecordingWire(failCreate: true)
        var c = LayerShellOutsideCatcher(namespace: "n", area: OutsideArea())
        _ = c.reconcile(overlayReady: true, closing: false, output: 2, protocolsAvailable: true, wire: &failing)
        #expect(failing.calls == [.create(2, "n"), .destroy])
        #expect(c.lifecycle == .inactive)

        var closed = RecordingWire()
        var d = LayerShellOutsideCatcher(namespace: "n", area: OutsideArea())
        _ = d.reconcile(overlayReady: true, closing: false, output: 2, protocolsAvailable: true, wire: &closed)
        let closedSent = d.catcherClosed(wire: &closed)
        #expect(closedSent)
        #expect(d.desired == nil)
        let again = d.reconcile(overlayReady: true, closing: false, output: 2, protocolsAvailable: true, wire: &closed)
        #expect(!again)
    }

    @Test("ConfiguredOverlay.outside and OverlayHandle.setOutside store namespace, area and callback")
    func outsideAPI() {
        let spec = OverlaySpec<Int>(name: "menu", size: Vec2(200, 100), makeState: { 0 }, view: { _, _ in el() })
        let configured = ConfiguredOverlay(spec: spec).outside("rune-menu") { state, button, tx in
            state += button == .primary ? 1 : 10
            tx.setShell(.close)
        }
        #expect(configured.options.outsideNamespace == "rune-menu")
        #expect(configured.onOutsidePress != nil)
        let handle = configured.makeHandle()
        handle.setOutside(OutsideArea(holes: [[0, 0, 10, 10]]))
        #expect(handle.outsideArea == OutsideArea(holes: [[0, 0, 10, 10]]))
        let delivered = handle.deliverOutsidePress(.secondary)
        #expect(delivered)
        #expect(handle.runtime.state == 10)
        handle.setOutside(nil)
        #expect(handle.outsideArea == nil)

        let plain = ConfiguredOverlay(spec: spec).makeHandle()
        let plainDelivered = plain.deliverOutsidePress(.primary)
        #expect(!plainDelivered)
        #expect(OverlayCapabilities().outside == .unsupported)
    }
}
