import XCTest
@testable import Rune
import RuneMotion

/// Upstream `runtime/paint/keep_scan.rs`, `shift.rs` and `keep_tests.rs` deltas modelled on the
/// Swift `PaintKeep` planner: `7ce33b941` (folded-layer descendants are not keepable),
/// `187ba3760` (unsnapped drawn rects in scroll shifts), `c14bb8807` (parent dissolve in
/// `own_key`) and `36b387414` (text epochs).
final class Sync3355GraphicsPaintKeepTests: XCTestCase {
    // MARK: - 7ce33b941

    func testAFoldedLayersDescendantsCannotBeCopiedIndependently() {
        // `wrap` (0) opens a group-opacity layer at instance 2 whose only primitive is the icon's
        // (1); a sibling (2) records after it. Folding takes the layer marker out.
        var keep = PaintKeep()
        keep.recs = [
            PaintRec(id: NodeId(1), inst: (2, 6), keep: true),
            PaintRec(id: NodeId(2), inst: (3, 4), keep: true),
            PaintRec(id: NodeId(3), inst: (4, 6), keep: true),
            PaintRec(id: NodeId(4), inst: (7, 8), keep: true),
        ]
        keep.unmarkAfter(owner: 0, start: 2, hi: 3)
        XCTAssertTrue(keep.recs[0].keep, "folding owner itself remains keepable")
        XCTAssertEqual(keep.recs[0].inst.0, 2, "the owner's own range is untouched")
        XCTAssertEqual(keep.recs[1].inst.0, 2)
        XCTAssertEqual(keep.recs[1].inst.1, 3)
        XCTAssertFalse(keep.recs[1].keep, "folded descendant cannot be copied independently")
        XCTAssertEqual(keep.recs[2].inst.0, 3)
        XCTAssertEqual(keep.recs[2].inst.1, 5)
        XCTAssertTrue(keep.recs[2].keep, "a later sibling only moves down one")
        XCTAssertEqual(keep.recs[3].inst.0, 7, "records past hi are untouched")
        XCTAssertTrue(keep.recs[3].keep)
    }

    func testNestedFoldsKeepTheOutermostOwnerKeepable() {
        // outer (0) > inner (1) > icon (2), each an opacity scope folding into one primitive.
        var recs = [
            PaintRec(id: NodeId(10), inst: (0, 3), keep: true),
            PaintRec(id: NodeId(11), inst: (1, 3), keep: true),
            PaintRec(id: NodeId(12), inst: (2, 3), keep: true),
        ]
        // The inner scope folds first (its marker at 1), then the outer one (marker at 0).
        PaintKeep.unmarkAfter(recs: &recs, owner: 1, start: 1, hi: 3)
        PaintKeep.unmarkAfter(recs: &recs, owner: 0, start: 0, hi: 3)
        XCTAssertTrue(recs[0].keep, "outer folded owner stays keepable")
        XCTAssertFalse(recs[1].keep, "inner folded scope is not independently keepable")
        XCTAssertFalse(recs[2].keep, "leaf under nested fold is not independently keepable")
        // A sibling range that never contains the folded primitive stays keepable.
        var sibling = [PaintRec(inst: (0, 2), keep: true), PaintRec(inst: (5, 7), keep: true)]
        PaintKeep.unmarkAfter(recs: &sibling, owner: 0, start: 3, hi: 2)
        XCTAssertTrue(sibling[1].keep)
        XCTAssertEqual(sibling[1].inst.0, 4)
    }

    // MARK: - c14bb8807

    func testOwnKeyIncludesTheParentsDissolveState() {
        func key(dissolve: Bool = false, parent: Bool, has: Bool = true, modal: Bool = false, member: Bool = true) -> UInt64 {
            PaintKeep.ownKey(rowDy: 0, rowH: -1, rowMask: 0, hasDissolve: has, dissolve: dissolve, parentDissolve: parent, hasModal: modal, modalMember: member)
        }
        XCTAssertNotEqual(key(parent: false), key(parent: true), "a kept child repaints when its parent toggles dissolve")
        XCTAssertEqual(key(parent: false, has: false), key(parent: true, has: false), "no dissolve in the tree: nothing to read")
        XCTAssertNotEqual(key(dissolve: true, parent: false), key(dissolve: false, parent: true), "own and parent flags differ")
        XCTAssertNotEqual(key(parent: false, modal: true, member: false), key(parent: false, modal: true, member: true))
        XCTAssertEqual(key(parent: false, modal: false, member: false), key(parent: false, modal: false, member: true))
        XCTAssertNotEqual(
            PaintKeep.ownKey(rowDy: 1, rowH: -1, rowMask: 0, hasDissolve: false, dissolve: false, parentDissolve: false, hasModal: false, modalMember: true),
            key(parent: false, has: false)
        )
    }

    // MARK: - 187ba3760

    private func plan(ddx: Float = 0, ddy: Float) -> ShiftPlan {
        ShiftPlan(mode: .offscreen, ddx: ddx, ddy: ddy, ddxPx: ddx, ddyPx: ddy, shiftX: ddx, shiftY: ddy,
                  outerClip: .zero, outerPaintClip: .zero, outerGroupRect: .zero, groupRectMoved: false,
                  inhBase: 0, inhFull: 0, flags: [])
    }

