import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Indexed input agrees with the full paint-order walk")
struct SpatialHitGridTests {
    @Test func thresholdHalfOpenBandsAndULP() throws {
        let grid = SpatialHitGrid()
        let screen = Vec2(512, 512)
        let box = MotionRect.fromXYWH(0, 0, 1, 1)
        let small = grid.query(count: 63, viewport: screen, point: .zero) { _ in box }
        #expect(small == nil && grid.retainedBytes == 0 && grid.rebuilds == 0)
        let p = Vec2(64, 96)
        let sample = try #require(grid.query(count: 2048, viewport: screen, point: p) { i in
            switch i {
            case 0: return .fromXYWH(0, 0, 512, 512) // overflow
            case 1: return .fromXYWH(64, 0, 32, 512) // column
            case 2: return .fromXYWH(0, 96, 512, 32) // row
            case 3: return .fromXYWH(64, 96, 32, 32) // cell
            case 4: return .fromXYWH(0, 0, 64, 96)   // ends at pointer
            case 5: return nil                        // missing presentation
            case 6: return .init(left: -.infinity, top: 3, right: .infinity, bottom: 7)
            default: return box
            }
        })
        let expected = [0, 1, 2, 3, 5, 6]
        #expect(Array(sample) == expected)
        #expect(!grid.cellSafeForULP(p))
        #expect(grid.cellSafeForULP(Vec2(65, 97)))
        let descending = try #require(grid.query(count: 2048, viewport: screen, point: p, descending: true) { _ in
            Issue.record("Unexpected grid rebuild")
            return box
        })
        #expect(Array(descending) == Array(expected.reversed()))
        #expect(grid.rebuilds == 1)
        for invalid in [Vec2(-1, 0), Vec2(.nan, 0), Vec2(512, 2), Vec2(1, .infinity)] {
            #expect(grid.query(count: 2048, viewport: screen, point: invalid) { _ in box } == nil)
        }
        grid.invalidate()
        _ = grid.query(count: 2048, viewport: screen, point: p) { _ in box }
        _ = grid.query(count: 2048, viewport: Vec2(720, 512), point: p) { _ in box }
        #expect(grid.rebuilds == 3)
        // The earlier cursor remains valid while callbacks repaint the tree.
        #expect(Array(sample) == expected)
    }

    @Test func transformedBoxesNeverLoseAnInverseHit() throws {
        let viewport = Vec2(500, 310)
        let screen = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        var hits: [HitGeometry] = []
        for i in 0..<175 {
            let x = Float(i * 17 % 490) - 25
            let y = Float(i * 31 % 340) - 15
            let rect = MotionRect.fromXYWH(x, y, Float(i % 16) + 10, 18)
            let turn: Turn?
            switch i % 6 {
            case 0: turn = Turn.about(Vec2(x + 8, y), radians: 0.64)
            case 1: turn = Turn(a: 0.82, b: -0.12, c: 0.2, d: 1, tx: 50, ty: -20)
            case 2: turn = Turn(a: 1, b: 0, c: 0.05, d: 1, tx: 4, ty: -4, wx: 0.0017)
            case 3: turn = Turn(a: 1, b: 0, c: 0, d: 0, tx: 0, ty: 0)
            default: turn = nil
            }
            hits.append(HitGeometry(paintOrder: i, rect: rect, clipRect: screen, outerClip: screen, turn: turn,
                                    opacity: 1, isExiting: false, hasVisualBlocker: true, isInteractiveBlocker: false,
                                    slant: i % 6 == 4 ? 0.61 : 0, textOutset: Vec2(3, 2)))
        }
        let grid = SpatialHitGrid()
        for n in 0..<400 {
            let point = Vec2(Float(n * 37 % 500), Float(n * 71 % 310))
            let indices = try #require(grid.query(count: hits.count, viewport: viewport, point: point) { hits[$0].indexedBounds() })
            let fast = indices.filter { hits[$0].contains(point) }
            let full = hits.indices.filter { hits[$0].contains(point) }
            if fast != full {
                Issue.record("Mismatch at \(point), indexed \(fast), full \(full)")
                return
            }
        }
        #expect(grid.rebuilds == 1)
    }

    @Test(arguments: [false, true])
    func nativeAndReferenceWalkAcrossGridMutations(native: Bool) throws {
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(320, 200), pixelScale: native ? 2 : 1) { offset, _ in
            var entries: [El<Int>] = []
            for i in 0..<120 {
                let x = Float((i % 12) * 26)
                let y = Float((i / 12) * 19)
                var box: El<Int> = el().key("b\(i + offset)").size(23, 17).absolute(x: x, y: y).hit()
                if i % 4 == 1 { box = box.rotate(0.38) }
                if i % 4 == 2 { box = box.scale(0.84) }
                if i % 4 == 3 { box = box.slant(0.19) }
                entries.append(box)
            }
            return el().key("root").size(320, 200).children(entries)
        }
        func paint(_ t: Double) {
            if native { _ = runtime.renderFrame(at: t) } else { _ = runtime.frame(at: t) }
        }
        paint(0)
        for round in 0..<2 {
            let all = runtime.paintOrderPaths
            #expect(all.count > SpatialHitGrid.threshold)
            for n in 0..<180 {
                let point = Vec2(Float(n * 13 % 317), Float(n * 19 % 197))
                let fast = runtime.paintCandidates(at: point)
                let full = all.filter { path in
                    guard let hit = runtime.hitGeometryByPath[path] else { return true }
                    return !hit.isExiting && hit.contains(point)
                }
                if fast != full {
                    Issue.record("Candidate mismatch at \(point)")
                    return
                }
                let a = runtime.hitTestDetailed(at: point)?.node.path
                let b = runtime.hitTestDetailed(at: point, canRepaintDuringQuery: true)?.node.path
                if a != b {
                    Issue.record("Blocker mismatch at \(point)")
                    return
                }
            }
            #expect(runtime.pickCandidates.rebuilds == round + 1)
            if round == 0 {
                runtime.state = 200
                runtime.invalidate(at: 0.1)
                paint(0.1)
            }
        }
        // The replacement enters while the prior keys are still drawn
        // through an exit. They must never become current pick candidates.
        let overlap = Vec2(4, 4)
        let old = try #require(runtime.paintOrderPaths.first { $0.hasSuffix("/@b0") })
        #expect(runtime.hitGeometryByPath[old]?.isExiting == true)
        #expect(!runtime.paintCandidates(at: overlap).contains(old))
        #expect(!runtime.elementsAtWith(4, 4, pick: Pick(transparent: true)).contains { $0.path == old })
        for step in 1...90 { paint(0.1 + Double(step) / 60) }
        #expect(!runtime.paintOrderPaths.contains(old))
        let before = runtime.paintCandidates(at: overlap)
        let settled = runtime.paintOrderPaths.filter { runtime.hitGeometryByPath[$0]?.contains(overlap) ?? true }
        #expect(before == settled)
        runtime.trimUnused()
        #expect(runtime.pickCandidates.retainedBytes == 0)
        #expect(runtime.paintCandidates(at: Vec2(4, 4)) == before)
    }
}
