import Testing
@testable import Rune
import RuneFX
import RuneRef
@testable import RuneCursedSettings

@Suite("Cursed Settings effects")
@MainActor
struct CursedEffectsTests {
    private func scene(_ runtime: Runtime<CursedState>, _ gags: CursedGags, at t: Double)
        -> (CursedCanvas, CursedEffects, CursedPaint) {
        let source = runtime.renderFrame(at: t)
        let frame = CompositorFrame(deviceKey: .next(), pixelSize: (960, 660), dt: 0,
                                    updateMilliseconds: 0, srgbBlend: source.srgbBlend, runtime: runtime)
        frame.renderFrame = source
        defer { frame.endFrame() }
        let canvas = CursedCanvas(frame)
        let result = gags.frame(canvas)
        return (canvas, result, CursedPaint(source, effects: result, scale: frame.scale))
    }

    private func window(_ state: CursedState) -> Runtime<CursedState> {
        Runtime(state: state, viewport: Vec2(960, 660), pixelScale: 1, view: cursedView)
    }

    @Test func switchEnvelopeStartsAtRestAndReversesContinuously() {
        var env = Envelope(0.9, 0.12, 0.55, delay: 0.24)
        let initial = env.set(true, 0, false)
        #expect(!initial)
        #expect(env.at(0) == 1)
        #expect(!env.moving(0))
        let off = env.set(false, 0, false)
        #expect(off)
        let value = env.at(0.12)
        #expect(value > 0 && value < 1)
        let on = env.set(true, 0.12, false)
        #expect(on)
        #expect(env.at(0.23) == value)
        #expect(env.at(0.5) > value)
        env.set(false, 1, true)
        #expect(!env.moving(1.24))
        #expect(env.at(1.24) < 0.01)
    }

