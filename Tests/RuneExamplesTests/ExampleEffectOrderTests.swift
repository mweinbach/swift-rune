import Testing
@testable import Rune
import RuneFX
import RuneRef
@testable import RuneLab
@testable import RuneMotionBento
@testable import RuneOdometer
@testable import RuneShowreel

@MainActor
@Suite("Effect slots and controls in the upstream demos")
struct ExampleEffectOrderTests {
    @Test func showreelPutsBackdropReadersAfterTheirSources() throws {
        func slots(_ scene: ShowreelScene) -> [EffectSlot] {
            let model = ShowreelState(scene: scene, t: scene.defaultTime)
            let runtime = Runtime(state: model, viewport: Vec2(960, 540), pixelScale: 1, view: showreelView)
            return runtime.effectSlots(in: runtime.renderFrame(at: scene.defaultTime))
        }

        let glass = slots(.glass)
        #expect(glass.first?.mark == ShowreelEffect.mesh.rawValue)
        let panel = try #require(glass.dropFirst().first)
        #expect(panel.mark == ShowreelEffect.fluted.rawValue)
        #expect(panel.backdrop)
        let thumbnails = glass.dropFirst(2)
        #expect(!thumbnails.isEmpty)
        #expect(thumbnails.allSatisfy { $0.mark == ShowreelEffect.mesh.rawValue })
        let fire = slots(.fire)
        #expect(fire.map(\.mark) == [ShowreelEffect.glow, .fire, .haze].map(\.rawValue))
        #expect(fire.last?.backdrop == true)
        let flames = try #require(fire.first { $0.mark == ShowreelEffect.fire.rawValue })
        let haze = try #require(fire.first { $0.mark == ShowreelEffect.haze.rawValue })
        #expect(flames.bleed >= (flames.data.x * 2.6 + 12) * flames.scale)
        #expect(haze.bleed >= (haze.data.x + 4) * haze.scale)
        let tabs = slots(.tabs)
        let lenses = tabs.filter { $0.mark == ShowreelEffect.lens.rawValue }
        #expect(lenses.count == 2)
        #expect(lenses.allSatisfy { $0.backdrop })
        let bar = try #require(lenses.first)
        #expect(bar.data.z == 42)
        #expect(bar.bleed >= bar.data.z - bar.rect.w / (2 * bar.scale))

        let shock = slots(.shock)
        #expect(shock.filter { $0.mark == ShowreelEffect.mesh.rawValue }.count == 15)
        let ripples = shock.filter { $0.mark == ShowreelEffect.shock.rawValue }
        #expect(ripples.count == 3)
        #expect(ripples.allSatisfy { $0.backdrop })
        for scene: ShowreelScene in [.pricing, .ask, .fire, .deploy, .keys] {
            let glows = slots(scene).filter { $0.mark == ShowreelEffect.glow.rawValue }
            #expect(!glows.isEmpty)
            for glow in glows {
                #expect(glow.bleed >= glow.data.w * GlowParams.Defaults.reach)
            }
        }
        let keys = slots(.keys)
        #expect(keys.filter { $0.mark == ShowreelEffect.chrome.rawValue }.count == 2)
        #expect(keys.filter { $0.mark == ShowreelEffect.glow.rawValue }.count == 16)
    }