    func testAnUnsnappedNodeShiftsFromItsExactRectWithoutDrift() {
        let s: Float = 4.0 / 3.0
        let exact = MotionRect(left: 10.1234, top: 33.3333, right: 50.777, bottom: 61.01)
        var dy: Float = 0
        var drawn = SIMD4<Float>(exact.left, exact.top, exact.width, exact.height)
        for step in 0..<40 {
            let ddy: Float = step % 2 == 0 ? -17.25 : 9.75
            let p = plan(ddy: ddy)
            dy = PaintKeep.shiftOffset(dy, delta: ddy, scale: s, pow2: false)
            drawn = PaintKeep.shiftDrawn(drawn, plan: p, scale: s, pow2: false, snapOff: true, shiftedDx: 0, shiftedDy: dy, unsnapped: (exact, -1))
            // Fresh paint: the exact rect plus its offsets, in device px and back.
            let fresh = SIMD4<Float>(exact.left * s / s, (exact.top + dy) * s / s,
                                     ((exact.right) * s - exact.left * s) / s,
                                     ((exact.bottom + dy) * s - (exact.top + dy) * s) / s)
            XCTAssertEqual(drawn, fresh, "step \(step): shifted copy matches fresh paint bit for bit")
            XCTAssertTrue(PaintKeep.drawnMatches(fresh, drawn, snapOff: true, onGrid: Snap.grid(dy, scale: s) == dy, pow2: false))
        }
        // Unsnapped drawn rects keep fractional edges rather than landing on the 1/64 px grid.
        XCTAssertNotEqual(Snap.grid(drawn.x, scale: s), drawn.x)
    }

    func testSnappedNodesKeepTheGridAndAGrowthRowItsHeight() {
        let s: Float = 4.0 / 3.0
        let p = plan(ddy: 10.3)
        let old = SIMD4<Float>(Snap.grid(5, scale: s), Snap.grid(7.1, scale: s), 20, 10)
        let snapped = PaintKeep.shiftDrawn(old, plan: p, scale: s, pow2: false, snapOff: false, shiftedDx: 0, shiftedDy: 0, unsnapped: nil)
        XCTAssertEqual(snapped.y, Snap.grid(old.y + 10.3, scale: s))
        XCTAssertEqual(snapped.x, old.x)
        XCTAssertEqual(PaintKeep.shiftDrawn(old, plan: p, scale: 2, pow2: true, snapOff: false, shiftedDx: 0, shiftedDy: 0, unsnapped: nil).y, old.y + 10.3)
        // Unsnapped without an exact rect: a plain translation.
        let plainShift = PaintKeep.shiftDrawn(old, plan: p, scale: s, pow2: false, snapOff: true, shiftedDx: 0, shiftedDy: 0, unsnapped: nil)
        XCTAssertEqual(plainShift.y, old.y + 10.3)
        // A growth row draws its row height, not its layout height.
        let row = PaintKeep.shiftDrawn(old, plan: p, scale: 1, pow2: true, snapOff: true, shiftedDx: 2, shiftedDy: 3,
                                       unsnapped: (MotionRect(left: 0, top: 0, right: 10, bottom: 40), 12))
        XCTAssertEqual(row, SIMD4(2, 3, 10, 12))
        // shift_offset: on-grid offsets stay on the grid at fractional scales, others translate.
        XCTAssertEqual(PaintKeep.shiftOffset(Snap.grid(3, scale: s), delta: 0.1, scale: s, pow2: false), Snap.grid(Snap.grid(3, scale: s) + 0.1, scale: s))
        XCTAssertEqual(PaintKeep.shiftOffset(0.3001, delta: 0.1, scale: s, pow2: false), 0.3001 + 0.1)
        XCTAssertEqual(PaintKeep.shiftOffset(5, delta: 0, scale: s, pow2: false), 5)
        XCTAssertEqual(PaintKeep.shiftOffset(0.3, delta: 0.1, scale: 2, pow2: true), 0.3 + 0.1)
    }

    // MARK: - 36b387414

    func testAStaleTextEpochRepaintsTheKeptNode() {
        var rec = PaintRec(id: NodeId(3), epoch: 5, keep: true)
        XCTAssertFalse(PaintKeep.invalidateStaleText(&rec, nodeTextEpoch: 2, current: 2, hasText: true, next: 9))
        XCTAssertEqual(rec.epoch, 5)
        XCTAssertFalse(PaintKeep.invalidateStaleText(&rec, nodeTextEpoch: 1, current: 2, hasText: false, next: 9), "no text, nothing shaped")
        XCTAssertTrue(PaintKeep.invalidateStaleText(&rec, nodeTextEpoch: 1, current: 2, hasText: true, next: 9))
        XCTAssertEqual(rec.epoch, 9, "the paint epoch bumps")
        XCTAssertFalse(rec.keep)
    }
}