    @Test func networkPlacesFireBelowTheCardAndHeatAboveIt() throws {
        var state = CursedState()
        let activate = try #require(RuneCursedSettingsApp.makeApp().scenes["fire"])
        var tx = Tx()
        activate(&state, &tx)
        #expect(state.page == .network && state.p.firewall && state.p.staticIP)
        let (canvas, effects, paint) = scene(window(state), CursedGags(), at: 0)
        let allowed = try #require(canvas.targets["allowed-card"]?.0)
        #expect(canvas.targets["firewall-switch"] != nil)
        let flame = try #require(paint.ordered.first { $0.layer.seed == 5 })
        #expect(flame.at == paint.positions[.under(.allowed)])
        #expect(flame.layer.shape.rect == allowed)
        guard case let .fire(params) = flame.layer.fx else {
            Issue.record("Missing firewall")
            return
        }
        #expect(params.height == 46)
        let heat = try #require(paint.ordered.first { item in
            if case .distort(.heatHaze) = item.layer.fx { return true }
            return false
        })
        #expect(heat.at == paint.positions[.over(.allowed)])
        #expect(heat.at > flame.at)
        let ip = try #require(paint.ordered.first { $0.layer.seed == 9 })
        #expect(ip.at == paint.positions[.over(.ip)])
        #expect(paint.lighting == nil)
        #expect(effects.layers.count == paint.ordered.count)
    }

    @Test func lightingAndLensFollowThePresentedControls() throws {
        var state = CursedState()
        state.page = .accessibility
        state.p.contrast = true
        state.p.reduceTransparency = true
        let (canvas, effects, paint) = scene(window(state), CursedGags(), at: 0)
        let selector = try #require(canvas.targets["nav-sel"]?.0)
        #expect(!paint.primitives.isEmpty)
        #expect(!paint.text.isEmpty)
        #expect(paint.base.count + paint.text.count == paint.main.count)
        #expect(paint.lighting != nil)
        #expect(effects.lit == 1)
        #expect(effects.lights.count == 1)
        let panel = try #require(paint.ordered.first)
        #expect(panel.at == paint.main.count)
        #expect(panel.layer.shape.rect == selector)
        guard case let .distort(.lens(lens)) = panel.layer.fx else {
            Issue.record("Missing selected navigation lens")
            return
        }
        #expect(lens.frost == 1 && lens.tintAmount == 0.92)
        #expect(lens.second?.rect == selector)
    }

    @Test func delayedStrikeAndStrongTapsStopAfterTheirDurations() throws {
        var state = CursedState()
        state.p.haptics = .strong
        let runtime = window(state)
        let gags = CursedGags()
        let first = scene(runtime, gags, at: 0)
        #expect(first.1.flash == 0)
        #expect(first.1.layers.count == 1)
        runtime.pointerMove(to: Vec2(100, 70), at: 0.1)
        runtime.state.p.fastStartup = true
        runtime.state.taps += 1
        runtime.invalidate()
        let windup = scene(runtime, gags, at: 0.1).1
        #expect(windup.animating)
        #expect(windup.layers.count == 3)
        let strike = scene(runtime, gags, at: 0.44).1
        #expect(strike.flash > 0.9)
        #expect(strike.lights.count == 1)
        let settled = scene(runtime, gags, at: 2.5).1
        #expect(settled.flash == 0)
        #expect(settled.layers.count == 1)
        #expect(!settled.animating)
    }

    @Test func flushCapturesOnlyCacheAndReleasesTheAnimationClock() throws {
        var state = CursedState()
        state.page = .developer
        state.flushRequested = true
        let requested = state.advance(to: 1)
        #expect(requested)
        #expect(!state.p.flushed)
        let draining = state.advance(to: 1.9)
        #expect(!draining)
        let (_, effects, paint) = scene(window(state), CursedGags(), at: 1.9)
        #expect(effects.flushing)
        #expect(!paint.cache.isEmpty)
        #expect(paint.positions[.under(.cache)] == paint.positions[.over(.cache)])
        let motion = try #require(paint.ordered.first { $0.layer.source != nil })
        #expect(motion.at == paint.positions[.over(.cache)])
        let emptied = state.advance(to: 2.3)
        #expect(emptied)
        #expect(state.p.flushed)
        let released = state.advance(to: 2.71)
        #expect(released)
        #expect(state.flushT0 == nil)
        let idle = state.advance(to: 3)
        #expect(!idle)
        let reduced = flushPose(0.5, center: [45, 20], drain: [45, 180], reduced: true)
        #expect(reduced.opacity > 0 && reduced.opacity < 1)
        #expect(reduced.x == 0 && reduced.y == 0 && reduced.rotation == 0)
    }

    #if canImport(Metal) || ((os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL))
    @Test func realCompositorResolvesLightingAndCanRebuild() throws {
        var state = CursedState()
        state.p.brightness = 0.2
        let runtime = Runtime(state: state, viewport: Vec2(96, 64), pixelScale: 1) { _, _ in
            el().sizeFull().bg(.white)
                .child(el().mark(CursedNode.none.mark(.card)).size(50, 48).rounded(6).bg(.black))
        }
        let gpu = try OffscreenGPURenderer()
        let gfx = CursedCompositor()
        defer { gfx.releaseGpu() }
        func draw(_ t: Double) throws -> UInt8 {
            let scene = runtime.renderFrame(at: t)
            let (pixels, _) = try gpu.renderOffscreen(scene, compositor: AnyCompositor(gfx),
                                                      runtime: runtime, at: t, dt: 0)
            #expect(gfx.lastError == nil)
            #expect(gfx.hasResources)
            return pixels.pixel(x: 80, y: 32).x
        }
        let dimmed = try draw(0)
        gfx.releaseGpu()
        #expect(!gfx.hasResources)
        runtime.state.p.brightness = 1
        runtime.invalidate()
        let bright = try draw(1)
        #expect(bright >= 254)
        #expect(dimmed < bright)
        #expect(gfx.summary()?.contains("1 lit") == true)
    }
    #endif
}
