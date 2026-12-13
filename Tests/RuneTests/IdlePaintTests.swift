// crates/rune/src/runtime/frame/idle_paint_tests.rs
import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Quiet timer paint reuse", .serialized)
struct IdlePaintTests {
    private struct State {
        var polls = 0
        var tick = 0
        var edit = TextEdit("draft")
    }

    private func held<S>(_ rt: Runtime<S>, at time: Double) -> RenderFrame {
        rt.withPassiveShapeMode(.hold) { rt.renderFrame(at: time) }
    }

    private func same(_ actual: RenderFrame, _ expected: RenderFrame,
                      at source: SourceLocation = #_sourceLocation) {
        let match = actual.instances.withUnsafeBytes { lhs in
            expected.instances.withUnsafeBytes { rhs in lhs.elementsEqual(rhs) }
        }
        #expect(match, sourceLocation: source)
        #expect(actual.marks == expected.marks, sourceLocation: source)
        #expect(actual.filters == expected.filters, sourceLocation: source)
        #expect(actual.surfaces.count == expected.surfaces.count, sourceLocation: source)
    }

    @Test func ordinaryDrawReusesPaintAndSplicesOnlyTheChangedChart() {
        let revision = ShapeRevision()
        func chart() -> Runtime<State> {
            Runtime(state: State(), viewport: Vec2(80, 20), pixelScale: 1) { _, _ in
                col().key("root").child(el().key("chart").size(80, 20)
                    .shapeWithRev(revision) { _, _, sh in
                        sh.rect([0, 0, 8 + Float(revision.get()), 20], color: .white)
                    })
            }
        }
        let rt = chart()
        let first = rt.renderFrame(at: 0)
        let paints = rt.paintCount
        let commits = rt.commitCount
        same(rt.renderFrame(at: 0.016), first)
        #expect(rt.idleBuildSkips == 1)
        #expect(rt.paintCount == paints)
        revision.bump()
        let second = rt.renderFrame(at: 0.032)
        #expect(second.instances != first.instances)
        #expect(rt.commitCount == commits)
        #expect(rt.lastRepaintSpliced)
        #expect(!rt.hasDirtyVersionedShape())
        #expect(rt.paintKeepLastMisses == 1)
        same(second, chart().renderFrame(at: 0))
        same(rt.renderFrame(at: 0.048), second)
        #expect(rt.idleBuildSkips == 2)
    }

    @Test func timerStillPollsAndDoesNotConsumeAQueuedPassiveRevision() throws {
        let revision = ShapeRevision()
        let chart = El<State>().key("spark").size(100, 20).shapeWithRev(revision) { _, _, sh in
            sh.rect([0, 0, 10 + Float(revision.get()), 15], color: .white)
        }
        let rt = Runtime(state: State(), viewport: Vec2(220, 200), pixelScale: 1) { state, _ in
            var list: El<State> = col().key("list").size(200, 120).scroll()
            for i in 0..<6 {
                list = list.child(text("row \(i) (t=\(state.tick))").key("row-\(i)").h(25))
            }
            return col().key("root").sizeFull().child(list)
                .child(textInput(key: "composer", \State.edit).label("composer").size(200, 28))
                .child(chart)
        }
        rt.poll = { state, _, tx in
            state.polls += 1
            tx.wakeAfter(0.075)
            return false
        }
        let first = rt.renderFrame(at: 0)
        let initial = rt.paintCount
        let commit = rt.commitCount
        for step in 1...5 {
            revision.bump()
            let result = held(rt, at: 0.075 * Double(step))
            same(result, first)
            #expect(rt.paintCount == initial)
            #expect(rt.commitCount == commit)
            #expect(rt.idleBuildSkips == UInt64(step))
            #expect(rt.paintKeepLastKept == rt.flatNodes.count)
            #expect(rt.paintKeepLastMisses == 0)
        }
        #expect(rt.state.polls >= 6)
        #expect(rt.hasDirtyPassiveShape())
        rt.update(at: 0.46) { $0.tick = 1; $1.instant() }
        let changed = held(rt, at: 0.46)
        #expect(changed.instances != first.instances)
        #expect(rt.repaintDirtyVersionedShapes())
        #expect(rt.lastRepaintSpliced)
        let spliced = try #require(rt.versionedShapeFrame)
        let paints = rt.paintCount
        revision.bump()
        let next = held(rt, at: 0.52)
        same(next, spliced)
        #expect(rt.paintCount == paints)
        #expect(rt.idleBuildSkips == 6)
        #expect(rt.hasDirtyPassiveShape())
    }

