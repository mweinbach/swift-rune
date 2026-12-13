import Testing
import RuneMotion
@testable import Rune

@Suite("GPU presence scale and subtree stability")
struct PresenceScaleTests {
    private static let transition = Transition.opacity.combined(with: .scale(0.97)).springs(
        SpringPair(enter: Spring(duration: 0.24, bounce: 0), exit: Spring(duration: 0.2, bounce: 0)))
    private static let blue = Color(r: 0.1, g: 0.15, b: 0.25, a: 1)
    private static let red = Color(r: 0.85, g: 0.2, b: 0.2, a: 1)
    private let tick = 1.0 / 60

    private func page(_ kind: RendererKind = .gpu) -> Runtime<Bool> {
        let runtime = Runtime<Bool>(state: false, viewport: Vec2(320, 240), pixelScale: 2) { open, _ in
            var root: El<Bool> = col().key("root").size(320, 240)
                .child(el().key("behind").absolute(x: 0, y: 0).size(320, 240).bg(Self.blue))
            if open {
                let button: El<Bool> = el().key("btn").size(120, 36).bg(.white).hit()
                let title: El<Bool> = text("Detail Page").key("title")
                    .font(TextStyle(size: 16, weight: 600)).color(.white)
                let panel: El<Bool> = col().key("detail").absolute(x: 0, y: 0).size(320, 240)
                    .p(16).gap(8).bg(Self.red).transition(Self.transition).child(title).child(button)
                root = root.child(panel)
            }
            return root
        }
        runtime.setRendererKind(kind)
        _ = runtime.renderFrame(at: 0)
        runtime.update(at: 0) { state, _ in state = true }
        return runtime
    }

