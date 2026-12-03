import XCTest
@testable import Rune
import RuneMotion

/// Upstream `runtime/paint/pixel_snap.rs` + `rigid_snap_tests.rs` deltas: `98a4aa3a1`
/// (`El::paint_contained_self`), `1820cbf81` / `798ef62cd` (rigid anchors and paint-only offset
/// snapping), `e598e8f9b` (offset-snap motion without quantization wobble).
final class Sync3355GraphicsPaintSnapTests: XCTestCase {
    // MARK: - pixel_snap.rs helpers

    func testOffsetDeltaPxSnapsEachAxisToWholeDevicePixels() {
        XCTAssertEqual(PixelSnap.offsetDeltaPx(0.3, scale: 2), 1.0 - 0.6, accuracy: 1e-6)
        XCTAssertEqual(PixelSnap.offsetDeltaPx(-0.3, scale: 2), -1.0 + 0.6, accuracy: 1e-6)
        XCTAssertEqual(PixelSnap.offsetDeltaPx(0.2, scale: 1.25), 0.0 - 0.25, accuracy: 1e-6)
        XCTAssertEqual(PixelSnap.offsetDeltaPx(0.4, scale: 1.25), 1.0 - 0.5, accuracy: 1e-6, "half rounds up")
        XCTAssertEqual(PixelSnap.offsetDeltaPx(0, scale: 2), 0)
        XCTAssertEqual(PixelSnap.offsetDeltaPx(.nan, scale: 2), 0)
        XCTAssertEqual(PixelSnap.offsetDeltaPx(.infinity, scale: 2), 0)
        XCTAssertEqual(PixelSnap.offsetDeltaPx(3, scale: 0), 0)
        XCTAssertEqual(PixelSnap.offsetDeltaPx(3, scale: .infinity), 0)
        for k in 0..<64 {
            let v = Float(k) * 0.173 - 5
            for s: Float in [1, 1.25, 4.0 / 3.0, 1.5, 2] {
                let d = PixelSnap.offsetDeltaPx(v, scale: s)
                XCTAssertLessThanOrEqual(abs(d), 0.5 + 1e-5)
                let snapped = v * s + d
                XCTAssertEqual(snapped, snapped.rounded(), accuracy: 1e-4, "v=\(v) s=\(s)")
            }
        }
    }

    func testOffsetSnapRectQuantizesAfterTheDeltaAndKeepsTheLayoutSize() {
        let s: Float = 2
        // 10.13 + 0.3 offset: (10.43 * 2 + 0.4) lands on 21.26 -> 1/64 grid, width 40.
        let r = PixelSnap.offsetSnapRect(
            exactEdges: SIMD4(10.43, 5.31, 30.43, 15.31),
            dRest: SIMD2(0.4, -0.12),
            localSize: SIMD2(20, 10),
            scale: s
        )
        XCTAssertEqual(r.z - r.x, 40, "width keeps quantize_px(20 * 2) exactly")
        XCTAssertEqual(r.w - r.y, 20, "height keeps quantize_px(10 * 2) exactly")
        for v in [r.x, r.y, r.z, r.w] {
            XCTAssertEqual(v * 64, (v * 64).rounded(), "on the 1/64 grid")
        }
        XCTAssertEqual(r.x, PixelSnap.quantizePx(10.43 * 2 + 0.4))
        // A size that differs from the quantized target by 1/32 or more keeps its own edges.
        let skew = PixelSnap.offsetSnapRect(exactEdges: SIMD4(0, 0, 10.1, 5), dRest: .zero, localSize: SIMD2(10, 5), scale: 1)
        XCTAssertEqual(skew.z, PixelSnap.quantizePx(10.1))
    }

