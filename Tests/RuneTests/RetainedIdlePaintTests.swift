import Testing
import RuneMotion
@testable import Rune

@Suite("Idle retained layers preserve independent paint updates", .serialized)
struct RetainedIdlePaintTests {
    private static func cycle(_ period: Float = 1) -> El<Void> {
        el().size(8, 8).bg(.white).a11yHidden().cycle(
            Cycle(period: period, phase: 0, stops: [(0, 0.2), (0.5, 1), (1, 0.2)], still: 0.5))
    }

    private static func spinner(_ key: String) -> El<Void> {
        let dots = (0..<3).map { index in
            DotCycleDot(x: 1 + Float(index) * 5, y: 5, size: 3, radius: 0.5, still: 0.5,
                        cycle: Cycle(period: 1.25, phase: Float(index) / 4,
                                     stops: [(0, 0.2), (0.5, 1), (1, 0.2)], still: 0.5))
        }
        return el().key(key).size(16, 16).pixelSnap(false)
            .dotCycle(DotCycle(view: 16, color: .white, fps: 30, dots: dots))
    }

    private static func island(_ id: RetainedLayerId, y: Float = 60) -> El<Void> {
        el().key("ret").absolute(x: 10, y: y).size(60, 40).bg(.black)
            .retainedLayer(RetainedLayerSpec(id: id, translation: Vec2(100, 0)))
    }

    @Test func independentLoopsMirrorIntoTheRetainedBaseBeforeWake() throws {
        func make() -> Runtime<Void> {
            Runtime(state: (), viewport: Vec2(320, 220), pixelScale: 1) { _, _ in
                el().sizeFull().bg(.black)
                    .child(Self.cycle().key("before").absolute(x: 12, y: 12))
                    .child(Self.island(501))
                    .child(Self.cycle(0.8).key("after").absolute(x: 12, y: 140))
            }
        }
        let runtime = make()
        var frame = runtime.renderFrame(at: 0)
        #expect(runtime.hasActiveRetainedLayers && !runtime.hasBusyRetainedLayers)
        let original = frame.instances
        let reference = make()
        _ = reference.renderFrame(at: 0)
        let paints = runtime.paintCount
        for step in 1...5 {
            let patched = try runtime.loopStep(frame: &frame, dt: 0.05).get()
            #expect(patched.count == 2)
            let fresh = reference.renderFrame(at: Double(step) * 0.05)
            #expect(frame.instances == fresh.instances)
            #expect(frame.marks == fresh.marks)
        }
        #expect(runtime.paintCount == paints)
        #expect(frame.instances != original)
        let dots = frame.instances.filter { $0.rect.z == 8 }
        #expect(dots.count == 2)
        runtime.presentSendProperty(.setTranslation(id: 501, target: Vec2(180, 0), spring: Spring(duration: 0.2)))
        #expect(runtime.hasBusyRetainedLayers)
        #expect(runtime.retainedFrame?.instances.filter { $0.rect.z == 8 } == dots)
        #expect(try refused(runtime, frame: &frame) == "retained present")
    }

    private func refused(_ runtime: Runtime<Void>, frame: inout RenderFrame) throws -> String {
        switch runtime.loopStep(frame: &frame, dt: 0.05) {
        case .failure(let error): return error.reason
        case .success: Issue.record("unexpected loop update"); return ""
        }
    }

