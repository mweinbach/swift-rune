// SPDX-License-Identifier: MIT
// Rust #6581 overlay placement, panel geometry and live switching.
import RuneMotion
import Testing
@testable import Rune

@Suite("Overlay cursor edge policy")
struct OverlayPointerEdgeTests {
    let offset = Vec2(16, 16)
    let card = OverlayGeometry.Placement(size: Vec2(200, 100))

    @Test func fourCornersAndIndependentAxes() {
        func origin(_ policy: PointerEdgePolicy, _ p: (Float, Float)?,
                    offset: Vec2 = Vec2(16, 16), size: (Float, Float) = (200, 100)) -> Vec2 {
            let (x, y) = OverlayGeometry.placeAtPointer(size: size, offset: offset, pointer: p,
                                                        area: (1000, 600), policy: policy)
            return Vec2(x, y)
        }
        for policy in [PointerEdgePolicy.clamp, .flip, .allowOverflow] {
            #expect(origin(policy, nil) == Vec2(400, 250))
            #expect(origin(policy, (.nan, 10)) == Vec2(400, 250))
            #expect(origin(policy, (10, 10)) == Vec2(26, 26))
            #expect(origin(policy, (10, 10), offset: Vec2(.nan, .infinity)) == Vec2(10, 10))
        }
        for (p, clamp, flip, overflow) in [
            (Vec2(900, 10), Vec2(800, 26), Vec2(684, 26), Vec2(916, 26)),
            (Vec2(10, 540), Vec2(26, 500), Vec2(26, 424), Vec2(26, 556)),
            (Vec2(900, 540), Vec2(800, 500), Vec2(684, 424), Vec2(916, 556)),
        ] {
            #expect(origin(.clamp, (p.x, p.y)) == clamp)
            #expect(origin(.flip, (p.x, p.y)) == flip)
            #expect(origin(.allowOverflow, (p.x, p.y)) == overflow)
        }
        #expect(origin(.flip, (900, 550), offset: .zero) == Vec2(700, 450))
        #expect(origin(.flip, (100, 60), offset: Vec2(-216, -116)) == Vec2(116, 76))
        #expect(origin(.flip, (20, 20), offset: Vec2(-100, -50)) == .zero)
        #expect(origin(.allowOverflow, (20, 20), offset: Vec2(-100, -50)) == Vec2(-80, -30))
        #expect(origin(.flip, (500, 300), size: (1400, 900)) == .zero)
        #expect(origin(.clamp, (500, 300), size: (1400, 900)) == .zero)
        #expect(origin(.allowOverflow, (500, 300), size: (1400, 900)) == Vec2(516, 316))
    }

    @Test func windowsUsesMatchingPlacementAndFitBounds() {
        let display: ((Int32, Int32), (UInt32, UInt32)) = ((0, 0), (1920, 1080))
        let work: ((Int32, Int32), (UInt32, UInt32)) = ((0, 0), (1920, 1032))
        let follow = OverlayPlacement.followPointer(offset: Vec2(10, 12))
        func position(_ placement: OverlayPlacement, _ p: (Int32, Int32), _ policy: PointerEdgePolicy) -> SIMD2<Int32> {
            let r = OverlayGeometry.physicalFrame(display: display, workArea: work, scale: 1, at: card,
                                                   placement: placement, pointer: p, policy: policy)
            return SIMD2(r.x, r.y)
        }
        for placement in [follow, .atPointer(offset: Vec2(10, 12))] {
            #expect(position(placement, (500, 960), .clamp) == SIMD2(510, 932))
            #expect(position(placement, (500, 960), .flip) == SIMD2(510, 848))
            #expect(position(placement, (500, 960), .allowOverflow) == SIMD2(510, 972))
            #expect(position(placement, (500, 1060), .allowOverflow) == SIMD2(510, 1072))
            for policy in [PointerEdgePolicy.clamp, .flip, .allowOverflow] {
                let fit = OverlaySizing.targetAreaPx(placement: placement, displaySize: display.1,
                                                      workAreaSize: work.1, policy: policy)
                #expect(fit.1 == (policy == .allowOverflow ? 1080 : 1032))
            }
        }
        #expect(position(follow, (2400, 300), .clamp) == SIMD2(1720, 312))
        #expect(position(follow, (2400, 300), .flip) == SIMD2(1720, 312))
        #expect(position(follow, (2400, 300), .allowOverflow) == SIMD2(1930, 312))
        #expect(position(.edge(.bottom, margin: 4), (500, 1060), .allowOverflow) == SIMD2(860, 928))
    }

