import Testing
@testable import Rune
import RuneMotion
import RuneRef

@Suite("Painting and sampling retained element subtrees")
struct RetainedCaptureTests {
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private static let red = Color(r: 1, g: 0, b: 0, a: 1)

    private func card(_ spec: RetainedLayerSpec, scale: Float = 1) -> Runtime<Int> {
        Runtime<Int>(state: 0, viewport: Vec2(240, 100), pixelScale: scale) { _, _ in
            col().sizeFull().child(
                el().key("card").size(32, 16).bg(Self.blue)
                    .help("Open").onClick { $0 += 1 }.retainedLayer(spec)
            )
        }
    }

    @Test(arguments: [Float(1), 1.5, 2])
    func nativePaintAndInputProjectFromSameUnmodifiedGeometry(_ scale: Float) throws {
        let rt = card(RetainedLayerSpec(id: 1, translation: Vec2(48, 24)), scale: scale)
        #expect(!rt.presentHasActiveExecutor())
        let output = rt.renderFrame(at: 0)
        let layer = try #require(rt.presentLayerContent(1))
        let base = try #require(layer.instances.first)
        let draw = try #require(output.instances.first)
        #expect(base.rect == SIMD4(0, 0, 32, 16) * scale)
        #expect(draw.rect == SIMD4(48, 24, 32, 16) * scale)
        #expect(output.instances.count == 1)
        #expect(output.marks.count == output.instances.count)
        #expect(layer.targets.count == 1)
        #expect(layer.helpTargets.count == 1)
        #expect(layer.targets.first?.localRect == PresentRect(0, 0, 32, 16))
        let element = try #require(rt.element(byKey: "card"))
        #expect(element.rect[0] == 48)
        #expect(element.rect[1] == 24)
        let center = Vec2(64, 32)
        guard case .hit(let selected) = rt.presentHitTest(HitQuery(point: center, eventTimeS: 0, kind: .press))
        else { Issue.record("Expected a hit in the sampled layer"); return }
        #expect(selected.target == layer.targets.first?.target)
        rt.pointerDown(at: Vec2(10, 10), at: 0.01)
        rt.pointerUp(at: Vec2(10, 10), at: 0.02)
        #expect(rt.state == 0)
        rt.pointerDown(at: center, at: 0.03)
        rt.pointerUp(at: center, at: 0.04)
        #expect(rt.state == 1)
    }

    @Test func noDoubleTranslationDuringRepeatedCachedFrames() throws {
        let rt = card(RetainedLayerSpec(id: 1, translation: Vec2(48, 24)))
        let original = rt.renderFrame(at: 0)
        let committed = rt.presentViewCommits()
        let key = try #require(rt.presentLayerContent(1)?.key)
        for tick in 1...6 {
            let at = Double(tick) / 60
            let repeated = rt.renderFrame(at: at)
            #expect(instancesBytesEq(original.instances, repeated.instances))
            #expect(original.marks == repeated.marks)
            #expect(rt.presentLayerContent(1)?.key == key)
        }
        #expect(rt.presentViewCommits() == committed)
        let before = try #require(rt.presentLatestFrame())
        _ = try #require(rt.presentSendProperty(.setTranslation(id: 1, target: Vec2(120, 16), spring: nil)))
        let moved = rt.renderFrame(at: 0.2)
        #expect(moved.instances.first?.rect == SIMD4(120, 16, 32, 16))
        #expect(rt.presentLayerContent(1)?.key == key)
        #expect(rt.presentLatestFrame()?.frameId != before.frameId)
        let entry = try #require(rt.element(byKey: "card"))
        #expect(entry.rect[0] == 120)
        let verify = rt.renderFrame(at: 0.25)
        #expect(instancesBytesEq(moved.instances, verify.instances))
    }

