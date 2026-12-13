import Foundation
#if canImport(Metal)
import Metal
#endif
import Rune
import RuneFX
#if os(WASI)
import RuneDemoRendering
#endif

/// Upload telemetry summary exported to tests without requiring `RuneFX` import.
public struct ShowreelUploadStatsSummary: Sendable, Equatable {
    public let writes: UInt64
    public let submits: UInt64
    public let flushes: UInt64
    public let direct: UInt64
}

/// Slots are laid out and clipped by Rune. Prepare the whole effect graph
/// once, then draw each layer at its position in the UI paint stream.
final class ShowreelCompositor: Compositor, @unchecked Sendable {
    typealias State = ShowreelState

    private(set) var fxDeviceKey: DeviceKey?
    private var compiledPipelines = 0
    private(set) var lastRenderError: String?
    #if canImport(Metal)
    private var format: MTLPixelFormat?
    private var fx: FxRenderer?
    #elseif canImport(CRuneGL)
    private var fx: FxGLRenderer?
    #elseif os(WASI)
    private let web = DemoWebRenderer()
    #endif

    var isAnimating: Bool { true }
    var hasFx: Bool { fxDeviceKey != nil }

    var uploadStatsSummary: ShowreelUploadStatsSummary? {
        #if canImport(Metal)
        guard let stats = fx?.uploadStats else { return nil }
        return ShowreelUploadStatsSummary(
            writes: stats.writes, submits: stats.submits,
            flushes: stats.flushes, direct: stats.direct
        )
        #else
        return nil
        #endif
    }

    func releaseGpu() {
        #if canImport(Metal)
        fx = nil
        format = nil
        #elseif canImport(CRuneGL)
        fx = nil
        #elseif os(WASI)
        web.release()
        #endif
        fxDeviceKey = nil
        compiledPipelines = 0
    }

    func render(frame: CompositorFrame<ShowreelState>) {
        lastRenderError = nil
        do {
            try renderLayers(frame)
        } catch {
            lastRenderError = String(describing: error)
            frame.drawUI()
        }
    }

    private func renderLayers(_ frame: CompositorFrame<ShowreelState>) throws {
        let t = Float(frame.runtime.state.t)
        let viewport = SIMD2(UInt32(max(1, frame.pixelSize.width)), UInt32(max(1, frame.pixelSize.height)))
        var indices: [UInt32: Int] = [:]
        var layers: [FxLayer] = []
        var slots: [FxSlot] = []
        var fire = false
        for slot in frame.effectSlots() {
            guard let kind = ShowreelEffect(rawValue: slot.mark & 0xff), slot.scale > 0 else { continue }
            let rect = slot.rect / slot.scale
            let radii = slot.instance.radii
            let radius = max(abs(radii.x), abs(radii.y), abs(radii.z), abs(radii.w)) / slot.scale
            let shape = FxShape.rounded(x: rect.x, y: rect.y, w: rect.z, h: rect.w, radius: radius)
            indices[slot.index] = layers.count
            layers.append(kind.layer(slot.data, shape: shape, time: t))
            slots.append(FxSlot(scale: slot.scale, clip: slot.instance.clip, fade: slot.instance.fade))
            if kind == .fire { fire = true }
        }
        let options = FxOptions(dither: true, srgbBlend: frame.srgbBlend)
        #if canImport(Metal)
        guard let device = frame.device, let buffer = frame.commandBuffer else { frame.drawUI(); return }
        if fxDeviceKey != frame.deviceKey || format != frame.pixelFormat {
            releaseGpu()
            let next = try FxRenderer(device: device, pixelFormat: frame.pixelFormat, options: options)
            next.setFireSimSyncWarmup(Rune.isHeadless())
            next.setFireSim(true)
            next.addFormat(.rgba16Float)
            fx = next
            format = frame.pixelFormat
            fxDeviceKey = frame.deviceKey
        }
        guard let fx else { frame.drawUI(); return }
        fx.setSrgbBlend(frame.srgbBlend)
        fx.setFadeStops(frame.fadeStops())
        fx.prepareWithEncoder(commandBuffer: buffer,
            frame: FxFrame(viewport: viewport, scale: 1, layers: layers), slots: slots)
        if fire { _ = try fx.simulate(commandBuffer: buffer) }
        try frame.drawUIWithBackdrop { phase, site in
            guard let layer = indices[site.instanceIndex] else { return }
            switch phase {
            case .backdrop(let commands):
                if let texture = site.backdrop {
                    try fx.blurBackdrop(commandBuffer: commands, backdrop: texture, layer: layer)
                }
            case .draw(let encoder):
                try fx.drawLayer(encoder: encoder, format: site.pixelFormat, origin: site.origin, layer: layer)
            }
        }
        #elseif canImport(CRuneGL)
        guard let target = frame.openGL else { frame.drawUI(); return }
        if fxDeviceKey != frame.deviceKey {
            // The previous GL names belong to a different context.
            fx?.abandon()
            releaseGpu()
            let next = try FxGLRenderer(resolve: target.resolve, options: options, pipelineCache: frame.pipelineCache())
            next.setFireSimSyncWarmup(Rune.isHeadless())
            fx = next
            fxDeviceKey = frame.deviceKey
        }
        guard let fx else { frame.drawUI(); return }
        fx.options = options
        fx.setFireSim(fire)
        let graph = fx.prepare(viewport: viewport, layers: layers, slots: slots)
        try frame.drawUI { pass in
            guard let layer = indices[pass.site.instanceIndex] else { return }
            try fx.drawLayer(in: pass, graph: graph, viewport: viewport, layer: layer)
        }
        #elseif os(WASI)
        web.draw(frame, fireSimulation: true, inline: true) { passes in
            passes.inlineEffects(layers, slots: slots, indices: indices, options: options)
        }
        fxDeviceKey = web.deviceKey
        #else
        frame.drawUI()
        #endif
        #if canImport(Metal) || canImport(CRuneGL)
        if compiledPipelines != fx.compiledPipelineCount {
            compiledPipelines = fx.compiledPipelineCount
            frame.notePipelineCompiled()
        }
        #endif
    }
}