    func testMotionFromPxRestsExactlyOnTheOffsetSnappedRest() {
        let now = SIMD4<Float>(21.265625, 10.5, 61.265625, 30.5)
        let rest = SIMD4<Float>(20.015625, 10.5, 60.015625, 30.5)
        let key = MotionRect(left: 10, top: 5, right: 30, bottom: 15)
        let m = PixelSnap.motionFromPx(now: now, rest: rest, restKey: key, growthRow: false)
        XCTAssertEqual(now - m.by, rest, "r_now - by == r_rest bit for bit")
        XCTAssertEqual(m.rest, SIMD4(10, 5, 30, 15))
        XCTAssertEqual(m.k, 1)
        let grown = PixelSnap.motionFromPx(now: SIMD4(0, 4, 10, 30), rest: SIMD4(0, 2, 10, 20), restKey: key, growthRow: true)
        XCTAssertEqual(grown.by[3], grown.by[1], "a growth row's bottom follows its top")
    }

    func testContainSelfStartsAFreshContainmentRoot() {
        var snap = PixelSnap.Inherit()
        snap.rigid = SIMD2(4, -7.5)
        snap.steady = SIMD2(1, 2)
        snap.contain = SIMD2(3, 3)
        snap.snapPhasePx = 0.25
        snap.offsetSnap = SIMD2(0.4, 0)
        snap.offsetSnapNow = SIMD2(0.1, 0)
        snap.parent = PixelSnap.Parent(rest: .zero, now: .zero, left: .zero)
        snap.containSelf(SIMD2(10.4, 20.8))
        XCTAssertEqual(snap.rigid, SIMD2(10.4, 20.8))
        XCTAssertEqual(snap.steady, SIMD2(10.4, 20.8))
        XCTAssertEqual(snap.contain, SIMD2(10.4, 20.8))
        XCTAssertEqual(snap.snapPhasePx, 0)
        XCTAssertNil(snap.parent, "it drops parent centring")
        XCTAssertEqual(snap.offsetSnap, .zero)
        XCTAssertNil(snap.offsetSnapNow)
        // A nested paintContained replaces the self origin without double counting it.
        snap.containAt(SIMD2(12, 22))
        XCTAssertEqual(snap.rigid, SIMD2(12, 22))
    }

    func testAnAnchoredOverlaySnapsAsOneRigidUnitAtItsGriddedAnchor() {
        let s: Float = 1.25
        let o = PixelSnap.anchorRigidOrigin(100.37, 41.11, scale: s)
        XCTAssertEqual(o.x, Snap.grid(100.37, scale: s))
        XCTAssertEqual(o.y, Snap.grid(41.11, scale: s))
        XCTAssertEqual(PixelSnap.anchorRigidOrigin(.nan, 3, scale: s).y, 3, "non-finite passes through")
        var snap = PixelSnap.Inherit()
        snap.rigid = SIMD2(5, 5)
        snap.contain = SIMD2(2, 2)
        snap.offsetSnap = SIMD2(0.3, 0.3)
        snap.selfOrigin = SIMD2(1, 1)
        snap.layer = 3
        snap.placeAtAnchor(origin: o)
        XCTAssertEqual(snap.rigid, o)
        XCTAssertEqual(snap.contain, .zero)
        XCTAssertEqual(snap.steady, .zero)
        XCTAssertEqual(snap.offsetSnap, .zero)
        XCTAssertEqual(snap.selfOrigin, .zero)
        XCTAssertEqual(snap.layer, 0)
        XCTAssertNil(snap.parent)
        // Every edge of its subtree shares one whole-pixel shift round(o * s).
        let shift = SIMD2<Float>(PixelSnap.roundHalfUp(o.x * s), PixelSnap.roundHalfUp(o.y * s))
        for inset: Float in [0, 3.3, 7.7, 11.1] {
            let r = SIMD4<Float>(o.x * s + inset * s, o.y * s + inset * s, o.x * s + (inset + 9) * s, o.y * s + (inset + 9) * s)
            let out = PixelSnap.snap(r, motion: .zero, rigid: snap.rigidPixels(scale: s), parent: nil) { _, c in c }.0
            XCTAssertEqual(out.x - shift.x, PixelSnap.roundHalfUp(PixelSnap.grid64(inset * s)), "inset \(inset)")
        }
    }