    @Test func loopsInRetainedSlicesNeverPatchTheFlattenedStream() throws {
        let runtime = Runtime(state: (), viewport: Vec2(240, 160), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black)
                .child(el().key("ret").absolute(x: 10, y: 10).size(80, 60).bg(.white)
                    .child(Self.cycle().key("inner").absolute(x: 12, y: 12))
                    .retainedLayer(RetainedLayerSpec(id: 502, translation: Vec2(50, 0))))
        }
        var first = runtime.renderFrame(at: 0)
        #expect(!runtime.hasBusyRetainedLayers)
        #expect(try refused(runtime, frame: &first) == "retained present")
        let next = runtime.renderFrame(at: 0.25)
        #expect(next.instances != first.instances)
    }

    @Test func lengthChangingCanvasesSurviveRecompositionAndRejectBusyLayers() throws {
        let before = ShapeRevision(1), after = ShapeRevision(1)
        let runtime = Runtime(state: (), viewport: Vec2(320, 220), pixelScale: 1) { _, _ in
            let a: El<Void> = el().key("before").absolute(x: 10, y: 10).size(100, 24)
                .shapeWithRev(before) { _, _, spare in
                    var bar = spare.rect([0, 0, 10, 20], color: .black)
                    if before.get() == 2 { bar = bar.rect([20, 0, 10, 20], color: .white) }
                    return bar
                }
            let b: El<Void> = el().key("after").absolute(x: 10, y: 140).size(100, 24)
                .shapeWithRev(after) { _, _, spare in spare.rect([0, 0, Float(after.get()) * 10, 20], color: .white) }
            return el().sizeFull().bg(.black).child(a).child(Self.island(503)).child(b)
        }
        let initial = runtime.renderFrame(at: 0)
        #expect(runtime.hasActiveRetainedLayers && !runtime.hasBusyRetainedLayers)
        before.set(2)
        after.set(2)
        #expect(runtime.repaintDirtyVersionedShapes())
        #expect(runtime.lastRepaintSpliced)
        let spliced = try #require(runtime.versionedShapeFrame)
        #expect(spliced.instances.count == initial.instances.count + 1)
        #expect(spliced.instances.contains { $0.rect == SIMD4(110, 60, 60, 40) })
        #expect(spliced.instances.contains { $0.rect == SIMD4(30, 10, 10, 20) })
        #expect(spliced.instances.contains { $0.rect == SIMD4(10, 140, 20, 20) })
        runtime.presentSendProperty(.setTranslation(id: 503, target: Vec2(150, 0)))
        let moved = try #require(runtime.retainedFrame)
        #expect(moved.instances.contains { $0.rect == SIMD4(160, 60, 60, 40) })
        #expect(moved.instances.contains { $0.rect == SIMD4(30, 10, 10, 20) })
        #expect(moved.instances.contains { $0.rect == SIMD4(10, 140, 20, 20) })
        #expect(moved.marks == spliced.marks)
        runtime.presentSendProperty(.setTranslation(id: 503, target: Vec2(200, 0), spring: Spring(duration: 0.2)))
        #expect(runtime.hasBusyRetainedLayers)
        after.set(3)
        #expect(runtime.repaintDirtyVersionedShapes())
        #expect(!runtime.lastRepaintSpliced)
        let fresh = runtime.renderFrame(at: 1 / 60)
        #expect(fresh.instances.contains { $0.rect == SIMD4(30, 10, 10, 20) })
        #expect(fresh.instances.contains { $0.rect == SIMD4(10, 140, 30, 20) })
    }

    @Test func dirtyRetainedContentTriggersACapture() {
        let revision = ShapeRevision(1)
        let runtime = Runtime(state: (), viewport: Vec2(240, 160), pixelScale: 1) { _, _ in
            el().sizeFull().child(el().key("ret").size(90, 32).bg(.black)
                .child(el().key("chart").size(80, 20).shapeWithRev(revision) { _, _, spare in
                    spare.rect([0, 0, Float(revision.get()) * 10, 20], color: .white)
                })
                .retainedLayer(RetainedLayerSpec(id: 504, translation: Vec2(48, 0))))
        }
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.hasActiveRetainedLayers)
        revision.bump()
        #expect(runtime.repaintDirtyVersionedShapes())
        #expect(!runtime.lastRepaintSpliced)
        #expect(runtime.retainedFrame?.instances.contains { $0.rect.z == 20 && $0.rect.w == 20 } == true)
    }

    @Test func nativeDotsRespectTranslatedOcclusionAndWake() throws {
        let runtime = Runtime(state: (), viewport: Vec2(280, 200), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black)
                .child(Self.spinner("before").absolute(x: 10, y: 12))
                .child(Self.island(505))
                .child(Self.spinner("after").absolute(x: 10, y: 152))
        }
        runtime.nativeDotCycles = true
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.hostDotCycles.count == 2)
        runtime.presentSendProperty(.setTranslation(id: 505, target: Vec2(10, 0), spring: Spring(duration: 0.2)))
        #expect(runtime.hasBusyRetainedLayers)
        #expect(runtime.hostDotCycles.isEmpty)
        #expect(runtime.retainedFrame?.instances.filter { $0.rect.z == 3 }.count == 6)
        let covered = Runtime(state: (), viewport: Vec2(240, 160), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
                .child(Self.spinner("under").mark(201).absolute(x: 110, y: 20))
                .child(Self.island(507, y: 10))
        }
        covered.nativeDotCycles = true
        let frame = covered.renderFrame(at: 0)
        #expect(covered.hostDotCycles.isEmpty)
        #expect(frame.instances.filter { $0.rect.z == 3 }.count == 3)
        let coverIndex = try #require(frame.instances.firstIndex { $0.rect.z == 60 })
        let indices = try #require(covered.cyclePaintInfo().indices.last)
        #expect(Int(indices) < coverIndex && frame.marks[Int(indices)] == 201)
        let inside = Runtime(state: (), viewport: Vec2(240, 160), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
                .child(el().key("ret").size(60, 60).bg(.black)
                    .child(Self.spinner("inside").absolute(x: 8, y: 8))
                    .retainedLayer(RetainedLayerSpec(id: 506)))
        }
        inside.nativeDotCycles = true
        let captured = inside.renderFrame(at: 0)
        #expect(inside.hostDotCycles.isEmpty)
        #expect(captured.instances.filter { $0.rect.z == 3 }.count == 3)
    }

    @Test func manualBridgeBlocksLoopAndNativeDotOffload() throws {
        let runtime = Runtime(state: (), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black)
                .child(Self.cycle().key("spin").absolute(x: 10, y: 10))
                .child(Self.spinner("dc").absolute(x: 40, y: 10))
        }
        runtime.nativeDotCycles = true
        var frame = runtime.renderFrame(at: 0)
        #expect(runtime.hostDotCycles.count == 1)
        runtime.presentSendProperty(.setTranslation(id: 999, target: Vec2(10, 0)))
        #expect(runtime.hasBusyRetainedLayers)
        #expect(try refused(runtime, frame: &frame) == "retained present")
        _ = runtime.renderFrame(at: 0.05)
        #expect(runtime.hostDotCycles.isEmpty)
    }
}