    @Test func isolatedGroupAndLateFallbackRetainDrawOrderAndMarks() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { mode, _ in
            let spec = RetainedLayerSpec(id: 4, translation: Vec2(20, 0), opacity: 0.5,
                                         traits: mode == 0 ? [] : .externalSurface)
            return col().sizeFull()
                .child(el().key("before").size(10, 10).bg(Self.red))
                .child(col().key("panel").size(64, 50).bg(Self.blue).retainedLayer(spec)
                    .child(el().key("inside").size(24, 12).bg(Self.red)))
                .child(el().key("after").size(10, 10).bg(Self.red))
        }
        let first = rt.renderFrame(at: 0)
        let content = try #require(rt.presentLayerContent(4))
        #expect(content.zSlot == 1)
        #expect(content.instances.count == 2)
        #expect(first.instances.count == 6)
        #expect(first.instances.count == first.marks.count)
        #expect(first.instances.map { $0.rect.x } == [0, 20, 20, 20, 0, 0])
        rt.update(at: 0.1) { state, _ in state = 1 }
        let fallback = rt.renderFrame(at: 0.1)
        #expect(rt.presentLayerContent(4) == nil)
        #expect(fallback.instances.count == fallback.marks.count)
        #expect(first.instances.map(\.rect) == fallback.instances.map(\.rect))
        #expect(first.instances.map(\.primitiveKind) == fallback.instances.map(\.primitiveKind))
        #expect(first.marks == fallback.marks)
        #expect(rt.element(byKey: "inside")?.rect[0] == 20)
    }

    @Test func webImageDescendantCannotRideAGPUProjection() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(120, 80)) { mode, _ in
            let child: El<Int> = el().size(28, 12).bg(Self.red)
            return col().sizeFull().child(
                col().key("panel").size(80, 60).bg(Self.blue)
                    .retainedLayer(RetainedLayerSpec(id: 3, translation: Vec2(12, 0)))
                    .child(mode == 0 ? child : child.webImage("photo.png")))
        }
        _ = rt.renderFrame(at: 0)
        #expect(rt.presentLayerContent(3) != nil)
        rt.update(at: 0.1) { state, _ in state = 1 }
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.presentLayerContent(3) == nil)
        #expect(rt.webImages().count == 1)
    }

    @Test func duplicateKeyDoesNotRemoveEarlierCapture() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(220, 120), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(el().key("first").size(20, 20).bg(Self.blue)
                    .retainedLayer(RetainedLayerSpec(id: 7, translation: Vec2(10, 0))))
                .child(el().key("second").size(30, 20).bg(Self.red)
                    .retainedLayer(RetainedLayerSpec(id: 7, translation: Vec2(40, 0))))
        }
        let output = rt.renderFrame(at: 0)
        let first = try #require(rt.presentLayerContent(7))
        #expect(first.instances.count == 1)
        #expect(first.instances.first?.rect.z == 20)
        #expect(output.instances.map(\.rect.x) == [10, 40])
        #expect(rt.element(byKey: "first")?.rect[0] == 10)
        #expect(rt.element(byKey: "second")?.rect[0] == 40)
    }

    @Test func hiddenFallbackDoesNotLeakDrawsOrHitTargets() throws {
        let rt = card(RetainedLayerSpec(id: 9, translation: Vec2(10, 12), opacity: 0, traits: .liveReflow))
        let output = rt.renderFrame(at: 0)
        #expect(output.instances.isEmpty)
        #expect(output.marks.isEmpty)
        #expect(rt.presentLayerContent(9) == nil)
        rt.pointerDown(at: Vec2(16, 13), at: 0.01)
        rt.pointerUp(at: Vec2(16, 13), at: 0.02)
        #expect(rt.state == 0)
    }

    @Test func retiringLastLayerRestoresNativeAndReleasesBridgeAtRest() throws {
        let rt = Runtime<Bool>(state: true, viewport: Vec2(150, 120), pixelScale: 1) { active, _ in
            let content: El<Bool> = el().key("box").size(16, 16).bg(Self.blue)
            let placed = active ? content.retainedLayer(RetainedLayerSpec(id: 1, translation: Vec2(8, 4))) : content
            return col().sizeFull().child(placed)
        }
        #expect(rt.renderFrame(at: 0).instances.first?.rect.x == 8)
        rt.trimUnused()
        #expect(rt.presentLayerContent(1) != nil)
        rt.update(at: 0.01) { active, _ in active = false }
        let plain = rt.renderFrame(at: 0.01)
        #expect(plain.instances.first?.rect.x == 0)
        #expect(rt.presentLayerContent(1) == nil)
        rt.rest()
        #expect(!rt.presentHasActiveExecutor())
        #expect(rt.retainedFrame == nil)
        #expect(rt.retainedPaint == nil)
    }
}
