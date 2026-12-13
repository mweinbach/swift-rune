import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Scroll phase precision")
struct ScrollPhasePrecisionTests {
    private func row(
        _ id: UInt64, _ top: Double, _ bottom: Double, dy: Double = 0, heightSettled: Bool = true
    ) -> ScrollRowSample {
        ScrollRowSample(edges: ScrollRowEdges(id: NodeId(id), top: top, bottom: bottom),
                        settled: dy == 0 && heightSettled, heightSettled: heightSettled, shift: dy)
    }

    @discardableResult
    private func paint(
        _ phase: inout SnapPhase, _ commit: UInt64, _ offset: Double, _ rows: [ScrollRowSample],
        scale: Float = 1.25, pinned: Bool = true, tracks: Bool = true
    ) -> SnapPhase.Value {
        var scratch = ScrollPhaseScratch(rows: rows)
        return phase.paint(commit: commit, drawn: PixelHold.grid(offset, scale), exact: offset,
                           pinned: pinned, sample: .init(tail: rows.last), tracksShift: tracks,
                           scale: scale, scratch: &scratch)
    }

    @Test func widePixelHold() {
        let y = 320_000_001.0
        let hold = PixelHold.stepping(drawn: y, dir: -1, pinned: true)
        let (held, state) = hold.draw(exact64: y + 0.006, offset64: y, pinned: true, scale: 2)
        #expect(held == y)
        #expect(state == .holding(drawn: y, dir: -1))
        let (landed, next) = state.draw(exact64: y + 0.006, offset64: y + 0.006, pinned: true, scale: 2)
        #expect(landed == y + 1.0 / 128)
        #expect(next.y64 == landed)
    }

    @Test func wrapBranchesRetainUnroundedShift() {
        for (fraction, quant) in [(0.0, 0.0), (0.075, -0.0125), (0.495, 0.0125), (0.499, 0.0),
                                  (0.5, -0.0125), (0.501, -0.015), (1 - 1e-12, 0.0), (1e-12, 0.0)] {
            let value = SnapPhase.paired(phase: fraction, quant: quant, shift: 0)
            #expect(value.rigid == SnapPhase.wrapPhasePx(fraction + quant))
            #expect((-0.5..<0.5).contains(value.rigid))
            #expect(abs(Double(value.rigid) - value.exact - quant) <= 1.0 / 128 + 1e-9)
            #expect(abs(Double(value.shift) + value.exact - fraction) < 1e-9)
        }
        let a = SnapPhase.paired(phase: 0.5, quant: 0, shift: 492)
        #expect(a.combining(a) == SnapPhase.Value(rigid: 0, exact: 0, shift: 985))
        var pose = PixelSnap.Inherit()
        var expected = 0.0
        for amount in [15.075, 0.495, -0.5, 492.5, -15.075, -0.495, 0.5, -492.5] {
            expected += amount
            pose.shiftPhase(by: amount)
            #expect(abs(Double(pose.phaseShift) + pose.exactPhase - expected) < 1e-9)
            #expect(abs(Double(pose.phaseShift) + Double(pose.snapPhasePx) + pose.phaseError - expected) < 1e-9)
        }
        #expect(pose.phaseShift == 0)
        #expect(pose.exactPhase == 0)
        pose.combinePhase(a)
        pose.combinePhase(a)
        #expect(pose.phaseShift == 985)
        #expect(pose.exactPhase == 0)
        pose.placeAtAnchor()
        #expect(pose == PixelSnap.Inherit())
    }

    @Test func transientGrowthDoesNotReplaceSettledBaseline() {
        var phase = SnapPhase.unseen
        paint(&phase, 1, 300, [row(1, 400, 440)])
        let moving = row(1, 450, 490, dy: -20)
        let first = paint(&phase, 2, 330, [moving])
        #expect(first.rigid == -0.5)
        #expect(phase.needsSample(commitGen: 2, pinned: true, scale: 1.25))
        #expect(paint(&phase, 2, 330, [moving]) == first)
        let changedHeight = row(1, 450, 490, dy: -10, heightSettled: false)
        #expect(paint(&phase, 2, 340, [changedHeight]) == .zero)
        let landed = paint(&phase, 2, 350, [row(1, 450, 490)])
        #expect(landed.rigid == -0.5)
        #expect(landed.exact + Double(landed.shift) == 62.5)
        #expect(!phase.needsSample(commitGen: 2, pinned: true, scale: 1.25))
        #expect(paint(&phase, 3, 370, [row(1, 450, 490)]) == landed)
    }

