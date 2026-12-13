// crates/rune/src/runtime/paint/cycle/caret_shape_tests.rs
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Versioned shapes alongside recorded animation slots")
struct LoopShapeSpliceTests {
    private let dt = 1.0 / 60

    private final class Chart {
        let revision = ShapeRevision()
        var extraBar = false
        var builds = 0

        func view(spinner: Bool) -> El<Void> {
            let glyph = SVGIcon(viewBox: 16, paths: ["M8 2 A6 6 0 1 1 2 8"], strokeWidth: 2)
            let pulse = Cycle(period: 1, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], fps: 60)
            let motion: El<Void> = spinner
                ? icon(glyph, size: 16).key("spin").size(24, 24).color(.white).looping(.rotation(period: 1))
                : el().key("pulse").size(14, 14).bg(.white).a11yHidden().looping(.cycle(pulse))
            return col().key("root").sizeFull().p(8).gap(8)
                .child(motion)
                .child(el().key("bars").size(120, 24).shapeWithRev(revision) { size, _, spare in
                    self.builds += 1
                    let r = Float(self.revision.get())
                    let bars = spare.rect([0, 0, 12 + r * 6, size.y], color: .white)
                        .rect([50, 0, 16 + r * 4, size.y], color: .black)
                    return self.extraBar ? bars.rect([100, 0, 8, size.y], color: .white) : bars
                })
        }

        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1, reducedMotion: false) { _, _ in
                self.view(spinner: true)
            }
        }
    }

    private func compare(_ fast: RenderFrame, _ ordinary: RenderFrame,
                         source: SourceLocation = #_sourceLocation) {
        let exact = fast.instances.withUnsafeBytes { a in
            ordinary.instances.withUnsafeBytes { b in a.elementsEqual(b) }
        }
        #expect(exact, "cycle step disagrees with ordinary paint", sourceLocation: source)
        #expect(fast.marks == ordinary.marks, sourceLocation: source)
    }

    @Test func missedSpliceCannotBeReplacedByAnOlderFrame() throws {
        let chart = Chart()
        let runtime = chart.make()
        var frame = runtime.renderFrame(at: 0)
        var stale = frame
        chart.revision.bump()
        _ = try runtime.loopStep(frame: &frame, dt: dt).get()
        let time = runtime.currentTime
        let refusal = Result<[UInt32], LoopStepRefusal>.failure(.init("versioned shape changed"))
        #expect(runtime.loopStep(frame: &stale, dt: dt) == refusal)
        stale = frame
        stale.instances.removeLast()
        #expect(runtime.loopStep(frame: &stale, dt: dt) == refusal)
        stale = frame
        stale.marks.removeLast()
        #expect(runtime.loopStep(frame: &stale, dt: dt) == refusal)
        #expect(runtime.currentTime == time)
        #expect(chart.builds == 2)
        #expect(try runtime.loopStep(frame: &frame, dt: dt).get().count == 3)
    }

    @Test func fixedLengthEditsStayPatchedUntilTheNextPaint() throws {
        let chart = Chart(), oracle = Chart()
        let rt = chart.make(), ordinary = oracle.make()
        var frame = rt.renderFrame(at: 0)
        _ = ordinary.renderFrame(at: 0)
        let serial = rt.cyclePaintInfo().paint
        let paints = rt.paintCount, commits = rt.viewCommitCount
        chart.revision.bump()
        oracle.revision.bump()
        let patched = try rt.loopStep(frame: &frame, dt: dt).get()
        #expect(patched.count == 3)
        #expect(rt.cyclePaintInfo().paint == serial)
        #expect(rt.paintCount == paints && rt.viewCommitCount == commits)
        #expect(!rt.hasDirtyVersionedShape())
        #expect(chart.builds == 2)
        compare(frame, ordinary.renderFrame(at: dt))

        // No drawable was available for the first step. Its two chart
        // rectangles are still owed to the renderer on the next step.
        #expect(try rt.loopStep(frame: &frame, dt: dt).get() == patched)
        #expect(frame.instanceStream?.patched == patched)
        compare(frame, ordinary.renderFrame(at: dt * 2))

        chart.extraBar = true
        chart.revision.bump()
        let before = frame
        let time = rt.currentTime
        let failed = rt.loopStep(frame: &frame, dt: dt)
        #expect(failed == .failure(LoopStepRefusal("versioned shape changed")))
        #expect(rt.currentTime == time && rt.hasDirtyVersionedShape())
        compare(frame, before)
        let builds = chart.builds
        let hold = rt.withPassiveShapeMode(.hold) { rt.renderFrame(at: dt * 3) }
        #expect(chart.builds == builds)
        #expect(hold.instances.count == frame.instances.count)
        frame = rt.renderFrame(at: dt * 4)
        #expect(frame.instances.count == before.instances.count + 1)
        #expect(try rt.loopStep(frame: &frame, dt: dt).get().count == 1)
    }

    @Test func checkingDoesNotConsumeTheRevisionOrAdvanceTime() throws {
        let chart = Chart()
        let rt = chart.make()
        rt.loopCheck = LoopStepCheck()
        var frame = rt.renderFrame(at: 0)
        let before = frame
        chart.revision.bump()
        #expect(rt.loopStep(frame: &frame, dt: dt) == .failure(LoopStepRefusal("checked against an ordinary frame")))
        compare(frame, before)
        #expect(rt.currentTime == 0 && rt.hasDirtyVersionedShape())
        _ = rt.renderFrame(at: dt)
        let result = try #require(rt.loopChecked())
        #expect(result.count == 0 && result.worst == 0)
    }

    @Test func quietPromotionPreservesSpinnerAndAvoidsSecondPaint() throws {
        let chart = Chart(), oracle = Chart()
        let rt = chart.make(), ordinary = oracle.make()
        _ = rt.renderFrame(at: 0)
        _ = ordinary.renderFrame(at: 0)
        chart.revision.bump()
        oracle.revision.bump()
        _ = rt.withPassiveShapeMode(.hold) { rt.renderFrame(at: 0.1) }
        let count = rt.paintCount
        let serial = rt.cyclePaintInfo().paint
        #expect(rt.hasDirtyVersionedShape())
        #expect(rt.repaintDirtyVersionedShapes())
        #expect(rt.lastRepaintSpliced && rt.paintCount == count && rt.cyclePaintInfo().paint == serial)
        var frame = try #require(rt.versionedShapeFrame)
        compare(frame, ordinary.renderFrame(at: 0.1))
        _ = try rt.loopStep(frame: &frame, dt: dt).get()
    }

    @Test func browserPublishesAFullBaselineOnChartChanges() throws {
        let chart = Chart()
        let host = WebAppHost(spec: AppSpec(size: Vec2(200, 100), state: ()) { _, _ in chart.view(spinner: false) })
        let session = WebBrowserSession(host)
        _ = try host.renderGPUFrame(at: 0, allowCycle: true)
        let serial = try #require(session.cycles().paint?.serial)
        let count = host.runtime.paintCount
        chart.revision.bump()
        let frame = try host.renderGPUFrame(at: dt, allowCycle: true)
        #expect(!session.cycles().sampled)
        let updated = try #require(session.cycles().paint?.serial)
        #expect(updated != serial)
        #expect(frame.instances.contains { $0.rect.z == 18 })
        _ = try host.renderGPUFrame(at: dt * 2, allowCycle: true)
        #expect(session.cycles().sampled)
        #expect(host.runtime.paintCount == count)
    }

    @Test func browserDoesNotReduceRotationToAnEmptyOpacityPacket() throws {
        let chart = Chart()
        let host = WebAppHost(spec: AppSpec(size: Vec2(200, 100), state: ()) { _, _ in chart.view(spinner: true) })
        let session = WebBrowserSession(host)
        let first = try host.renderGPUFrame(at: 0, allowCycle: true)
        let next = try host.renderGPUFrame(at: dt, allowCycle: true)
        #expect(first.instances != next.instances)
        #expect(!session.cycles().sampled)
    }
}