    // MARK: - resolveNodeRigid (`build.rs`)

    func testPaintContainedSelfResolvesAtItsGriddedRestingOrigin() {
        let s: Float = 1.25
        var snap = PixelSnap.Inherit()
        snap.rigid = SIMD2(0, -33.3)
        var input = PixelSnap.NodeRigidInput(canSnap: true)
        input.containSelf = true
        input.rawOrigin = SIMD2(10.37, 20.11)
        let r = PixelSnap.resolveNodeRigid(input, snap: &snap, scale: s)
        let o = SIMD2<Float>(Snap.grid(10.37, scale: s), Snap.grid(20.11, scale: s))
        XCTAssertTrue(r.selfContained)
        XCTAssertTrue(r.ownOffsetSnapped)
        XCTAssertEqual(r.selfOrigin, o)
        XCTAssertEqual(r.selfDelta, .zero, "at rest live == rest")
        XCTAssertEqual(snap.rigid, o)
        XCTAssertEqual(r.context(rigid: snap.rigidPixels(scale: s), scale: s).selfOrigin, o * s)

        // Moving toward a rest: the containment rides on the resting origin, the live one is the delta.
        var moving = PixelSnap.Inherit()
        input.animating = true
        input.restOrigin = SIMD2(30, 20)
        let m = PixelSnap.resolveNodeRigid(input, snap: &moving, scale: s)
        XCTAssertEqual(m.selfOrigin, SIMD2(30, Snap.grid(20, scale: s)))
        XCTAssertEqual(m.selfDelta.x, Snap.grid(10.37, scale: s) - 30, accuracy: 1e-5)
        XCTAssertEqual(moving.rigid, m.selfOrigin)

        // motion_snaps ignores the rest and the press residual.
        var stepped = PixelSnap.Inherit()
        input.steps = true
        input.pressBy = SIMD2(2, 2)
        XCTAssertEqual(PixelSnap.resolveNodeRigid(input, snap: &stepped, scale: s).selfOrigin, o)
    }

    func testPaintContainedSelfDoesNothingWhereItCannotSnapRigidly() {
        var base = PixelSnap.NodeRigidInput(canSnap: true)
        base.containSelf = true
        base.rawOrigin = SIMD2(10.3, 4.1)
        for mutate in [
            { (i: inout PixelSnap.NodeRigidInput) in i.anchored = true },
            { (i: inout PixelSnap.NodeRigidInput) in i.isFlight = true },
            { (i: inout PixelSnap.NodeRigidInput) in i.canSnap = false },
            { (i: inout PixelSnap.NodeRigidInput) in i.inheritedUnitScale = false },
        ] {
            var input = base
            mutate(&input)
            var snap = PixelSnap.Inherit()
            snap.rigid = SIMD2(1, 2)
            let r = PixelSnap.resolveNodeRigid(input, snap: &snap, scale: 1.5)
            XCTAssertFalse(r.selfContained)
            XCTAssertEqual(snap.rigid, SIMD2(1, 2))
        }
        var layered = PixelSnap.Inherit()
        layered.layer = 1
        XCTAssertFalse(PixelSnap.resolveNodeRigid(base, snap: &layered, scale: 1.5).selfContained, "inside a scaled layer")
    }

