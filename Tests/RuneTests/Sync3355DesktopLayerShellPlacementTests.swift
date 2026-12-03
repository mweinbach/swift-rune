import Foundation
import RuneMotion
import Testing
@testable import Rune

/// Ports of upstream `layer_shell_machine/placement_tests.rs`, `overlay/wayland_layer_tests.rs`,
/// `overlay/placement_tests.rs` (AtPointer), and `wayland/pointer_tests.rs` (`68ec9b5e6`, `ae992b12f`).
@Suite("Sync3355DesktopLayerShellPlacementTests")
struct Sync3355DesktopLayerShellPlacementTests {
    typealias P = OverlayGeometry.Placement
    typealias Anchor = LayerShellPlacement.Anchor
    typealias M = LayerShellPlacement.Margins

    private func spec(_ w: Float, _ h: Float) -> P {
        P(size: Vec2(w, h), edge: .top, margin: 0, align: .center, inset: 0)
    }

    // MARK: - placement_tests.rs

    @Test("AtPointer clamps margins at all four edges and pins oversized overlays")
    func atPointerClamps() {
        let at = spec(300, 200)
        let area: (Float, Float)? = (1920, 1080)

        let mid = LayerShellPlacement.compute(at: at, placement: .atPointer(offset: Vec2(8, 12)), outputArea: area, pointerAnchor: (500, 400))
        #expect(mid.anchor == .topLeft)
        #expect(mid.width == 300 && mid.height == 200)
        #expect(mid.margins == M(412, 0, 0, 508))
        #expect(mid.exclusiveZone == 0)
        #expect(mid.origin == Vec2(508, 412))

        let tl = LayerShellPlacement.compute(at: at, placement: .atPointer(offset: Vec2(-40, -30)), outputArea: area, pointerAnchor: (10, 5))
        #expect(tl.margins == .zero)
        #expect(tl.origin == Vec2(0, 0))

        let br = LayerShellPlacement.compute(at: at, placement: .atPointer(offset: Vec2(16, 16)), outputArea: area, pointerAnchor: (1850, 1020))
        #expect(br.margins == M(880, 0, 0, 1620))
        #expect(br.origin == Vec2(1620, 880))

        let huge = LayerShellPlacement.compute(at: spec(2400, 1400), placement: .atPointer(offset: Vec2(10, 10)), outputArea: area, pointerAnchor: (900, 500))
        #expect(huge.margins == .zero)
        #expect(huge.origin == Vec2(0, 0))
    }

    @Test("AtPointer without a known pointer centers; unknown area floors margins at zero")
    func atPointerCentersAndFloors() {
        let at = spec(240, 120)
        let centered = LayerShellPlacement.compute(at: at, placement: .atPointer(offset: Vec2(8, 8)), outputArea: (1600, 900), pointerAnchor: nil)
        #expect(centered.anchor == .none)
        #expect(centered.margins == .zero)
        #expect(centered.origin == Vec2(680, 390))

        let nanPtr = LayerShellPlacement.compute(at: at, placement: .atPointer(offset: Vec2(8, 8)), outputArea: (1600, 900), pointerAnchor: (.nan, 10))
        #expect(nanPtr.anchor == .none)
        #expect(nanPtr.margins == .zero)

        let noArea = LayerShellPlacement.compute(at: at, placement: .atPointer(offset: Vec2(-50, 12)), outputArea: nil, pointerAnchor: (20, 300))
        #expect(noArea.anchor == .topLeft)
        #expect(noArea.margins == M(312, 0, 0, 0))
        #expect(noArea.origin == Vec2(0, 312))
    }