    #if canImport(Metal) || ((os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL))
    @Test func showreelActuallyPaintsBetweenOrdinaryDraws() throws {
        let runtime = Runtime(state: ShowreelState(), viewport: Vec2(96, 60), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.black)
                .child(showreelEffect(.mesh, [1, 0.5, 1, 0.25]).absolute(x: 8, y: 4).size(80, 52))
                .child(el().absolute(x: 42, y: 26).size(12, 8).bg(.white))
        }
        let gpu = try OffscreenGPURenderer()
        let gfx = ShowreelCompositor()
        defer { gfx.releaseGpu() }
        let frame = runtime.renderFrame(at: 0)
        let first = try #require(runtime.effectSlots(in: frame).first)
        #expect(first.index > 0)
        let (pixels, _) = try gpu.renderOffscreen(frame, compositor: AnyCompositor(gfx), runtime: runtime, at: 0, dt: 0)
        #expect(gfx.lastRenderError == nil)
        #expect(gfx.hasFx)
        #expect(pixels.pixel(x: 3, y: 20) == SIMD4<UInt8>(0, 0, 0, 255))
        let mesh = pixels.pixel(x: 30, y: 20)
        #expect(max(mesh.x, mesh.y, mesh.z) > 20)
        #expect(pixels.pixel(x: 48, y: 30) == SIMD4<UInt8>(255, 255, 255, 255))
    }
    #endif

    private func lab(_ state: LabState) throws -> (LabPaint, [LabEffect]) {
        let runtime = Runtime(state: state, viewport: Vec2(1320, 800), pixelScale: 1, view: labView)
        let paint = runtime.renderFrame(at: state.now)
        let frame = CompositorFrame(deviceKey: .next(), pixelSize: (1320, 800), dt: 0,
                                    updateMilliseconds: 0, srgbBlend: paint.srgbBlend, runtime: runtime)
        frame.renderFrame = paint
        defer { frame.endFrame() }
        let plan = try LabPaint(paint, scene: state.scene, movingCard: false)
        return (plan, LabCanvas(frame).effects(LabLive()))
    }

    @Test func labCardLaysOutAtTargetAndMovesOnlyInTheCompositor() throws {
        let app = RuneLabApp.makeApp(arguments: [], environment: [:])
        let runtime = app.makeRuntime(pixelScale: 2, sceneName: "motion-thrown")
        let paint = runtime.renderFrame(at: 0)
        let frame = CompositorFrame(deviceKey: .next(), pixelSize: (2640, 1600), dt: 0,
                                    updateMilliseconds: 0, srgbBlend: paint.srgbBlend, runtime: runtime)
        frame.renderFrame = paint
        defer { frame.endFrame() }
        let canvas = LabCanvas(frame)
        let card = try #require(canvas.cardBounds)
        #expect(card.x == canvas.origin.x + 470)
        #expect(card.y == canvas.origin.y + 160)
        #expect(canvas.cardOffsetPx == Vec2(-1060, 280))
        let layers = canvas.effects(LabLive())
        let blur = try #require(layers.first)
        #expect(blur.layer.shape.rect == card)
        guard case let .motionBlur(_, samples) = blur.layer.fx else {
            Issue.record("Missing motion-blur samples")
            return
        }
        #expect(samples.isMoving)
        let sharp = try LabPaint(paint, scene: .motion, movingCard: false, cardOffsetPx: canvas.cardOffsetPx)
        let blurred = try LabPaint(paint, scene: .motion, movingCard: true, cardOffsetPx: canvas.cardOffsetPx)
        #expect(!blurred.node.isEmpty)
        #expect(sharp.node.isEmpty)
        #expect(sharp.ui.count == blurred.ui.count + blurred.node.count)
        for instance in blurred.node {
            var posed = instance
            posed.rect.x -= 1060
            posed.rect.y += 280
            #expect(sharp.ui.contains(posed))
        }
    }

    @Test func labEffectsUseTheMarkedControlAndRetainSharedOrder() throws {
        var electric = LabState()
        electric.scene = .electric
        electric.shots.trigger(at: 0, data: LabShot(kind: .zap, at: Vec2(260, 120), t0: 0))
        let (paint, effects) = try lab(electric)
        let ordered = paint.ordered(effects)
        #expect(ordered.count == 3)
        #expect(ordered.first?.at == paint.positions[.under(.terminals)])
        #expect(ordered.last?.at == paint.positions[.top])
        let border = try #require(ordered.first { $0.layer.seed == 7 })
        #expect(border.at == paint.positions[.over(.overload)])
        guard case let .electric(params) = border.layer.fx else {
            Issue.record("Expected the Overload card's electric border")
            return
        }
        #expect(params.amplitude == electric.k(.electric, "amplitude") * 0.8)

        var extras = LabState()
        extras.scene = .extras
        let (mask, decorations) = try lab(extras)
        #expect(mask.mask && !mask.node.isEmpty)
        #expect(mask.node.contains { $0.params.y == KIND_RECT })
        #expect(mask.node.contains { $0.params.y == KIND_GLYPH })
        let layers = mask.ordered(decorations)
        #expect(layers.count == decorations.count)
        #expect(layers.filter { $0.layer.source != nil }.count == 2)
        let aurora = layers.filter { $0.at == mask.positions[.over(.aurora)] }
        #expect(aurora.count == 2)
        let first = try #require(aurora.first)
        guard case .aurora = first.layer.fx else {
            Issue.record("The aurora must be drawn before grain at the same position")
            return
        }
    }

    @Test func demoPalettesAndTabularFigures() {
        #expect(RuneOdometerApp.makeSpec().makeState().dark == true)
        #expect(RuneOdometerApp.makeSpec(dark: nil).makeState().dark == nil)
        #expect(OdometerState().dark == nil)
        #expect(bentoNums(13, 600) == bentoFont(13, 600).features("'tnum' 1"))
    }
}