    func testChildrenInheritTheSelfOriginAndOffsetSnap() {
        let s: Float = 2
        var snap = PixelSnap.Inherit()
        var parent = PixelSnap.NodeRigidInput(canSnap: true)
        parent.offsetNow = SIMD2(0.3, 0)
        let p = PixelSnap.resolveNodeRigid(parent, snap: &snap, scale: s)
        XCTAssertEqual(p.offDRest.x, 0.4, accuracy: 1e-6)
        XCTAssertEqual(p.offDNow.x, 0.4, accuracy: 1e-6)
        XCTAssertTrue(p.ownOffsetSnapped)
        XCTAssertFalse(p.unSnappedOffset(hasOffset: true), "a snapped offset keeps its text's exact place")
        var child = snap
        p.handDown(to: &child, cover: false)
        XCTAssertEqual(child.offsetSnap.x, 0.4, accuracy: 1e-6)
        XCTAssertNil(child.offsetSnapNow)
        let c = PixelSnap.resolveNodeRigid(PixelSnap.NodeRigidInput(canSnap: true), snap: &child, scale: s)
        XCTAssertEqual(c.offDRest, p.offDRest, "the whole subtree moves by its ancestor's delta")
        XCTAssertFalse(c.ownOffsetSnapped)
        // Its paint moves by the delta and lands on whole pixels with its box.
        let exact = c.paintExact(SIMD4(20.6, 0, 40.6, 10), exactEdges: SIMD4(10.3, 0, 20.3, 5), localSize: SIMD2(10, 5), scale: s, snapDisabled: false)
        XCTAssertEqual(exact, SIMD4(21, 0, 41, 10))
        XCTAssertEqual(c.paintExact(SIMD4(20.6, 0, 40.6, 10), exactEdges: nil, localSize: SIMD2(10, 5), scale: s, snapDisabled: true), SIMD4(20.6, 0, 40.6, 10))
        var covered = snap
        p.handDown(to: &covered, cover: true)
        XCTAssertEqual(covered.offsetSnap, .zero, "a flight cover starts clean")
    }

    func testAnAnimatingOffsetRestsOnItsTargetsDeltaAndCarriesTheLiveOne() {
        let s: Float = 2
        var snap = PixelSnap.Inherit()
        var input = PixelSnap.NodeRigidInput(canSnap: true)
        input.offsetNow = SIMD2(0.1, 0)
        input.offsetTarget = SIMD2(0.3, 0)
        input.offsetAnimating = true
        let r = PixelSnap.resolveNodeRigid(input, snap: &snap, scale: s)
        XCTAssertEqual(r.offDRest.x, 0.4, accuracy: 1e-6)
        XCTAssertEqual(r.offDNow.x, -0.2, accuracy: 1e-6)
        var child = snap
        r.handDown(to: &child, cover: false)
        XCTAssertEqual(child.offsetSnapNow?.x ?? .nan, -0.2, accuracy: 1e-6)
        let c = PixelSnap.resolveNodeRigid(PixelSnap.NodeRigidInput(canSnap: true), snap: &child, scale: s)
        XCTAssertEqual(c.parentOffShift.x, -0.6, accuracy: 1e-6)
        // An anchored overlay's animating offset rests where it is now.
        var anchored = PixelSnap.Inherit()
        input.anchored = true
        let a = PixelSnap.resolveNodeRigid(input, snap: &anchored, scale: s)
        XCTAssertEqual(a.offDRest, a.offDNow)
        // Loops, scaled and opted-out subtrees keep their offsets unsnapped.
        for mutate in [
            { (i: inout PixelSnap.NodeRigidInput) in i.looping = true },
            { (i: inout PixelSnap.NodeRigidInput) in i.unscaled = false },
            { (i: inout PixelSnap.NodeRigidInput) in i.canSnap = false },
        ] {
            var x = PixelSnap.NodeRigidInput(canSnap: true)
            x.offsetNow = SIMD2(0.3, 0)
            mutate(&x)
            var sn = PixelSnap.Inherit()
            let out = PixelSnap.resolveNodeRigid(x, snap: &sn, scale: s)
            XCTAssertEqual(out.offDRest, .zero)
            XCTAssertTrue(out.unSnappedOffset(hasOffset: true))
        }
    }

    // MARK: - Glides (`pixel_snap.rs::layer_tests`)