    @Test("FullScreen, Rect and Edge keep their layer geometry and origins")
    func fullRectEdge() {
        let at = P(size: Vec2(300, 80), edge: .bottom, margin: 24, align: .end, inset: 12)
        let area: (Float, Float)? = (1920, 1080)

        let full = LayerShellPlacement.compute(at: at, placement: .fullDisplay, outputArea: area, pointerAnchor: nil)
        #expect(full.width == 0 && full.height == 0)
        #expect(full.anchor == .all)
        #expect(full.exclusiveZone == -1)
        #expect(full.origin == Vec2(0, 0))

        let rect = LayerShellPlacement.compute(at: at, placement: .rect(MotionRect(left: 100.4, top: 50.6, right: 400.4, bottom: 130.6)), outputArea: area, pointerAnchor: nil)
        #expect(rect.anchor == .topLeft)
        #expect(rect.margins == M(51, 0, 0, 100))
        #expect(rect.origin == Vec2(100, 51))

        let edge = LayerShellPlacement.compute(at: at, placement: nil, outputArea: area, pointerAnchor: nil)
        #expect(edge.anchor == Anchor(top: false, bottom: true, left: false, right: true))
        #expect(edge.margins == M(0, 12, 24, 0))
        #expect(edge.origin == Vec2(1608, 976))
        #expect(edge.anchor.gtkMask == 2 | 8)
    }

    @Test("Spanned bars and docks zero the stretched axis and set anchors, margins and exclusive zone")
    func spannedBarsAndDocks() {
        let area: (Float, Float)? = (1920, 1080)
        let bar = WaylandLayerConfig(layer: .top, exclusiveZone: .reserve(36), spanEdge: true)

        let top = LayerShellPlacement.computeWith(
            at: P(size: Vec2(800, 36), edge: .top, margin: 4, align: .center, inset: 12),
            placement: nil, layer: bar, outputArea: area, pointerAnchor: nil)
        #expect(top.width == 0 && top.height == 36)
        #expect(top.anchor == Anchor(top: true, bottom: false, left: true, right: true))
        #expect(top.margins == M(4, 12, 0, 12))
        #expect(top.exclusiveZone == 36)
        #expect(top.origin == Vec2(12, 4))

        var cfg = bar
        cfg.exclusiveZone = .reserve(44)
        let bottom = LayerShellPlacement.computeWith(
            at: P(size: Vec2(800, 44), edge: .bottom, margin: 0, align: .center, inset: 0),
            placement: nil, layer: cfg, outputArea: area, pointerAnchor: nil)
        #expect(bottom.width == 0 && bottom.height == 44)
        #expect(bottom.anchor == Anchor(top: false, bottom: true, left: true, right: true))
        #expect(bottom.margins == .zero)
        #expect(bottom.exclusiveZone == 44)
        #expect(bottom.origin == Vec2(0, 1036))

        cfg.exclusiveZone = .reserve(56)
        let left = LayerShellPlacement.computeWith(
            at: P(size: Vec2(56, 600), edge: .left, margin: 0, align: .start, inset: 8),
            placement: nil, layer: cfg, outputArea: area, pointerAnchor: nil)
        #expect(left.width == 56 && left.height == 0)
        #expect(left.anchor == Anchor(top: true, bottom: true, left: true, right: false))
        #expect(left.margins == M(8, 0, 8, 0))
        #expect(left.exclusiveZone == 56)
        #expect(left.origin == Vec2(0, 8))

        let right = LayerShellPlacement.computeWith(
            at: P(size: Vec2(56, 600), edge: .right, margin: 6, align: .end, inset: 10),
            placement: nil, layer: cfg, outputArea: area, pointerAnchor: nil)
        #expect(right.width == 56 && right.height == 0)
        #expect(right.anchor == Anchor(top: true, bottom: true, left: false, right: true))
        #expect(right.margins == M(10, 6, 10, 0))
        #expect(right.exclusiveZone == 56)
        #expect(right.origin == Vec2(1858, 10))
    }