/// The low byte of the mark and the four effect-data channels follow gfx.rs.
enum ShowreelEffect: UInt32 {
    case chrome = 1, mesh, fluted, fire, electric, arc, glow, sparkles, shock
    case lens, plastic, pulse, shimmer, grain, aurora, haze, grainGradient

    func layer(_ d: SIMD4<Float>, shape: FxShape, time: Float) -> FxLayer {
        let fx: Fx
        switch self {
        case .chrome:
            fx = ShowreelGfx.chrome(variant: Int(d.x), border: d.y, flowMul: d.z, anchorElement: d.w > 0.5)
        case .mesh:
            return ShowreelGfx.mesh(palette: Int(d.x), speed: d.y, drift: d.w)
                .on(shape).at(time).seed(UInt32(d.z) + 1)
        case .fluted:
            fx = ShowreelGfx.fluted(rib: d.x, refraction: d.y, frost: d.z, dispersion: d.w)
        case .fire:
            let style: FireStyle = d.z == 1 ? .border : d.z == 2 ? .heat : d.z == 3 ? .embers : .top
            fx = ShowreelGfx.fire(height: d.x, intensity: d.y, style: style, smoke: d.w)
        case .electric:
            fx = ShowreelGfx.electric(intensity: d.x, amplitude: d.y, charged: d.z > 0.5, colorIndex: Int(d.w))
        case .arc:
            var p = ElectricParams()
            p.style = .arc(a: SIMD2(d.x, d.y), b: SIMD2(d.z, d.w))
            p.amplitude = 9
            p.glow = 7
            p.intensity = 1.2
            fx = .electric(p)
        case .glow:
            fx = ShowreelGfx.glow(style: d.x == 1 ? .neon : d.x == 2 ? .aura : .soft,
                                  colorIndex: Int(d.y), intensity: d.z, radius: d.w)
        case .sparkles:
            fx = ShowreelGfx.sparkles(burst: d.x < 0 ? nil : d.x, count: UInt32(d.y), size: d.z, colorIndex: Int(d.w))
        case .shock:
            fx = ShowreelGfx.shock(at: SIMD2(d.x, d.y), t0: d.z, amount: d.w)
        case .lens:
            fx = ShowreelGfx.lens(secondCenter: SIMD2(d.x, d.y), secondRadius: d.z, frost: d.w)
        case .plastic:
            fx = ShowreelGfx.plastic(colorIndex: Int(d.x), roughness: d.y, dome: d.z, bevel: d.w)
        case .pulse:
            fx = ShowreelGfx.pulse(style: d.x == 1 ? .breathe : d.x == 2 ? .heartbeat : .radar,
                                   colorIndex: Int(d.y), period: d.z > 0 ? d.z : 2.4, reach: d.w)
        case .shimmer:
            fx = ShowreelGfx.shimmer(intensity: d.x, period: d.y, band: d.z)
        case .grain:
            var p = GrainParams()
            p.amount = d.x
            p.fps = d.y
            fx = .grain(p)
        case .aurora:
            var p = AuroraParams()
            p.intensity = d.x
            p.speed = d.y
            fx = .aurora(p)
        case .haze:
            fx = ShowreelGfx.haze(height: d.x, amount: d.y, wholeShape: d.z > 0.5)
        case .grainGradient:
            var p = GrainGradientParams()
            p.kind = .radial
            p.colors = Stops.hex([0x1b1530, 0x0a0a0c])
            p.amount = 0.12
            fx = .fill(FillParams(.grainGradient(p)))
        }
        return fx.on(shape).at(time)
    }
}