    func testAGlideWithAPlainRigidContextMatchesTheRigidOnlyGlide() {
        let id = NodeId(7)
        let size = SIMD2<Float>(200, 100)
        let m = PixelSnap.Motion(by: SIMD4(0, 3.3, 0, 3.3), rest: SIMD4(0, 10, 50, 30))
        let r = SIMD4<Float>(0, 13.3, 50, 33.3)
        var a = PixelSnap.Glides()
        var b = PixelSnap.Glides()
        a.beginFrame(t: 0, size: size)
        b.beginFrame(t: 0, size: size)
        let oa = a.snapped(id: id, motion: m, r: r, unscaled: r, rigid: .zero, layer: 0, scale: 1, parent: nil).0
        let ob = b.snapped(id: id, motion: m, r: r, unscaled: r, snap: .rigidOnly(.zero), layer: 0, scale: 1, parent: nil).0
        XCTAssertEqual(oa, ob)
    }

    func testAGlideRebasesAcrossASelfOriginChangeWithoutAPop() {
        let id = NodeId(9)
        let size = SIMD2<Float>(400, 300)
        var g = PixelSnap.Glides()
        // A panel gliding 6 px toward its rest inside a `paintContainedSelf` root whose origin
        // sits on a fractional device pixel.
        let origin1 = SIMD2<Float>(20.4, 10.4)
        let r1 = SIMD4<Float>(26.4, 10.4, 126.4, 60.4)
        let m1 = PixelSnap.Motion(by: SIMD4(6, 0, 6, 0), rest: SIMD4(20.4, 10.4, 120.4, 60.4))
        g.beginFrame(t: 0, size: size)
        let ctx1 = PixelSnap.RigidSnap(rigid: origin1, selfOrigin: origin1)
        let out1 = g.snapped(id: id, motion: m1, r: r1, unscaled: r1, snap: ctx1, layer: 0, scale: 1, parent: nil).0
        // The containment's resting origin moves 0.2 px (a split pane resizing) and the box with
        // it. Rebased on the old origin, the glide carries on from where it drew: its edges move by
        // exactly the 0.2 px the box moved, rather than popping a whole pixel as the rigid unit's
        // rounding flips from 20 to 21.
        let origin2 = SIMD2<Float>(20.6, 10.4)
        let r2 = r1 + SIMD4(0.2, 0, 0.2, 0)
        let m2 = PixelSnap.Motion(by: m1.by, rest: m1.rest + SIMD4(0.2, 0, 0.2, 0))
        g.beginFrame(t: 1.0 / 60.0, size: size)
        let ctx2 = PixelSnap.RigidSnap(rigid: origin2, selfOrigin: origin2)
        let out2 = g.snapped(id: id, motion: m2, r: r2, unscaled: r2, snap: ctx2, layer: 0, scale: 1, parent: nil).0
        XCTAssertEqual(out1.x, 26)
        XCTAssertEqual(out2.x - out1.x, 0.2, accuracy: 1e-4, "no pop across the origin change")
        XCTAssertEqual(out2.z - out1.z, 0.2, accuracy: 1e-4)
        // Without the self origin (an ordinary rest change) the same move pops to the new grid.
        var plain = PixelSnap.Glides()
        plain.beginFrame(t: 0, size: size)
        _ = plain.snapped(id: id, motion: m1, r: r1, unscaled: r1, snap: .rigidOnly(origin1), layer: 0, scale: 1, parent: nil)
        plain.beginFrame(t: 1.0 / 60.0, size: size)
        let popped = plain.snapped(id: id, motion: m2, r: r2, unscaled: r2, snap: .rigidOnly(origin2), layer: 0, scale: 1, parent: nil).0
        XCTAssertEqual(popped.x - out1.x, 1, accuracy: 1e-4)
    }