    @Test("Ignore and None override defaults; zero non-stretched size clamps to one; v2+ updates layer live")
    func exclusiveOverridesAndLiveLayer() {
        let island = LayerShellPlacement.computeWith(
            at: P(size: Vec2(0, 0), edge: .top, margin: 0, align: .center, inset: 0), placement: nil,
            layer: WaylandLayerConfig(layer: .overlay, exclusiveZone: .ignore, spanEdge: false),
            outputArea: (1920, 1080), pointerAnchor: nil)
        #expect(island.exclusiveZone == -1)
        #expect(island.width == 1 && island.height == 1)

        let fullRespect = LayerShellPlacement.computeWith(
            at: spec(100, 100), placement: .fullDisplay,
            layer: WaylandLayerConfig(layer: .top, exclusiveZone: .none, spanEdge: false),
            outputArea: (1920, 1080), pointerAnchor: nil)
        #expect(fullRespect.exclusiveZone == 0)
        #expect(fullRespect.width == 0 && fullRespect.height == 0)
        #expect(fullRespect.anchor == .all)

        #expect(!LayerShellPlacement.supportsLiveLayerChange(layerSurfaceVersion: 1))
        #expect(LayerShellPlacement.supportsLiveLayerChange(layerSurfaceVersion: 2))
        #expect(LayerShellPlacement.supportsLiveLayerChange(layerSurfaceVersion: 4))
        #expect(WaylandLayer.background.rawValue == 0 && WaylandLayer.overlay.rawValue == 3)
        #expect(WaylandLayerConfig() == WaylandLayerConfig(layer: .overlay, exclusiveZone: .auto, spanEdge: false))
    }

    // MARK: - wayland_layer_tests.rs

