// crates/rune/src/runtime/paint/shift_relax_tests.rs
import Testing
@testable import Rune

@Suite("Retained paint across changes of clip")
struct PaintReclipTests {
    private typealias Rect = SIMD4<Float>
    private let outer = Rect(0, 0, 300, 260)
    private let larger = Rect(0, 0, 300, 280)

    private func state(_ clip: Rect, _ delta: SIMD2<Float> = .zero) -> ShiftInheritState {
        ShiftInheritState(dx: delta.x, dy: delta.y, rigid: delta, clip: clip, paintClip: clip,
                          paintFadeOrigin: clip, hitFadeOrigin: clip, viewport: Rect(0, 0, 320, 300))
    }

    private func plan(_ old: ShiftInheritState, _ current: ShiftInheritState,
                      _ flags: PaintShiftFlags = [.anySeen, .shiftVis],
                      rec: PaintRec = PaintRec(), bounds: Rect = Rect(24, 30, 110, 140),
                      cull: Rect? = nil, scale: Float = 1) -> ShiftPlan? {
        let record = ShiftRec(inhBase: 4, origin: Rect(old.dx, old.dy, old.rigid.x, old.rigid.y),
                              bounds: bounds, cull: cull ?? bounds, flags: flags)
        return PaintKeep.planShift(rec: rec, sr: record, previous: old, inh: current,
                                   inhBase: 4, inhFull: 5, pixelScale: scale)
    }

    @Test func foldedFlagsAndRangesAreIndependent() {
        #expect(MemoryLayout<ShiftRec>.stride == 64)
        #expect(PaintShiftFlags(rawValue: UInt8(3)) == [.anySeen, .shiftVis])
        let child: PaintShiftFlags = [.anySeen, .innerClip, .innerRound, .hasTextFade, .selfLayer,
                                      .hasLayer, .innerGroupHidden, .shiftVis]
        var shifts = [ShiftRec(flags: [.shiftVis, .shiftOff]), ShiftRec(flags: child)]
        var records = [PaintRec(keep: true), PaintRec(overlay: (0, 1), keep: true)]
        PaintKeep.foldIntoParent(parentHasClip: true, recs: &records, shift: &shifts, child: 1, parent: 0)
        #expect(shifts[1].flags == child.union(.hasHit))
        #expect(shifts[0].flags == child.subtracting(.selfLayer).union([.hasHit, .clipHit]))
        #expect(!records[1].hasOwnHit)
    }

    @Test(arguments: [Float(20), -20, STOP_FADE_BIAS + 20])
    func fadesMayMoveOnlyWithTheirDeclaringEdge(_ width: Float) throws {
        var a = state(outer)
        a.hitFadeExtent.w = width
        a.paintFadeExtent.w = width
        var b = state(larger)
        b.hitFadeExtent = a.hitFadeExtent
        b.paintFadeExtent = a.paintFadeExtent
        let p = try #require(plan(a, b))
        #expect(p.clipChanged && p.fadeOriginChanged && p.shiftX == 0 && p.shiftY == 0)
        #expect(plan(a, b, [.anySeen, .shiftVis, .innerClip]) == nil)
        #expect(plan(a, b, [.anySeen, .shiftVis, .hasLayer]) == nil)
        #expect(plan(a, b, bounds: Rect(20, 200, 40, 238)) == nil)
        #expect(plan(a, b, bounds: Rect(20, 200, 40, 237)) != nil)
        var child = a
        p.patchClips(&child, hasClip: false, inLayer: false)
        #expect(child.clip == larger && child.paintClip == larger)
        #expect(child.hitFadeOrigin == larger && child.paintFadeOrigin == larger)
        b.clip.w = 270
        #expect(plan(a, b) == nil)
        b.clip = larger
        b.roundedMask = (larger, Rect(repeating: 8))
        #expect(plan(a, b) == nil)
        b.roundedMask = nil
        b.stickyBoundary = true
        #expect(plan(a, b) == nil)
    }