    func testAGlideRestartsWhenItsOffsetSnapDeltaChanges() {
        let id = NodeId(11)
        let size = SIMD2<Float>(200, 100)
        var g = PixelSnap.Glides()
        let m = PixelSnap.Motion(by: SIMD4(4, 0, 4, 0), rest: SIMD4(10, 0, 30, 10))
        let r = SIMD4<Float>(14, 0, 34, 10)
        g.beginFrame(t: 0, size: size)
        let a = g.snapped(id: id, motion: m, r: r, unscaled: r, snap: PixelSnap.RigidSnap(rigid: .zero, offDRest: SIMD2(0.25, 0), offDNow: SIMD2(0.25, 0)), layer: 0, scale: 1, parent: nil).0
        g.beginFrame(t: 1.0 / 60.0, size: size)
        // Same rest, same offset delta: the glide continues (no restart, same output).
        let b = g.snapped(id: id, motion: m, r: r, unscaled: r, snap: PixelSnap.RigidSnap(rigid: .zero, offDRest: SIMD2(0.25, 0), offDNow: SIMD2(0.25, 0)), layer: 0, scale: 1, parent: nil).0
        XCTAssertEqual(a, b)
        // A new delta starts the glide over from what it drew, shifted by the quantized change.
        g.beginFrame(t: 2.0 / 60.0, size: size)
        let c = g.snapped(id: id, motion: m, r: r, unscaled: r, snap: PixelSnap.RigidSnap(rigid: .zero, offDRest: SIMD2(-0.25, 0), offDNow: SIMD2(-0.25, 0)), layer: 0, scale: 1, parent: nil).0
        XCTAssertEqual(c.x - b.x, 0.5, accuracy: 1.0 / 64.0)
    }

    // MARK: - El.paintContainedSelf (`el/pixel_snap.rs`)

    func testPaintContainedSelfReplacesAndIsReplacedByPaintContained() {
        let a: El<Void> = el().paintContainedSelf()
        XCTAssertEqual(a.paintContainMode, .selfOrigin)
        XCTAssertTrue(a.paintContainsSelf)
        let b = el().paintContainedSelf().paintContained(3, 4) as El<Void>
        XCTAssertEqual(b.paintContainMode, .origin(Vec2(3, 4)))
        XCTAssertFalse(b.paintContainsSelf)
        let c = el().paintContained(3, 4).paintContainedSelf() as El<Void>
        XCTAssertEqual(c.paintContainMode, .selfOrigin)
        XCTAssertNil((el() as El<Void>).paintContainMode)
    }

    private func fills(_ instances: [RenderInstance], color: Color) -> [SIMD4<Float>] {
        instances.filter { $0.params.y == KIND_RECT && abs($0.fill.x - color.r) < 0.02 && abs($0.fill.y - color.g) < 0.02 && abs($0.fill.z - color.b) < 0.02 && $0.fill.w > 0 }
            .map(\.rect)
    }

    func testAPaintContainedSelfPanelSnapsItsSubtreeAsOneRigidUnit() {
        // At 1.25x a panel at 10 pt starts on 12.5 px (rounds to 13) and its 3.6 pt inset child
        // on 17.0 px. Snapped alone the child keeps 17 (a 4 px gap); inside the panel's own
        // containment it moves with the panel by round(3.6 * 1.25) = 5 (`paint_contained_self`).
        let panel = Color(r: 1, g: 0, b: 0, a: 1)
        let inner = Color(r: 0, g: 0, b: 1, a: 1)
        func make(_ contained: Bool) -> Runtime<Void> {
            Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: 1.25, view: { _, _ in
                var p: El<Void> = el().absolute(x: 10, y: 8).size(80, 60).bg(panel).p(3.6)
                    .child(el().size(20, 20).bg(inner))
                if contained { p = p.paintContainedSelf() }
                return el().size(200, 120).child(p)
            })
        }
        let plain = make(false).renderFrame(at: 0).instances
        let rigid = make(true).renderFrame(at: 0).instances
        guard let pp = fills(plain, color: panel).first, let pi = fills(plain, color: inner).first,
              let rp = fills(rigid, color: panel).first, let ri = fills(rigid, color: inner).first else {
            return XCTFail("expected panel and child fills")
        }
        XCTAssertEqual(pp.x, 13)
        XCTAssertEqual(rp.x, 13, "the panel lands on round(12.5)")
        XCTAssertEqual(pi.x - pp.x, 4, "independently snapped, the inset rounds against the window")
        XCTAssertEqual(ri.x - rp.x, 5, "rigidly contained, the inset rounds against the panel")
        XCTAssertEqual(ri.z, 25, "the child keeps its 25 px width")
    }
}