    @Test func overflowDoesNotMoveThePinnedAnchorToThePanelsNewMonitor() {
        let left = DisplayInfo(id: .init(native: .windows(7)), size: (1000, 600), scale: 1)
        let right = DisplayInfo(id: .init(native: .windows(9)), position: (1000, 0),
                                size: (1000, 600), scale: 1, primary: false)
        let a = PointerIntRect(0, 0, 1000, 600)
        let b = PointerIntRect(1000, 0, 2000, 600)
        func resolve(_ displays: [DisplayInfo], _ bounds: [PointerIntRect],
                     follow: Bool = false, anchored: Bool = true) -> Int? {
            OverlayGeometry.resolveLiveDisplayIndex(displays, bounds: bounds, anchor: left,
                followPointer: follow, pointerAnchored: anchored,
                windowCenter: (1106, 150), sampled: (1400, 250))
        }
        #expect(resolve([left, right], [a, b]) == 0)
        #expect(resolve([right, left], [b, a]) == 1)
        #expect(resolve([left, right], [a, b], follow: true) == 1)
        #expect(resolve([left, right], [a, b], anchored: false) == 1)
        #expect(resolve([right], [b]) == 0)
        #expect(resolve([], []) == nil)
    }

    @Test func layerShellMarginsPreserveSignedOffsetsBeforeOutputIsKnown() {
        func layer(_ target: OverlayPlacement, _ policy: PointerEdgePolicy,
                   _ area: (Float, Float)?, _ pointer: (Float, Float)?) -> LayerShellPlacement.Geometry {
            LayerShellPlacement.computeWith(at: card, placement: target, layer: WaylandLayerConfig(),
                                            outputArea: area, pointerAnchor: pointer, policy: policy)
        }
        let area: (Float, Float) = (1000, 600)
        for target in [OverlayPlacement.followPointer(offset: offset), .atPointer(offset: offset)] {
            #expect(layer(target, .clamp, area, (900, 540)).origin == Vec2(800, 500))
            #expect(layer(target, .flip, area, (900, 540)).origin == Vec2(684, 424))
            #expect(layer(target, .allowOverflow, area, (900, 540)).origin == Vec2(916, 556))
        }
        let negative = OverlayPlacement.atPointer(offset: Vec2(-220, -40))
        #expect(layer(negative, .clamp, nil, (100, 20)).margins == .zero)
        #expect(layer(negative, .flip, nil, (100, 20)).margins == .init(0, 0, 0, 120))
        #expect(layer(negative, .allowOverflow, nil, (100, 20)).margins == .init(-20, 0, 0, -120))
        for policy in [PointerEdgePolicy.clamp, .flip, .allowOverflow] {
            let centered = layer(negative, policy, area, nil)
            #expect(centered.anchor == .none)
            #expect(centered.margins == .zero)
        }
    }

    @Test func xWaylandMapsTrackedOutputsBeforeConvertingLocalPointerPoints() {
        typealias X = XWaylandMonitorSelection
        let monitors = [X.RandrMonitor(bounds: [1250, 0, 2500, 750]),
                        X.RandrMonitor(bounds: [0, 0, 1250, 750], primary: true)]
        func index(_ x: Int32) -> Int? {
            X.trackedMonitor(monitors, outputCount: 2, geometry: SIMD4(x, 0, 1000, 600),
                             scale: 1, xftScale: 1.25)
        }
        #expect(index(1000) == 0)
        #expect(index(0) == 1)
        #expect(index(2000) == nil)
        func position(_ policy: PointerEdgePolicy) -> SIMD4<Int32> {
            let r = XWaylandOverlaySizing.monitorWindowRect(
                bounds: [-1250, 50, 0, 800], at: card,
                placement: .followPointer(offset: offset), sizing: .fixed,
                scale: 1.25, pointer: (900, 540), policy: policy)
            return SIMD4(Int32(r.x), Int32(r.y), Int32(r.width), Int32(r.height))
        }
        #expect(position(.clamp) == [-250, 675, 250, 125])
        #expect(position(.flip) == [-395, 580, 250, 125])
        #expect(position(.allowOverflow) == [-105, 745, 250, 125])
    }

    @Test func appKitUsesBottomUpCoordinatesAndSurvivingScreens() {
        func appKit(_ x: Double, _ y: Double, _ policy: PointerEdgePolicy) -> SIMD2<Double> {
            let p = OverlayGeometry.followAppKitOrigin(screenOrigin: (0, 0), screenSize: (1440, 900),
                size: (200, 80), offset: Vec2(12, 16), pointer: (x, y), policy: policy)
            return SIMD2(p.x, p.y)
        }
        #expect(appKit(1350, 50, .flip) == SIMD2(1138, 66))
        #expect(appKit(1350, 50, .allowOverflow) == SIMD2(1362, -46))
        #expect(appKit(1800, 700, .allowOverflow) == SIMD2(1452, 604))
        #expect(OverlayGeometry.resolveFollowScreenID([1, 2], pinned: 1, panel: 2) == 1)
        #expect(OverlayGeometry.resolveFollowScreenID([2], pinned: 1, panel: 2) == 2)
        #expect(OverlayGeometry.resolveFollowScreenID([1, 2], pinned: nil, panel: 2) == 2)
        #expect(OverlayGeometry.resolveFollowScreenID([1, 2], pinned: 3, panel: 4) == 1)
        #expect(OverlayGeometry.resolveFollowScreenID([], pinned: 1, panel: 2) == nil)
    }