func showreelEffect(_ kind: ShowreelEffect, _ data: SIMD4<Float>) -> El<ShowreelState> {
    let slot: El<ShowreelState> = el().effect(UInt64(kind.rawValue)).effectData(data)
    // Swift scissors the draw to the declared bleed. Fire and heat haze
    // extend above the slot by a fixed distance independent of its size.
    switch kind {
    case .fire, .haze:
        let unit = FxShape.rounded(x: 0, y: 0, w: 1, h: 1, radius: 0)
        let outset = kind.layer(data, shape: unit, time: 0).paintOutset
        return slot.effectBleed(kind == .fire ? max(200, outset) : outset)
    case .glow:
        let radius = data.w > 0 ? data.w : GlowParams.Defaults.radius
        return slot.effectBleed(GlowParams(radius: radius).paintOutset)
    default:
        return slot
    }
}

enum ShowreelGfx {
    static let colors: [UInt32] = [
        0xffffff, 0x4f8dff, 0x22d3ee, 0x7c5cff, 0x34d399, 0xffb547, 0xff5ca8, 0xff4d4d,
        0xff7a1a, 0xf1ece1, 0x2e3036, 0xe8552b, 0x3d6bff, 0x54b3fd,
    ]

    static func rgb(_ index: Int) -> Rgb {
        let clamped = max(0, min(index, colors.count - 1))
        return RuneFX.rgb(colors[clamped])
    }

    static func chrome(variant: Int = 0, border: Float = 0, flowMul: Float = 1.0, anchorElement: Bool = false) -> Fx {
        var p: LiquidMetalParams
        switch variant {
        case 1: p = .gold()
        case 2: p = .rose()
        case 3: p = .gunmetal()
        case 4:
            p = .chrome()
            p.light = RuneFX.rgb(0xd6e8ff)
            p.iridescence = 0.3
            p.scale = 240.0
            p.bevel = 3.5
            p.dome = 0.2
            p.contrast = 1.15
        case 5:
            p = .chrome()
            p.scale = 360.0
            p.flow = 0.5
            p.speed = 0.6
            p.dome = 0.8
            p.contrast = 0.85
            p.bevel = 12.0
            p.angle = 0.45
        default:
            p = .chrome()
        }
        if flowMul > 0 { p.flow *= flowMul }
        if anchorElement { p.anchor = .element }
        let fp = border > 0 ? FillParams(.liquidMetal(p)).border(border) : FillParams(.liquidMetal(p))
        return .fill(fp)
    }