    @Test func opacityAndScaleUseOneTurnAndUnchangedInnerContent() throws {
        let runtime = page()
        var reference: [UInt8]?
        var observed = 0
        for i in 1...12 {
            let frame = runtime.renderFrame(at: Double(i) * tick)
            let detail = try #require(runtime.element(byKey: "detail"))
            if detail.opacity <= 0.01 || detail.opacity >= 0.99 || abs(detail.scale - 1) < 1e-4 { continue }
            let starts = frame.instances.indices.filter { frame.instances[$0].params.y == KIND_LAYER }
            try #require(starts.count == 1)
            let marker = frame.instances[starts[0]]
            #expect(marker.isAffineLayer && marker.fill.x == 1)
            #expect(abs(marker.border.x - detail.scale) < 1e-4)
            #expect(abs(marker.border.w - detail.scale) < 1e-4)
            #expect(abs(marker.fill.w - detail.opacity) < 1e-4)
            let start = starts[0] + 1
            let end = try #require(frame.instances[start...].firstIndex { $0.params.y == KIND_LAYER_END })
            let content = frame.instances[start..<end]
            #expect(content.contains { $0.params.y == KIND_GLYPH })
            let bytes = content.withUnsafeBytes { Array($0) }
            if let reference { #expect(bytes == reference) }
            else { reference = bytes }
            let button = try #require(runtime.element(byKey: "btn"))
            #expect(abs(button.scale - detail.scale) < 1e-4)
            let center = Vec2(button.rect[0] + button.rect[2]/2, button.rect[1] + button.rect[3]/2)
            #expect(runtime.hitTestElement(at: center)?.key == "btn")
            let motion = runtime.motionElements().first { runtime.elementPath($0.id)?.key == "btn" }
            #expect(motion?.scale == button.scale)
            observed += 1
        }
        #expect(observed >= 4)
        let settled = runtime.renderFrame(at: 3)
        #expect(!settled.instances.contains { $0.params.y == KIND_LAYER })
        let settledBytes = settled.instances.dropFirst().withUnsafeBytes { Array($0) }
        #expect(reference == settledBytes)
        let cpu = page(.cpu)
        for i in 1...8 {
            let output = cpu.renderFrame(at: Double(i) * tick)
            #expect(!output.instances.contains { $0.isAffineLayer })
        }
    }

    #if canImport(CRuneOffscreenGL) || canImport(Metal)
    @Test @MainActor func liveTextSiblingsUseOneColdTargetThroughoutTheSpring() throws {
        let renderer = try OffscreenGPURenderer()
        let runtime = page()
        var samples = 0
        var previous: UInt8 = 0
        for i in 1...12 {
            let frame = try renderer.frame(runtime, at: Double(i) * tick)
            guard frame.instances.contains(where: { $0.isAffineLayer }) else { continue }
            let pixels = try renderer.renderOffscreen(frame)
            #expect(renderer.layerStats().extraPasses == (samples == 0 ? 1 : 0))
            let red = pixels.pixel(x: 360, y: 260).x
            #expect(red >= previous)
            previous = red
            samples += 1
        }
        #expect(samples >= 4 && previous > 160)
    }
    #endif

    @Test func onlyPresenceScaleSelectsHardwareInterpolation() throws {
        let rect = SIMD4<Float>(0, 0, 10, 10)
        var manual = RenderInstance.beginLayer(bounds: rect, clip: NO_CLIP).affine([1, 0, 0, 1, 2, 1])
        func flag(_ marker: RenderInstance) -> Float? {
            ProjectedLayerUniforms(instance: marker, source: rect, contentSize: SIMD2(10, 10), hole: .zero)?.inverse0.w
        }
        #expect(flag(manual) == 0)
        manual.fill.x = 1
        #expect(flag(manual) == 1)
        let perspective = RenderInstance.beginLayer(bounds: rect, clip: NO_CLIP)
            .perspective([1, 0, 0, 0, 1, 0, 0.001, 0, 1])
        #expect(flag(perspective) == 0)
    }

    @Test func turnsOnlyFoldOpacityOutsideIndependentClipAndBackdropPasses() throws {
        for mode in 0..<4 {
            let rt = Runtime<Void>(state: (), viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
                var panel: El<Void> = col().size(160, 100).bg(Self.red).rotate(0.2).opacity(0.6)
                    .child(el().size(80, 40).bg(Self.blue)).child(el().size(80, 40).bg(.white))
                if mode == 1 { panel = panel.clipRounded(12) }
                if mode == 2 { panel = panel.backdropBlur(8) }
                if mode == 3 { panel = panel.effect(3).effectBackdrop().effectAppliesOpacity() }
                return panel
            }
            let frame = rt.renderFrame(at: 0)
            let layers = frame.instances.filter { $0.params.y == KIND_LAYER }
            try #require(layers.count == (mode == 0 ? 1 : 2))
            #expect(layers[0].layerTransform != nil)
            if mode == 0 { #expect(layers[0].fill.w == 0.6) }
            else {
                #expect(layers[0].fill.w == 1 && layers[1].fill.w == 0.6)
                if mode == 1 { #expect(layers[1].fade.w != 0) }
            }
        }
    }

    @Test func nativePlacementsAndScreenUnitDescendantsKeepTheirOwnGeometry() throws {
        for mode in 0..<6 {
            let rt = Runtime<Bool>(state: false, viewport: Vec2(240, 180), pixelScale: 1) { open, _ in
                var root: El<Bool> = col().key("root").size(240, 180)
                if open {
                    var child: El<Bool> = el().size(60, 30).bg(Self.blue)
                    switch mode {
                    case 0: child = text("screen").screenText()
                    case 1: child = child.nativeView(NativeView())
                    case 2: child = child.nativeSurface(NativeSurface())
                    case 3: child = child.effect(7)
                    case 4: child = child.backdropBlur(4)
                    default: child = child.scaleMode(.screenUnits)
                    }
                    root = root.child(col().key("panel").size(200, 120).bg(Self.red)
                        .transition(Self.transition).child(child))
                }
                return root
            }
            _ = rt.renderFrame(at: 0)
            rt.update(at: 0) { state, _ in state = true }
            _ = rt.renderFrame(at: tick)
            let frame = rt.renderFrame(at: 2 * tick)
            let panel = try #require(rt.element(byKey: "panel"))
            #expect(panel.opacity > 0.01 && panel.opacity < 0.99 && abs(panel.scale - 1) > 1e-4)
            #expect(!frame.instances.contains { $0.isAffineLayer })
        }
    }

    @Test func aNoncontiguousScreenTextExitAlsoBlocksHoisting() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(240, 180), pixelScale: 1) { mode, _ in
            var root: El<Int> = col().key("root").size(240, 180)
            if mode >= 1 {
                var panel: El<Int> = col().key("panel").size(200, 120).bg(Self.red)
                    .transition(Self.transition).child(el().key("keep").size(40, 20).bg(Self.blue))
                if mode == 1 {
                    panel = panel.child(text("Pinned").key("pinned").screenText().transition(.opacity))
                }
                root = root.child(panel)
            }
            return root.child(el().key("after").size(20, 20).bg(Self.blue))
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0) { state, _ in state = 1 }
        _ = rt.renderFrame(at: tick)
        _ = rt.renderFrame(at: 2 * tick)
        rt.update(at: 2 * tick) { state, _ in state = 2 }
        let frame = rt.renderFrame(at: 3 * tick)
        let panel = try #require(rt.element(byKey: "panel"))
        #expect(panel.opacity > 0.01 && panel.opacity < 0.99 && abs(panel.scale - 1) > 1e-4)
        #expect(rt.element(byKey: "pinned")?.exiting == true)
        #expect(!frame.instances.contains { $0.isAffineLayer })
    }
}