    private func desktop(_ x: Double, _ y: Double) -> VirtualDesktop {
        VirtualDesktop(displays: [
            VirtualDisplay(id: 1, frame: [0, 0, 1000, 600], scale: 1, primary: true),
            VirtualDisplay(id: 2, frame: [1000, 0, 1000, 600], scale: 1),
        ], pointer: (x, y))
    }

    private func badge(_ policy: PointerEdgePolicy, fit: Bool = false) -> ConfiguredOverlay<Bool> {
        var options = OverlayOptions(placement: .followPointer(offset: offset))
        options.display = .underPointer
        options.followPointer = false
        options.input = .none
        options.contentSizing = fit ? .fit : .fixed
        return OverlaySpec(name: "pointer", size: card.size, makeState: { false }) { wide, _ in
            el().key("content").size(wide ? 260 : 120, wide ? 120 : 40)
        }.pointerEdge(policy).configured(options)
    }

    @Test func liveChangesAndSizeUpdatesKeepThePinnedDisplay() {
        let handle = OverlayHandle<Bool>(pending: ())
        handle.connect(badge(.clamp).pointerEdge(.allowOverflow), to: .headlessPool)
        let host = HeadlessOverlay(handle)
        host.prepare(selected: true, area: nil, wake: Waker {})
        host.resolve(desktop(200, 200), at: 0, scale: 1)
        #expect(handle.pointerEdge() == .allowOverflow)
        #expect(host.frame == [216, 216, 200, 100])
        _ = host.runtime.renderFrame(at: 0)
        let commits = host.runtime.commitCount
        _ = host.drain(desktop(990, 200), at: 0.016, scale: 1)
        #expect(host.frame == [1006, 216, 200, 100])
        let other = desktop(1400, 250)
        _ = host.drain(other, at: 0.032, scale: 1)
        #expect(host.frame == [1016, 266, 200, 100])
        for policy in [PointerEdgePolicy.flip, .clamp, .allowOverflow] {
            handle.setPointerEdge(policy)
            #expect(handle.pointerEdge() == policy)
            _ = host.drain(other, at: 0.048, scale: 1)
            #expect(host.frame == [policy == .allowOverflow ? 1016 : 800, 266, 200, 100])
            #expect(host.runtime.commitCount == commits)
        }
        handle.resize(Vec2(180, 80))
        _ = host.drain(other, at: 0.064, scale: 1)
        #expect(host.frame == [1016, 266, 180, 80])
        handle.setDisplay(.underPointer)
        _ = host.drain(other, at: 0.080, scale: 1)
        #expect(host.frame == [1416, 266, 180, 80])
        handle.updateOverlayPosition(.dragStarted)
        handle.updateOverlayPosition(.dragMoved)
        handle.setPointerEdge(.flip)
        _ = host.drain(desktop(960, 580), at: 0.096, scale: 1)
        #expect(host.frame == [1416, 266, 180, 80])
        handle.refollowPointer()
        _ = host.drain(desktop(960, 580), at: 0.112, scale: 1)
        #expect(host.frame == [764, 484, 180, 80])
    }

    @Test func growContentFlipsOnlyTheOverflowingAxis() {
        let handle = OverlayHandle<Bool>(pending: ())
        handle.connect(badge(.flip, fit: true), to: .headlessPool)
        let host = HeadlessOverlay(handle)
        host.prepare(selected: true, area: nil, wake: Waker {})
        let desk = desktop(820, 460)
        host.resolve(desk, at: 0, scale: 1)
        #expect(host.frame == [836, 476, 120, 40])
        handle.update { $0 = true }
        _ = host.drain(desk, at: 0.016, scale: 1)
        #expect(host.frame == [544, 476, 260, 120])
    }

    @Test func deferredBuilderAndCanvasReadTheLatestRequest() {
        let handle = OverlayHandle<Bool>(pending: ())
        #expect(handle.pointerEdge() == .clamp)
        handle.setPointerEdge(.clamp)
        handle.setPointerEdge(.allowOverflow)
        #expect(handle.pointerEdge() == .allowOverflow)
        handle.connect(badge(.flip), to: .canvas)
        #expect(handle.pointerEdge() == .allowOverflow)
        let area = Vec2(1000, 600)
        let p = Vec2(900, 540)
        let first = handle.canvasChanges(canvas: area, pointer: p, scale: 1, at: 0)
        #expect(first.rect == .fromXYWH(916, 556, 200, 100))
        handle.setPointerEdge(.flip)
        let next = handle.canvasChanges(canvas: area, pointer: p, scale: 1, at: 0.016)
        #expect(next.reposition)
        #expect(next.rect == .fromXYWH(684, 424, 200, 100))
        handle.close()
        handle.setPointerEdge(.clamp)
        #expect(handle.pointerEdge() == .flip)
    }
}