    @Test("ExclusiveZone resolves auto/none/reserve/ignore and converts raw values")
    func exclusiveZoneResolve() {
        let edge: OverlayPlacement? = .edgeAligned(.top, margin: 0, align: .center, inset: 0)
        let rect: OverlayPlacement? = .rect(MotionRect(left: 10, top: 10, right: 210, bottom: 50))
        let ptr: OverlayPlacement? = .atPointer(offset: .zero)
        let full: OverlayPlacement? = .fullDisplay

        #expect(ExclusiveZone.auto.resolve(nil) == 0)
        #expect(ExclusiveZone.auto.resolve(edge) == 0)
        #expect(ExclusiveZone.auto.resolve(rect) == 0)
        #expect(ExclusiveZone.auto.resolve(ptr) == 0)
        #expect(ExclusiveZone.auto.resolve(full) == -1)
        #expect(LayerShellExclusiveZone.value(for: full) == -1)
        #expect(LayerShellExclusiveZone.value(for: ptr) == 0)

        #expect(ExclusiveZone.none.resolve(full) == 0)
        #expect(ExclusiveZone.none.resolve(edge) == 0)

        #expect(ExclusiveZone.reserve(36).resolve(edge) == 36)
        #expect(ExclusiveZone.reserve(0).resolve(edge) == 0)
        #expect(ExclusiveZone.reserve(UInt32.max).resolve(edge) == Int32.max)

        for p in [nil, edge, rect, ptr] { #expect(ExclusiveZone.ignore.resolve(p) == -1) }

        #expect(ExclusiveZone(raw: -1) == .ignore)
        #expect(ExclusiveZone(raw: -42) == .ignore)
        #expect(ExclusiveZone(raw: 0) == ExclusiveZone.none)
        #expect(ExclusiveZone.fromRaw(44) == .reserve(44))
    }

    @Test("Compositor-sized axes strip only stretched axes from content sizing")
    func compositorSizedAxes() {
        let topBar = CompositorSizedAxes.forPlacement(edge: .top, placement: nil, spanEdge: true)
        let bottomBar = CompositorSizedAxes.forPlacement(edge: .top, placement: .edgeAligned(.bottom, margin: 0, align: .center, inset: 0), spanEdge: true)
        let leftDock = CompositorSizedAxes.forPlacement(edge: .left, placement: nil, spanEdge: true)
        let rightDock = CompositorSizedAxes.forPlacement(edge: .right, placement: nil, spanEdge: true)
        let fullscreen = CompositorSizedAxes.forPlacement(edge: .top, placement: .fullDisplay, spanEdge: false)
        let rectSpan = CompositorSizedAxes.forPlacement(edge: .top, placement: .rect(MotionRect(left: 0, top: 0, right: 200, bottom: 40)), spanEdge: true)
        let unstretched = CompositorSizedAxes.forPlacement(edge: .top, placement: nil, spanEdge: false)

        #expect(topBar == .widthAxis)
        #expect(bottomBar == .widthAxis)
        #expect(leftDock == .heightAxis)
        #expect(rightDock == .heightAxis)
        #expect(fullscreen == .both)
        #expect(rectSpan == CompositorSizedAxes.none)
        #expect(unstretched == CompositorSizedAxes.none)

        #expect(ContentSizing.fit.withoutCompositorAxes(topBar) == .fitHeight)
        #expect(ContentSizing.fitHeight.withoutCompositorAxes(topBar) == .fitHeight)
        #expect(ContentSizing.fitWidth.withoutCompositorAxes(topBar) == .fixed)
        #expect(ContentSizing.fixed.withoutCompositorAxes(topBar) == .fixed)

        #expect(ContentSizing.fit.withoutCompositorAxes(leftDock) == .fitWidth)
        #expect(ContentSizing.fitWidth.withoutCompositorAxes(leftDock) == .fitWidth)
        #expect(ContentSizing.fitHeight.withoutCompositorAxes(leftDock) == .fixed)

        for mode in [ContentSizing.fixed, .fit, .fitHeight, .fitWidth] {
            #expect(mode.withoutCompositorAxes(fullscreen) == .fixed)
            #expect(mode.withoutCompositorAxes(unstretched) == mode)
        }
    }

    @Test("Stretched base size prefers live size, then output span minus insets")
    func stretchedBaseSize() {
        func eq(_ a: (Float, Float), _ b: (Float, Float)) -> Bool { a.0 == b.0 && a.1 == b.1 }
        #expect(eq(WaylandLayerSizing.stretchedBaseSize(stretched: .widthAxis, canvasSize: (200, 44), liveSize: nil, area: (1920, 1080), inset: 16), (1888, 44)))
        #expect(eq(WaylandLayerSizing.stretchedBaseSize(stretched: .widthAxis, canvasSize: (200, 44), liveSize: (1600, 44), area: (1920, 1080), inset: 16), (1600, 44)))
        #expect(eq(WaylandLayerSizing.stretchedBaseSize(stretched: .heightAxis, canvasSize: (56, 200), liveSize: nil, area: (1920, 1080), inset: 10), (56, 1060)))
        #expect(eq(WaylandLayerSizing.stretchedBaseSize(stretched: .widthAxis, canvasSize: (0, 40), liveSize: nil, area: nil, inset: 0), (1, 40)))
    }

    @Test("Handle queues layer, exclusive zone and span edge; only v1 layer changes or display changes recreate")
    func handleRequestsAndRecreate() {
        let spec = OverlaySpec<Int>(name: "bar", size: Vec2(400, 36), makeState: { 0 }, view: { _, _ in el() })
        let configured = ConfiguredOverlay(spec: spec)
            .waylandLayer(.top)
            .exclusiveZone(.reserve(32))
            .spanEdge(true)
            .sizing(.fit)
        #expect(configured.options.waylandLayer == WaylandLayerConfig(layer: .top, exclusiveZone: .reserve(32), spanEdge: true))
        #expect(configured.options.effectiveSizingMode(edge: .top) == .fitHeight)
        #expect(configured.options.effectiveSizingMode(edge: .left) == .fitWidth)

        let handle = configured.makeHandle()
        handle.setWaylandLayer(.bottom)
        handle.setExclusiveZone(.ignore)
        handle.setSpanEdge(false)
        #expect(handle.waylandLayerConfig == WaylandLayerConfig(layer: .bottom, exclusiveZone: .ignore, spanEdge: false))
        #expect(handle.options.effectiveSizingMode(edge: .top) == .fit)

        let primary = DisplayTarget.primary
        #expect(!WaylandLayerSizing.shouldRecreateLayer(currentDisplay: primary, currentLayer: .overlay, supportsSetLayer: true, requestedDisplay: nil, requestedLayer: .top, isLayer: true))
        #expect(WaylandLayerSizing.shouldRecreateLayer(currentDisplay: primary, currentLayer: .overlay, supportsSetLayer: false, requestedDisplay: nil, requestedLayer: .top, isLayer: true))
        #expect(!WaylandLayerSizing.shouldRecreateLayer(currentDisplay: primary, currentLayer: .top, supportsSetLayer: false, requestedDisplay: nil, requestedLayer: .top, isLayer: true))
        #expect(!WaylandLayerSizing.shouldRecreateLayer(currentDisplay: primary, currentLayer: .overlay, supportsSetLayer: false, requestedDisplay: nil, requestedLayer: .top, isLayer: false))
        #expect(WaylandLayerSizing.shouldRecreateLayer(currentDisplay: primary, currentLayer: .top, supportsSetLayer: true, requestedDisplay: .underPointer, requestedLayer: nil, isLayer: true))
        #expect(!WaylandLayerSizing.shouldRecreateLayer(currentDisplay: primary, currentLayer: .top, supportsSetLayer: false, requestedDisplay: nil, requestedLayer: nil, isLayer: true))
    }

    @Test("Left and right screen edges place cross-platform local rects")
    func leftRightLocalRects() {
        let area = Vec2(1920, 1080)
        let leftCenter = P(size: Vec2(56, 300), edge: .left, margin: 10, align: .center, inset: 0)
        #expect(OverlayGeometry.localRect(at: leftCenter, placement: nil, area: area) == [10, 390, 56, 300])
        let rightEnd = P(size: Vec2(56, 300), edge: .right, margin: 12, align: .end, inset: 20)
        #expect(OverlayGeometry.localRect(at: rightEnd, placement: nil, area: area) == [1852, 760, 56, 300])
        let leftStart: OverlayPlacement = .edgeAligned(.left, margin: 4, align: .start, inset: 8)
        #expect(OverlayGeometry.localRect(at: leftCenter, placement: leftStart, area: area) == [4, 8, 56, 300])
        // Top/bottom stay unchanged.
        let top = P(size: Vec2(200, 40), edge: .top, margin: 8, align: .end, inset: 16)
        #expect(OverlayGeometry.localRect(at: top, placement: nil, area: area) == [1704, 8, 200, 40])
    }

    @Test("Inset for placement reads edge inset, spec inset, else zero")
    func insetForPlacement() {
        let at = P(size: Vec2(10, 10), edge: .top, margin: 0, align: .start, inset: 7)
        #expect(WaylandLayerSizing.insetForPlacement(at: at, placement: nil) == 7)
        #expect(WaylandLayerSizing.insetForPlacement(at: at, placement: .edgeAligned(.top, margin: 0, align: .start, inset: 3)) == 3)
        #expect(WaylandLayerSizing.insetForPlacement(at: at, placement: .fullDisplay) == 0)
        #expect(WaylandLayerSizing.insetForPlacement(at: at, placement: .atPointer(offset: .zero)) == 0)
    }

    // MARK: - overlay/placement_tests.rs + options.rs (AtPointer)

    @Test("AtPointer clamps to work-area edges and centers when the pointer is missing or off-display")
    func atPointerWorkArea() {
        let display: (origin: (Int32, Int32), size: (UInt32, UInt32)) = ((-1920, 0), (1920, 1080))
        let work: (origin: (Int32, Int32), size: (UInt32, UInt32)) = ((-1860, 0), (1860, 1032))
        let size: (Float, Float) = (200, 100)
        let offset = Vec2(10, 12)
        func at(_ p: (Int32, Int32)?, _ off: Vec2 = Vec2(10, 12)) -> (Int32, Int32) {
            OverlayGeometry.atPointerPosition(display: display, workArea: work, scale: 1.5, size: size, offset: off, pointer: p)
        }
        func px(_ v: Double) -> Int32 { Int32((v * 1.5).rounded()) }

        var r = at((-1410, 300))
        #expect(r.0 == -1860 + px(310) && r.1 == px(212))
        r = at((-20, 1020))
        #expect(r.0 == -1860 + px(1040) && r.1 == px(588))
        r = at((-1900, 150), .zero)
        #expect(r.0 == -1860 && r.1 == 150)
        let centered = (-1860 + px(520), px(294))
        r = at((500, 500))
        #expect(r.0 == centered.0 && r.1 == centered.1)
        r = at(nil)
        #expect(r.0 == centered.0 && r.1 == centered.1)
        _ = offset
    }

    @Test("clampAtPointer and localRectWithPointer place, clamp and center")
    func clampAtPointerRects() {
        let p = OverlayGeometry.clampAtPointer(size: (100, 50), offset: Vec2(5, 5), pointer: (10, 10), area: (800, 600))
        #expect(p.0 == 15 && p.1 == 15)
        let c = OverlayGeometry.clampAtPointer(size: (100, 50), offset: Vec2(5, 5), pointer: nil, area: (800, 600))
        #expect(c.0 == 350 && c.1 == 275)
        let n = OverlayGeometry.clampAtPointer(size: (.nan, 50), offset: Vec2(.nan, 0), pointer: (10, 10), area: (-1, 600))
        #expect(n.0 == 0 && n.1 == 10)

        let at = spec(100, 50)
        let place: OverlayPlacement = .atPointer(offset: Vec2(0, 0))
        #expect(OverlayGeometry.localRectWithPointer(at: at, placement: place, area: Vec2(800, 600), pointer: (790, 590)) == [700, 550, 100, 50])
        #expect(OverlayGeometry.localRect(at: at, placement: place, area: Vec2(800, 600)) == [350, 275, 100, 50])
        #expect(OverlayGeometry.localRectForPointer(at: at, placement: place, area: Vec2(800, 600), sizing: .fit, pointer: (0, 0)) == [0, 0, 100, 50])
        let target = OverlaySizing.targetAreaPx(placement: place, displaySize: (100, 100), workAreaSize: (90, 90))
        #expect(target.0 == 90 && target.1 == 90)

        let inside = OverlayGeometry.pointerInWorkArea(display: ((0, 0), (200, 100)), workArea: ((20, 0), (180, 100)), scale: 2, pointer: (60, 40))
        #expect(inside?.0 == 20 && inside?.1 == 20)
        #expect(OverlayGeometry.pointerInWorkArea(display: ((0, 0), (200, 100)), workArea: ((20, 0), (180, 100)), scale: 2, pointer: (200, 40)) == nil)
    }

    // MARK: - wayland/pointer_tests.rs

    @Test("Pointer enter and motion track output and clear stale coordinates on output switch")
    func pointerTracking() {
        var t = WaylandPointerTracker()
        #expect(t.lastPointer == nil)
        t.recordPointerEnter(10)
        #expect(t.lastPointer == WaylandPointerSnapshot(outputId: 10, position: nil))
        #expect(t.pointerPosition(for: 10) == nil)

        t.recordPointerMotion(10, position: (320.5, 180.25))
        #expect(t.pointerPosition(for: 10)?.0 == 320.5 && t.pointerPosition(for: 10)?.1 == 180.25)
        #expect(t.pointerPosition(for: 20) == nil)
        #expect(t.pointerPosition(for: nil)?.0 == 320.5)

        t.recordPointerEnter(10)
        #expect(t.pointerPosition(for: 10)?.0 == 320.5)

        t.recordPointerEnter(20)
        #expect(t.lastPointer == WaylandPointerSnapshot(outputId: 20, position: nil))
        #expect(t.pointerPosition(for: 20) == nil)

        t.recordPointerMotion(30, position: (.nan, 12))
        #expect(t.lastPointer == WaylandPointerSnapshot(outputId: 30, position: nil))
    }

    @Test("Fallback order is tracked pointer, focused window, primary, then first")
    func pointerFallbackOrder() {
        var t = WaylandPointerTracker()
        let outputs: [UInt32] = [10, 20, 30]
        #expect(t.resolveOutput(outputs, primary: 30) == 30)
        #expect(t.chooseOutputIndex(outputs, primaryIndex: 2) == 2)
        #expect(t.resolveOutput(outputs, primary: nil) == nil)
        #expect(t.chooseOutputIndex(outputs, primaryIndex: nil) == 0)
        #expect(t.chooseOutputIndex([], primaryIndex: nil) == nil)

        t.recordFocus(WaylandFocusOwner(1), focused: true, outputId: 20)
        #expect(t.resolveOutput(outputs, primary: 30) == 20)
        #expect(t.chooseOutputIndex(outputs, primaryIndex: 2) == 1)

        t.recordPointerMotion(10, position: (100, 50))
        #expect(t.resolveOutput(outputs, primary: 30) == 10)
        #expect(t.chooseOutputIndex(outputs, primaryIndex: 2) == 0)

        #expect(t.resolveOutput([20, 30], primary: 30) == 20)
        #expect(t.chooseOutputIndex([20, 30], primaryIndex: 1) == 0)
        #expect(t.resolveOutput([30], primary: 30) == 30)
        #expect(t.chooseOutputIndex([30], primaryIndex: 0) == 0)
        #expect(t.resolveOutput([40], primary: 30) == nil)
        #expect(t.chooseOutputIndex([40], primaryIndex: nil) == 0)
    }

    @Test("Multi-window focus ownership and monitor moves do not clobber the active window")
    func focusOwnership() {
        var t = WaylandPointerTracker()
        let a = WaylandFocusOwner(101), b = WaylandFocusOwner(202)
        t.recordFocus(a, focused: true, outputId: 5)
        #expect(t.focusedOutput == 5)
        t.recordFocus(b, focused: true, outputId: 7)
        t.recordFocus(a, focused: false, outputId: nil)
        #expect(t.focusedOutput == 7)
        t.updateFocusedOutput(a, outputId: 9)
        #expect(t.focusedOutput == 7)
        t.updateFocusedOutput(b, outputId: 11)
        #expect(t.focusedOutput == 11)
        t.clearFocus(b)
        #expect(t.focusedOutput == nil)
    }

    @Test("Global store isolates displays and resolves multi-monitor outputs")
    func globalStore() {
        let da: UInt = 0xDEAD_BEEF_0001, db: UInt = 0xDEAD_BEEF_0002
        WaylandPointerTrackers.clearDisplay(da)
        WaylandPointerTrackers.clearDisplay(db)
        WaylandPointerTrackers.recordPointerMotion(display: da, outputId: 7, position: (640, 360))
        WaylandPointerTrackers.recordFocus(display: db, owner: WaylandFocusOwner(1), focused: true, outputId: 9)

        #expect(WaylandPointerTrackers.resolveUnderPointerOutput(display: da, connected: [5, 7, 9], primary: 5) == 7)
        #expect(WaylandPointerTrackers.chooseUnderPointerIndex(display: da, connected: [5, 7, 9], primaryIndex: 0) == 1)
        #expect(WaylandPointerTrackers.pointerPosition(display: da, outputId: 7)?.0 == 640)
        #expect(WaylandPointerTrackers.pointerPosition(display: da, outputId: 9) == nil)

        #expect(WaylandPointerTrackers.resolveUnderPointerOutput(display: db, connected: [5, 7, 9], primary: 5) == 9)
        #expect(WaylandPointerTrackers.chooseUnderPointerIndex(display: db, connected: [5, 7, 9], primaryIndex: 0) == 2)
        #expect(WaylandPointerTrackers.pointerPosition(display: db, outputId: 9) == nil)

        #expect(WaylandPointerTrackers.resolveUnderPointerOutput(display: nil, connected: [5, 7], primary: 7) == 7)
        #expect(WaylandPointerTrackers.chooseUnderPointerIndex(display: nil, connected: [5, 7], primaryIndex: 1) == 1)
        #expect(WaylandPointerTrackers.chooseUnderPointerIndex(display: nil, connected: [5, 7], primaryIndex: nil) == 0)
        WaylandPointerTrackers.clearDisplay(da)
        WaylandPointerTrackers.clearDisplay(db)
    }

    @Test("Wayland under-pointer tracks pointer output and falls back to focused then primary")
    func underPointerFallbacks() {
        let outputs: [UInt32] = [11, 22, 33]
        var t = WaylandPointerTracker()
        #expect(t.resolveOutput(outputs, primary: 33) == 33)
        #expect(t.resolveOutput(outputs, primary: nil) == nil)
        t.recordFocus(WaylandFocusOwner(1), focused: true, outputId: 22)
        #expect(t.resolveOutput(outputs, primary: 33) == 22)
        #expect(t.chooseOutputIndex(outputs, primaryIndex: 2) == 1)
        t.recordPointerMotion(11, position: (480, 260))
        #expect(t.resolveOutput(outputs, primary: 33) == 11)
        #expect(t.pointerPosition(for: 11)?.0 == 480 && t.pointerPosition(for: 11)?.1 == 260)
        #expect(t.pointerPosition(for: 22) == nil)
        #expect(t.resolveOutput([22, 33], primary: 33) == 22)
        #expect(t.resolveOutput([33], primary: 33) == 33)
    }
}