    @Test func roundedSheetAllowsInteriorClipsButNeverMovesOuterArcs() {
        var before = state(outer), after = state(outer, SIMD2(0, -4))
        before.roundedMask = (outer, Rect(repeating: 16))
        after.roundedMask = before.roundedMask
        let flags: PaintShiftFlags = [.anySeen, .shiftVis, .innerClip, .innerRound]
        #expect(plan(before, after, flags) != nil)
        #expect(plan(before, after, flags, bounds: Rect(0, 19, 110, 140)) == nil)
        #expect(plan(before, after, flags.union(.hasLayer)) == nil)
        after.roundedMask?.radii.x = 17
        #expect(plan(before, after, flags) == nil)
        after.roundedMask = before.roundedMask
        after.paintClip.w -= 1
        #expect(plan(before, after, flags) == nil)
        let offscreen = Rect(10, 300, 130, 340)
        #expect(plan(state(outer), state(outer, SIMD2(0, -4)), [.shiftOff, .innerRound], bounds: offscreen) != nil)
    }

    @Test func onlyChangedAxesNeedRoomAndSignedZeroCounts() {
        var a = state(larger)
        a.clip.z = 280
        a.paintClip.z = 280
        var b = state(larger)
        b.hitFadeExtent.w = 20
        a.hitFadeExtent.w = 20
        let flags: PaintShiftFlags = [.anySeen, .shiftVis, .innerClip]
        #expect(plan(a, b, flags, bounds: Rect(4, -10, 270, 320)) != nil)
        #expect(plan(a, b, flags, bounds: Rect(4, 95, 279, 170)) == nil)
        #expect(plan(b, b) == nil)
        a = b
        a.clip.x = -0.0
        #expect(plan(a, b)?.clipChanged == true)
        #expect(PaintReclip.changedAxes(a.clip, b.clip, a.paintClip, b.paintClip) == 1)
        #expect(PaintKeep.inhKeyFromBase(base: 4, origin: .zero, groupRect: .zero, clip: a.clip) !=
                PaintKeep.inhKeyFromBase(base: 4, origin: .zero, groupRect: .zero, clip: b.clip))
    }

    @Test func layersRebaseLocalEdgesAndPreserveOpenEdges() throws {
        let a = state(outer)
        var b = state(outer, SIMD2(7, 9))
        b.clip = larger
        b.paintClip = larger
        let p = try #require(plan(a, b, [.anySeen, .shiftVis, .hasLayer, .innerClip]))
        let item = RenderInstance(rect: Rect(24, 30, 10, 20), clip: Rect(0, -1e6, 40, 260))
        let begin = RenderInstance.beginLayer(bounds: Rect(24, 30, 80, 100), clip: outer)
        let end = RenderInstance.endLayer()
        var commands = [begin, item, begin, item, end, item, end, item]
        PaintKeep.shiftInstances(&commands, plan: p)
        #expect(commands[0].clip == larger)
        #expect(commands[2].clip == Rect(7, 9, 307, 269))
        #expect(commands[4] == end && commands[6] == end)
        for i in [1, 3, 5] {
            #expect(commands[i].clip == Rect(7, -1e6, 47, 269))
            #expect(commands[i].rect == Rect(31, 39, 10, 20))
        }
        #expect(commands[7].clip == Rect(0, -1e6, 47, 280))
        var inner = a
        inner.paintClip = item.clip
        inner.clip = item.clip
        p.patchClips(&inner, hasClip: true, inLayer: true)
        #expect(inner.paintClip == commands[1].clip)
        #expect(inner.clip == commands[7].clip)
        #expect(!PaintReclip.canTranslateLayer(begin.turned(angle: 0.1, pivot: .zero)))
        var unbounded = a
        unbounded.paintClip = NO_CLIP
        #expect(plan(unbounded, b, [.anySeen, .shiftVis, .hasLayer]) == nil)
    }

    @Test func geometryUsesTheRendererPlacementRules() throws {
        let p = try #require(plan(state(outer), state(outer, SIMD2(1, 4)), [.anySeen, .shiftVis, .innerClip]))
        let data = Rect(18, 22, 25, 28)
        for kind in [KIND_SEGMENT, KIND_TRIANGLE, KIND_GLYPH, KIND_IMAGE, KIND_RECT] {
            var draw = RenderInstance(rect: data, radii: data, border: data,
                                      params: Rect(0, kind, 2, 2), uv: data, clip: NO_CLIP)
            var expected = draw
            expected.translateGeometry(dx: 1, dy: 4)
            PaintKeep.shiftInstance(&draw, plan: p)
            #expect(draw == expected)
        }
    }

    @Test func hiddenGroupsRequireRigidMotionButOrdinaryGroupsMayResize() throws {
        var a = state(outer)
        a.groupRect = Rect(12, 22, 82, 100)
        var b = state(outer, SIMD2(3, 1))
        b.groupRect = a.groupRect
        let hidden: PaintShiftFlags = [.anySeen, .shiftVis, .innerGroupHidden]
        #expect(plan(a, b, hidden) == nil)
        b.groupRect = Rect(14, 30, 100, 115)
        #expect(plan(a, b)?.groupRectMoved == true)
        b.groupHidden = true
        #expect(plan(a, b) == nil)
        b.groupRect = a.groupRect + Rect(3, 1, 3, 1)
        let p = try #require(plan(a, b, hidden, rec: PaintRec(overlay: (2, 3))))
        #expect(p.shiftedHit(a.groupRect) == b.groupRect)
        b = a
        b.groupRect.w += 1
        #expect(plan(a, b)?.groupRectMoved == true)
    }

    @Test func visibleRoundedAndOffscreenRules() {
        let a = state(outer)
        var b = state(outer, SIMD2(0, 2))
        b.roundedMask = (outer, Rect(repeating: -20))
        let ordinary: PaintShiftFlags = [.anySeen, .shiftVis]
        #expect(plan(a, b, ordinary, bounds: Rect(1, 32, 24, 60)) == nil)
        #expect(plan(a, b, ordinary, bounds: Rect(1, 35, 24, 60)) != nil)
        b.roundedMask = nil
        #expect(plan(a, b, ordinary.union([.innerRound, .hasTextFade])) == nil)
        let beyond = Rect(10, 280, 200, 300)
        let inside = Rect(10, 210, 200, 290)
        #expect(plan(a, b, [.shiftOff], bounds: beyond)?.mode == .offscreen)
        #expect(plan(a, b, [.shiftOff, .innerRound], bounds: inside, cull: beyond) == nil)
        #expect(plan(a, b, [.shiftOff], rec: PaintRec(overlay: (0, 2)), bounds: beyond) == nil)
        var r = PaintRec()
        r.images = (0, 1)
        #expect(plan(a, b, [.shiftOff], rec: r, bounds: beyond) == nil)
        b = state(larger, SIMD2(0, 5))
        #expect(plan(a, b, [.shiftOff, .innerClip], bounds: beyond) == nil)
    }

    @Test func phaseAndResidualCorrectionsRequireFreshPaint() throws {
        let a = state(outer)
        var b = state(outer, SIMD2(0, 0.5))
        b.snapPhasePx = -0.001
        let p = try #require(plan(a, b))
        #expect(p.shiftY == 1 && p.ddyPx == 0.5)
        #expect(plan(a, b, [.anySeen, .shiftVis, .innerClip, .clipHit]) == nil)
        for property: WritableKeyPath<ShiftInheritState, Float> in [
            \.snapPhaseError, \.scrollDyError, \.scrollRigidError, \.anchor.x, \.cover.y, \.pressOffBy.x
        ] {
            var changed = b
            changed[keyPath: property] = 0.1
            #expect(plan(a, changed) == nil)
        }
        var keep = PaintKeep()
        keep.recs = [PaintRec()]
        keep.shift = [ShiftRec(bounds: Rect(24, 30, 110, 140))]
        keep.finishCopiedSubtree(nodeIdx: 0, parentIdx: nil, parentHasClip: false, plan: p)
        #expect(keep.shift[0].bounds == Rect(24, 30.5, 110, 140.5))
        #expect(keep.shift[0].inhBase == 4 && keep.recs[0].inh == 5)
    }

    @Test func comparisonsUseReferenceMagnitudeAndRejectNonfiniteCoordinates() {
        #expect(PaintReclip.near(0.001, 0, reference: 8192))
        #expect(!PaintReclip.near(0.001, 0, reference: 1))
        #expect(!PaintReclip.near(Float.infinity, Float.infinity, reference: 1))
        #expect(!PaintReclip.near(.nan, 1, reference: .nan))
        #expect(PaintReclip.near(Float.greatestFiniteMagnitude, Float.greatestFiniteMagnitude.nextDown, reference: 0))
        let a = Rect(8200, 0, 40, 50)
        let b = Rect(8200, 0, 40.001, 50)
        #expect(PaintKeep.drawnMatches(a, b, snapOff: false, onGrid: true, pow2: false))
        #expect(!PaintKeep.drawnMatches(a, b, snapOff: false, onGrid: true, pow2: true))
        #expect(!PaintKeep.drawnMatches(a, b, snapOff: true, onGrid: true, pow2: false))
    }
}