    @Test func replacementReorderingAndCommonRows() {
        for count in [5, 80] {
            let old = (0..<count).map { index in row(UInt64(index + 1), Double(index * 20), Double(index * 20 + 20)) }
            var phase = SnapPhase.unseen
            paint(&phase, 1, 300, old)
            var current = old.dropLast().map { ScrollRowSample(edges: $0.edges.shifted(21)) }
            current.swapAt(current.count - 1, current.count - 2)
            current[current.count - 2].edges = current[current.count - 2].edges.shifted(-20)
            current[current.count - 1].edges = current[current.count - 1].edges.shifted(20)
            current.append(row(1000, 410, 420))
            current.append(row(1001, 420, 430))
            let value = paint(&phase, 2, 321, current)
            #expect(value.rigid == 0.25)
            #expect(value.exact + Double(value.shift) == 26.25)
        }
    }

    @Test func anchorShiftAndPinDoNotDoubleCount() {
        var phase = SnapPhase.unseen
        paint(&phase, 1, 200, [row(9, 500, 540)], pinned: false)
        phase.step(.anchorShift(21))
        let value = paint(&phase, 2, 221, [row(9, 521, 561)])
        #expect(value.rigid == 0.25)
        #expect(value.exact + Double(value.shift) == 26.25)
        phase.step(.concealed)
        #expect(phase.current == .zero)
    }

    @Test(arguments: [1.0, 1.1, 1.25, 1.5, 1.6, 1.75, 1.8, 2.0] as [Float])
    func tailGrowthAndMixedShiftCyclesDoNotRatchet(_ scale: Float) {
        var phase = SnapPhase.unseen
        var commit: UInt64 = 1
        var exact = 1366.375
        let baseY = 1644.25
        paint(&phase, commit, exact, [row(88, baseY, baseY + 120)], scale: scale)
        for _ in 0..<40 {
            commit += 1
            paint(&phase, commit, exact + 8.375, [row(88, baseY + 8.375, baseY + 128.375)], scale: scale)
            exact += 0.5
            commit += 1
            let value = paint(&phase, commit, exact, [row(88, baseY, baseY + 120)], scale: scale)
            #expect(value == .zero)
        }
        let initial = PixelHold.grid(exact, scale)
        var bottom = baseY + 120
        for k in 0..<80 {
            let dh = k < 40 ? 0.5 : -0.5
            exact += dh
            bottom += dh
            commit += 1
            let value = paint(&phase, commit, exact, [row(88, baseY, bottom)], scale: scale)
            let displacement = (PixelHold.grid(exact, scale) - initial) * Double(scale)
            #expect(abs(displacement - Double(value.shift) - Double(value.rigid)) < 1.0 / 128)
        }
        #expect(phase.current == .zero)
        var short = SnapPhase.unseen
        paint(&short, 1, 0, [row(8, 20, 40)], scale: scale)
        #expect(paint(&short, 2, 0, [row(8, 28.375, 48.375)], scale: scale) == .zero)
    }

    @Test func degenerateLayerStillTracksScale() {
        var glides = PixelSnap.Glides()
        let size = SIMD2<Float>(300, 200)
        let empty = SIMD4<Float>(4, 7, 4, 7)
        glides.beginFrame(t: 0, size: size)
        _ = glides.layer(id: NodeId(42), r: empty, unscaled: empty, rigid: .zero, cached: false, scale: 1)
        glides.beginFrame(t: 0.05, size: size)
        let layer = glides.layer(id: NodeId(42), r: empty, unscaled: empty, rigid: .zero, cached: false, scale: 1.2)
        #expect(glides.now[Int(layer - 1)].near == 0)
        #expect(glides.layers[NodeId(42)]?.phase == .moving(last: 0.05))
        glides.beginFrame(t: 0.1, size: size)
        let translated = empty + SIMD4(0, 50, 0, 50)
        _ = glides.layer(id: NodeId(42), r: translated, unscaled: translated, rigid: .zero, cached: false,
                         scale: 1.2, shiftIntY: 50)
        #expect(glides.layers[NodeId(42)]?.phase == .rest(since: 0.05))
    }

    @Test func wideNestedOriginsCancelWithoutLosingGridResidual() {
        var pose = PixelSnap.Inherit()
        pose.inScroll = true
        pose.scrollWide(by: -420_000_001.625)
        pose.scroll(1, by: 21.25)
        pose.scrollWide(by: 420_000_000.75)
        #expect(Double(pose.rigid.y) + pose.scrollRigidError == 20.375)
        #expect(pose.rigidPixels(scale: 1.25).y == 25.46875)
    }
}