    static func mesh(palette: Int, speed: Float = 0, drift: Float = 0) -> Fx {
        var p: MeshGradientParams
        switch palette {
        case 1: p = .lagoon()
        case 2: p = .orchid()
        case 3: p = .graphite()
        case 4:
            p = .dusk()
            p.colors = Stops.hex([0x0d1b4c, 0x3d6bff, 0x9b5cff, 0x22d3ee, 0x101030])
        case 5:
            p = .dusk()
            p.colors = Stops.hex([0x2a0a12, 0xff4d4d, 0xffb547, 0x7a1640, 0xff7a1a])
        case 6:
            p = .dusk()
            p.colors = Stops.hex([0x062a24, 0x34d399, 0xd9f99d, 0x0f766e])
        case 7:
            p = .dusk()
            p.colors = Stops.hex([0x1a1033, 0xff5ca8, 0x7c5cff, 0xffd1e8, 0x2b1b5a])
        default:
            p = .dusk()
        }
        if speed > 0 { p.speed = speed }
        if drift > 0 { p.drift = drift }
        return .fill(FillParams(.meshGradient(p)))
    }

    static func fluted(rib: Float = 18.0, refraction: Float = 16.0, frost: Float = 0.12, dispersion: Float = 0.3) -> Fx {
        var p = FlutedGlassParams.reeded()
        p.rib = rib
        p.refraction = refraction
        p.frost = frost
        p.dispersion = dispersion
        p.highlight = 0.55
        return .fill(FillParams(.flutedGlass(p)))
    }

    static func fire(height: Float, intensity: Float, style: FireStyle = .top, smoke: Float = 0.6) -> Fx {
        var p = FireParams()
        p.style = style
        p.height = height
        p.intensity = intensity
        p.smoke = smoke
        p.embers = 24
        p.scale = 26.0
        return .fire(p)
    }

    static func electric(intensity: Float, amplitude: Float = 0, charged: Bool = false, colorIndex: Int = 13) -> Fx {
        var p = charged ? ElectricParams.charged() : ElectricParams()
        p.intensity = intensity
        if amplitude > 0 { p.amplitude = amplitude }
        p.color = rgb(colorIndex)
        return .electric(p)
    }

    static func glow(style: GlowStyle = .soft, colorIndex: Int, intensity: Float, radius: Float = 14.0) -> Fx {
        var p = GlowParams()
        p.style = style
        p.color = rgb(colorIndex)
        p.intensity = intensity
        p.radius = radius > 0 ? radius : GlowParams.Defaults.radius
        p.auraSpeed = 0.35
        return .glow(p)
    }

    static func sparkles(burst: Float?, count: UInt32, size: Float, colorIndex: Int) -> Fx {
        var p = SparkleParams()
        p.burst = burst
        p.count = count
        p.size = size
        p.color = rgb(colorIndex)
        p.margin = 26.0
        return .sparkles(p)
    }

    static func shock(at: SIMD2<Float>, t0: Float, amount: Float = 22.0) -> Fx {
        .distort(.shockwave(at: at, reach: 1100.0, width: 90.0, amount: amount, chroma: 0.6, t0: t0, duration: 1.1))
    }

    static func lens(secondCenter: SIMD2<Float>? = nil, secondRadius: Float = 0, frost: Float = 0.2) -> Fx {
        var p = LensParams()
        if let c = secondCenter, secondRadius > 0 {
            p.second = FxShape.circle(cx: c.x, cy: c.y, r: secondRadius)
        }
        p.frost = frost
        p.bevel = 16.0
        p.depth = 20.0
        p.dispersion = 0.18
        p.magnification = 1.06
        p.unionK = 26.0
        return .lens(p)
    }

    static func plastic(colorIndex: Int, roughness: Float, dome: Float, bevel: Float = 6.0) -> Fx {
        PlasticParams(
            color: rgb(colorIndex),
            roughness: roughness,
            dome: dome,
            bevel: bevel > 0 ? bevel : 6.0,
            angle: -0.6
        ).fx()
    }

    static func pulse(style: PulseStyle = .breathe, colorIndex: Int, period: Float = 2.4, reach: Float = 10.0) -> Fx {
        var p = PulseParams()
        p.style = style
        p.color = rgb(colorIndex)
        p.reach = reach
        p.period = period > 0 ? period : 2.4
        return .pulse(p)
    }