    @Test func aHardBlinkKeepsItsDeadlineAndAnImageRefreshKeepsTheCaret() throws {
        let pixels = Pixels.fromRGBA(width: 4, height: 4, rgba: Array(repeating: 255, count: 64))
        let rt = Runtime(state: State(), viewport: Vec2(220, 120), pixelScale: 1) { _, _ in
            col().sizeFull().child(textInput(key: "field", \State.edit)
                .size(200, 40).autofocus(true).caretBlink(true).caretColor(.white))
                .child(el().key("image").size(40, 40).pixels(pixels))
        }
        rt.nonactivatingOverlay = true
        rt.setLiveVisible(true)
        rt.setSystemCaretBlink((0.53, 0.53))
        let first = rt.renderFrame(at: 0)
        let due = try #require(rt.caretBlinkWakeDeadline())
        let paints = rt.paintCount
        for time in [0.06, 0.12, 0.18] {
            same(held(rt, at: time), first)
            #expect(rt.caretBlinkWakeDeadline() == due)
        }
        #expect(rt.paintCount == paints)
        #expect(rt.idleBuildSkips == 3)
        let hidden = held(rt, at: due)
        #expect(rt.paintCount == paints + 1)
        #expect(hidden.instances != first.instances)
        let nextDue = try #require(rt.caretBlinkWakeDeadline())
        same(held(rt, at: due + 0.06), hidden)
        #expect(rt.paintCount == paints + 1)
        let color: [UInt8] = [55, 255, 33, 255]
        pixels.set(width: 4, height: 4, rgba: Array(repeating: color, count: 16).flatMap { $0 })
        let refreshed = held(rt, at: due + 0.12)
        same(refreshed, hidden)
        #expect(refreshed.imageRevision != hidden.imageRevision)
        #expect(rt.caretBlinkWakeDeadline() == nextDue)
        #expect(rt.pixelsBuildSkips == 1)
        #expect(rt.paintCount == paints + 1)
        pixels.set(width: 8, height: 4, rgba: Array(repeating: 255, count: 128))
        _ = held(rt, at: due + 0.18)
        #expect(rt.paintCount == paints + 2)
        let blend = rt.srgbBlend
        rt.setSrgbBlend(!blend)
        let recolored = held(rt, at: due + 0.24)
        #expect(recolored.srgbBlend != blend)
        #expect(rt.paintCount == paints + 3)
    }

