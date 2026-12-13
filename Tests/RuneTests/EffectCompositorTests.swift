// crates/rune/src/compose/effect_tests.rs
import RuneRef
import Testing
@testable import Rune

@Suite("State-free effect painters")
struct EffectCompositorTests {
    private static let glow: UInt32 = 42
    private static let sparkle: UInt32 = 70_000

    private static func glowCard(_ node: El<Int>) -> El<Int> {
        node.effect(UInt64(glow)).effectBleed(12).effectBackdrop(true)
            .effectData([1, 2, 3, 4]).effectFallback(.white)
    }

    @Test func dynamicallyInstalledSlotMatchesTheAuthoredSlot() throws {
        func render(dynamic: Bool) throws -> EffectSlot {
            let rt = Runtime(state: 0, viewport: Vec2(200, 120)) { _, _ in
                let card: El<Int> = el().key("card").size(160, 80)
                return col().size(200, 120).child(dynamic ? card.fxDyn(Self.glowCard) : Self.glowCard(card))
            }
            let frame = rt.renderFrame(at: 0)
            return try #require(rt.effectSlot(mark: Self.glow, in: frame))
        }
        let direct = try render(dynamic: false)
        let dynamic = try render(dynamic: true)
        #expect(dynamic.mark == direct.mark)
        #expect(dynamic.rect == direct.rect)
        #expect(dynamic.scale == direct.scale)
        #expect(dynamic.data == direct.data)
        #expect(dynamic.data == SIMD4<Float>(1, 2, 3, 4))
    }

    private final class Painter: EffectPainter {
        var features: CompositorFeatures = .customClear
        var isAnimating = true
        var releases = 0
        var slots: [UInt32] = []
        var draws: [UInt32] = []
        var prepared = 0
        func prepare(_ frame: any PaintFrame) {
            prepared += 1
            slots = frame.effectSlots().map(\.mark)
            #expect(frame.effectSlot(mark: EffectCompositorTests.glow)?.data == SIMD4<Float>(1, 2, 3, 4))
            #expect(!frame.instances.isEmpty)
            #expect(frame.adapter() != nil)
        }
        func draw(_ pass: CompositorEffectPass, site: EffectSite) {
            #expect(pass.site.mark == site.mark)
            #expect(site.data == SIMD4<Float>(1, 2, 3, 4))
            draws.append(site.mark)
        }
        func releaseGpu() { releases += 1 }
    }

    @Test func installersAndAdaptersWorkAcrossModelTypes() {
        let registry = EffectRegistry()
        #expect(registry.isEmpty)
        #expect(!registry.drawsOwnContent)
        let installer: (EffectRegistry) -> Void = { $0.registerFn(Self.sparkle) { _, _ in } }
        registry.install(installer)
        let painter = Painter()
        registry.registerBoxed(Self.glow, painter)
        #expect(registry.contains(Self.sparkle))
        #expect(registry.count == 2)
        let first = StatelessCompositor<Int>(registry)
        let second = StatelessCompositor<String>(registry)
        #expect(first.features.contains(.customClear))
        #expect(second.isAnimating && first.drawsOwnContent)
        let app = App(title: "Registry", size: Vec2(20, 10), state: "") { _, _ in el() }
        let spec = AppWindowSpec.fromApp("effects", app).effectCompositor(registry)
        #expect(spec.compositor?.requiresPaintFrame == true)
        #expect(spec.compositor?.isAnimating == true)
        first.releaseGpu()
        #expect(painter.releases == 1)
        registry.registerFn(Self.glow) { _, _ in }
        #expect(!second.isAnimating)
        #expect(!first.features.contains(.customClear))
        #expect(registry.unregister(Self.glow))
        #expect(!registry.unregister(Self.glow))
        #expect(registry.unregister(Self.sparkle))
        #expect(!second.drawsOwnContent)
    }

    @MainActor @Test func browserEditsTheEmittedFrameAndExpiresTheBorrow() throws {
        final class Edit: EffectCompositor {
            var escaped: (any PaintFrame)?
            var editedRevision: UInt64?
            var calls = 0
            func render(frame: any PaintFrame) {
                calls += 1
                escaped = frame
                do {
                    let original = try frame.prepareUI().imageRevision
                    try frame.paintBuffersMut { paint in
                        let page = paint.images
                        let green = [SIMD4<UInt8>](repeating: [0, 255, 0, 255], count: page.width * page.height)
                        paint.images = RGBA8Atlas(width: page.width, height: page.height,
                                                  texels: green.withUnsafeBytes { Array($0) })
                    }
                    let edited = try frame.prepareUI().imageRevision
                    #expect(edited == original &+ 1)
                    editedRevision = edited
                } catch { Issue.record(error) }
                frame.drawUI()
            }
        }
        let paint = Edit()
        let red = RGBA8Atlas(texels: [255, 0, 0, 255])
        let app = App(title: "Image edits", size: Vec2(24, 16), state: "model") { _, _ in
            image(red).sizeFull()
        }.effectCompositor(paint)
        let host = WebAppHost(app: app)
        let frame = try host.renderGPUFrame(at: 0)
        #expect(paint.editedRevision == frame.imageRevision)
        let expired = try #require(paint.escaped)
        #expect(expired.instances.isEmpty)
        #expect(throws: CompositorError.expiredFrame) { try expired.paintBuffersMut { _ in } }
        let cpu = try host.renderFrame(at: 1)
        #expect(paint.calls == 2)
        #expect(cpu.pixel(x: 8, y: 8) == SIMD4<UInt8>(0, 255, 0, 255))
        #expect(paint.escaped?.instances.isEmpty == true)
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test func realGPUPreparesOnceAndDispatchesMatchingMarksInPaintOrder() throws {
        let registry = EffectRegistry(), painter = Painter()
        registry.register(Self.glow, painter)
        var actions: [UInt32] = []
        registry.registerFn(Self.sparkle) { _, site in actions.append(site.mark) }
        let app = App(title: "Effect slots", size: Vec2(48, 12), state: 0) { _, _ in
            row().size(48, 12).bg(.white)
                .child(el().size(8, 12).effect(UInt64(Self.glow)).effectData([1, 2, 3, 4]))
                .child(el().size(8, 12).effect(UInt64(Self.sparkle)))
                .child(el().size(8, 12).effect(777))
                .child(el().size(8, 12).effect(UInt64(Self.glow)).effectData([1, 2, 3, 4]))
        }.effectCompositor(registry)
        var args = ToolingArgs()
        args.pixelScale = 1
        args.requireGPU = true
        let result = try HeadlessRunner.run(app, args: args)
        #expect(painter.prepared == 1)
        #expect(painter.slots == [Self.glow, Self.sparkle, 777, Self.glow])
        #expect(painter.draws == [Self.glow, Self.glow])
        #expect(actions == [Self.sparkle])
        #expect(result.finalFrame.pixel(x: 44, y: 6) == SIMD4<UInt8>(255, 255, 255, 255))
    }
    #endif
}