    static func shimmer(intensity: Float, period: Float, band: Float) -> Fx {
        var p = ShimmerParams()
        p.intensity = intensity
        p.period = period
        p.band = band
        return .shimmer(p)
    }

    static func haze(height: Float, amount: Float, wholeShape: Bool = false) -> Fx {
        .distort(.heatHaze(height: height, scale: 14.0, speed: 1.4, amount: amount, wholeShape: wholeShape))
    }

    #if canImport(Metal)
    private final class RendererBox: @unchecked Sendable {
        let renderer: FxRenderer?
        let queue: MTLCommandQueue?
        init() {
            if let dev = MTLCreateSystemDefaultDevice(),
               let q = dev.makeCommandQueue(),
               let r = try? FxRenderer(device: dev, pixelFormat: .rgba8Unorm, options: FxOptions(dither: true, srgbBlend: false)) {
                self.renderer = r
                self.queue = q
            } else {
                self.renderer = nil
                self.queue = nil
            }
        }
    }

    private static let shared = RendererBox()
    #endif

    /// Renders `[FxLayer]` in points `(width, height)` into an `RGBA8Atlas`.
    static func renderAtlas(width: Float, height: Float, scale: Float = 1.0, layers: [FxLayer]) -> RGBA8Atlas {
        let pxW = max(1, Int((width * scale).rounded(.up)))
        let pxH = max(1, Int((height * scale).rounded(.up)))
        #if canImport(Metal)
        guard let renderer = shared.renderer,
              let queue = shared.queue,
              !layers.isEmpty else {
            return RGBA8Atlas(width: pxW, height: pxH)
        }

        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: pxW,
            height: pxH,
            mipmapped: false
        )
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let tex = renderer.device.makeTexture(descriptor: td),
              let cmd = queue.makeCommandBuffer() else {
            return RGBA8Atlas(width: pxW, height: pxH)
        }

        let vp = SIMD2<UInt32>(UInt32(pxW), UInt32(pxH))
        let graph = renderer.prepareWithEncoder(
            commandBuffer: cmd,
            frame: FxFrame(viewport: vp, scale: scale, layers: layers),
            slots: []
        )

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = tex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
            try? renderer.encode(graph: graph, viewport: vp, encoder: enc)
            enc.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: pxW * pxH * 4)
        tex.getBytes(&bytes, bytesPerRow: pxW * 4, from: MTLRegionMake2D(0, 0, pxW, pxH), mipmapLevel: 0)
        return RGBA8Atlas(width: pxW, height: pxH, texels: bytes)
        #else
        #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
        if let pixels = try? FxGLRenderer.atlas(width: pxW, height: pxH, scale: scale, layers: layers) {
            return pixels
        }
        #endif
        return RGBA8Atlas(width: pxW, height: pxH)
        #endif
    }

    // Standalone atlas previews for callers without a compositor. The live
    // scenes use effect slots so each backdrop contains earlier UI draws.
    static func fxCanvas<S>(key: String, width: Float = ShowreelKit.W, height: Float = ShowreelKit.H, scale: Float = 1.0, layers: [FxLayer]) -> El<S> {
        let atlas = renderAtlas(width: width, height: height, scale: scale, layers: layers)
        return image(atlas).key(key).absolute(x: 0, y: 0).size(width, height)
    }

    static func fxLayerEl<S>(
        key: String,
        x: Float,
        y: Float,
        w: Float,
        h: Float,
        radius: Float = 0,
        bleed: Float = 0,
        fx: Fx,
        t: Float,
        seed: UInt32 = 1
    ) -> El<S> {
        let cw = max(1, w + 2 * bleed)
        let ch = max(1, h + 2 * bleed)
        let shape = FxShape.rounded(x: bleed, y: bleed, w: max(1, w), h: max(1, h), radius: radius)
        let layer = fx.on(shape).at(t).seed(seed)
        let atlas = renderAtlas(width: cw, height: ch, scale: 1.0, layers: [layer])
        return image(atlas).key(key).absolute(x: x - bleed, y: y - bleed).size(cw, ch)
    }
}

extension PlasticParams {
    func fx() -> Fx {
        .fill(FillParams(.plastic(self)))
    }
}