    @Test func pageScrollInvalidatesAnOtherwiseIdenticalWindow() throws {
        let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().key("doc").size(200, 1200)
                .child(el().key("top").size(200, 60).bg(.white))
                .child(el().key("mid").size(200, 60).bg(.black))
        }
        rt.pageMode()
        _ = rt.setPageBand(200, view: 200)
        let first = rt.renderFrame(at: 0)
        let y = try #require(first.instances.first?.rect.y)
        let paints = rt.paintCount
        #expect(rt.canHoldPassiveShapes)
        same(held(rt, at: 0.06), first)
        #expect(rt.paintCount == paints)
        #expect(rt.setPageScroll(30))
        let moved = held(rt, at: 0.076)
        #expect(rt.paintCount == paints + 1)
        let y2 = try #require(moved.instances.first?.rect.y)
        #expect(abs(y2 - (y - 30)) < 0.001)
    }

    @Test func aLiveShapeCannotMaskPageMotionInTheSameFrame() throws {
        let revision = LiveRev()
        let rt = Runtime(state: (), viewport: Vec2(200, 200), pixelScale: 1) { _, _ in
            col().key("doc").size(200, 1200)
                .child(el().key("top").size(200, 60).bg(.white))
                .child(el().key("shape").size(200, 60).shapeWithLive(revision) { _, _, s in
                    s.rect([0, 0, 20 + Float(revision.get()), 20], color: .black)
                })
        }
        rt.pageMode()
        _ = rt.setPageBand(200, view: 200)
        let first = rt.renderFrame(at: 0)
        let top = try #require(first.instances.first?.rect.y)
        let paints = rt.paintCount
        revision.bump()
        #expect(rt.setPageScroll(30))
        let moved = held(rt, at: 0.05)
        #expect(rt.paintCount == paints + 1)
        #expect(rt.activeShapeSplices == 0)
        #expect(!rt.hasDirtyActiveShape())
        let next = try #require(moved.instances.first?.rect.y)
        #expect(abs(next - (top - 30)) < 0.001)
    }

    @Test func activeRevisionIsDetectedEvenIfTheHostAlreadyDrainedItsWake() throws {
        let active = LiveRev()
        let passive = ShapeRevision()
        func make(_ p: ShapeRevision) -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(160, 100), pixelScale: 1) { _, _ in
                col().sizeFull().child(el().key("live").size(120, 24).shapeWithLive(active) { _, _, s in
                    s.rect([0, 0, 20 + Float(active.get()), 20], color: .white)
                }).child(el().key("passive").size(120, 24).shapeWithRev(p) { _, _, s in
                    s.rect([0, 0, 12 + Float(p.get()), 18], color: .black)
                })
            }
        }
        let rt = make(passive)
        rt.setLiveVisible(true)
        let first = rt.renderFrame(at: 0)
        passive.bump()
        same(held(rt, at: 0.05), first)
        #expect(rt.idleBuildSkips == 1)
        active.bump()
        #expect(rt.liveLane.take())
        let live = held(rt, at: 0.10)
        #expect(rt.idleBuildSkips == 1)
        #expect(rt.activeShapeSplices == 1)
        #expect(!rt.hasDirtyActiveShape() && rt.hasDirtyPassiveShape())
        same(live, make(ShapeRevision()).renderFrame(at: 0))
        #expect(rt.repaintDirtyVersionedShapes())
        let promoted = try #require(rt.versionedShapeFrame)
        same(promoted, make(passive).renderFrame(at: 0))
        same(held(rt, at: 0.15), promoted)
        #expect(rt.idleBuildSkips == 2)
        #expect(rt.paintCount == 1)
    }

    @Test func consumedLiveWakeWithoutMutationKeepsTheQuietFrame() {
        let opacity = Live<Float>(0.8), label = LiveText("stationary")
        let runtime = Runtime(state: (), viewport: Vec2(240, 80), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().size(40, 20).bg(.white).liveOpacity(opacity.binding))
                .child(text("").size(200, 30).liveText(label))
        }
        let first = held(runtime, at: 0)
        _ = held(runtime, at: 0.02)
        let paints = runtime.paintCount, skips = runtime.idleBuildSkips
        _ = opacity.set(0.8)
        runtime.liveLane.waker.notify()
        let quiet = held(runtime, at: 0.04)
        same(quiet, first)
        #expect(runtime.paintCount == paints)
        #expect(runtime.idleBuildSkips == skips + 1)
        _ = label.set("new value")
        let changed = held(runtime, at: 0.06)
        #expect(changed.instances != quiet.instances)
        #expect(runtime.paintCount == paints + 1)
        _ = opacity.set(0.4)
        let dimmed = held(runtime, at: 0.08)
        #expect(dimmed.instances != changed.instances)
        #expect(runtime.paintCount == paints + 2)
    }

    @Test func latePixelsAndNewLiveContentInvalidateHeldOutput() {
        let px = Pixels()
        let label = LiveText("old")
        let opacity = Live<Float>(1)
        let rt = Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            col().sizeFull().child(el().key("late").size(64, 32).pixels(px))
                .child(text("placeholder").key("label").size(160, 28).liveText(label))
                .child(el().key("dot").size(10, 10).bg(.white).liveOpacity(opacity.binding))
        }
        let empty = rt.renderFrame(at: 0)
        px.set(width: 8, height: 4, rgba: Array(repeating: 255, count: 128))
        let filled = held(rt, at: 0.1)
        #expect(filled.instances != empty.instances)
        #expect(filled.instances.contains { $0.params.y == KIND_IMAGE })
        #expect(rt.paintCount == 2)
        _ = label.set("a much longer label")
        let changed = held(rt, at: 0.2)
        #expect(changed.instances != filled.instances)
        #expect(rt.paintCount == 3)
        _ = opacity.set(0.4)
        px.set(width: 8, height: 4, rgba: Array(repeating: 120, count: 128))
        let faded = held(rt, at: 0.3)
        #expect(faded.instances != changed.instances)
        #expect(rt.paintCount == 4)
        #expect(rt.pixelsBuildSkips == 0 && rt.idleBuildSkips == 0)
        rt.releaseHidden()
        #expect(rt.idlePaint.frame == nil && rt.idlePaint.reference == nil)
    }

    @Test func aDirectFieldEditAndALiveShapeBothReachTheFrame() {
        let rev = LiveRev()
        func make(_ edit: String) -> Runtime<State> {
            Runtime(state: State(edit: TextEdit(edit)), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
                col().sizeFull()
                    .child(textInput(key: "field", \State.edit).size(190, 30))
                    .child(el().key("plot").size(140, 30).shapeWithLive(rev) { _, _, s in
                        s.rect([0, 0, 10 + Float(rev.get()), 20], color: .white)
                    })
            }
        }
        let rt = make("old")
        _ = rt.renderFrame(at: 0)
        rev.bump()
        rt.state.edit = TextEdit("new value")
        let changed = held(rt, at: 0.1)
        #expect(rt.paintCount == 2)
        #expect(!rt.hasDirtyActiveShape())
        #expect(rt.activeShapeSplices == 0)
        let control = make("old")
        _ = control.renderFrame(at: 0)
        control.state.edit = TextEdit("new value")
        same(changed, control.renderFrame(at: 0.1))
    }

    @Test func directSwiftFieldChangesAndInputKeepTheirEffects() {
        let rt = Runtime(state: State(), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            col().sizeFull().child(textInput(key: "field", \State.edit).size(190, 30))
        }
        let first = rt.renderFrame(at: 0)
        same(held(rt, at: 0.1), first)
        #expect(rt.paintCount == 1)
        rt.state.edit = TextEdit("other")
        let changed = held(rt, at: 0.2)
        #expect(rt.paintCount == 2)
        #expect(changed.instances != first.instances)
        rt.pointerMove(to: Vec2(20, 20), at: 0.3)
        _ = held(rt, at: 0.3)
        #expect(rt.paintCount == 3)
    }

    @Test func referenceFramesCanRefreshColorWithoutChangingGeometry() {
        let px = Pixels.fromRGBA(width: 4, height: 4, rgba: Array(repeating: 225, count: 64))
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
                row().sizeFull().child(el().size(50, 40).bg(.white))
                    .child(el().key("picture").size(80, 64).pixels(px))
            }
        }
        let rt = make()
        let first = rt.frame(at: 0)
        let held = rt.withPassiveShapeMode(.hold) { rt.frame(at: 0.1) }
        #expect(first == held)
        #expect(rt.paintCount == 1 && rt.idleBuildSkips == 1)
        px.set(width: 4, height: 4, rgba: Array(repeating: 112, count: 64))
        let next = rt.frame(at: 0.2)
        #expect(rt.paintCount == 1 && rt.pixelsBuildSkips == 1)
        #expect(first.images != next.images)
        #expect(first.primitives == next.primitives)
        #expect(next == make().frame(at: 0))
        // Switching renderers can never borrow a frame in the other representation.
        _ = rt.withPassiveShapeMode(.hold) { rt.renderFrame(at: 0.3) }
        #expect(rt.paintCount == 2)
        _ = rt.withPassiveShapeMode(.hold) { rt.frame(at: 0.4) }
        #expect(rt.paintCount == 3)
    }
}
