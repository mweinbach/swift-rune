// Port of `crates/rune/examples/effect_damage_cost.rs` (`73a372dd6`): what a frame costs when only a
// small element changes over a compositor's effect slot.
//
// A 1180 x 860 point scene shows a large static "page" and a 42 x 42 point grid whose cells change
// colour every frame. `EFFECT_MODE` picks how the page is drawn:
// - `cpu`: an ordinary image (`El.pixels`), with no compositor;
// - `slot`: an effect slot (`El.effect`) the hook paints from a texture it keeps;
// - `slot-quiet`: the same, drawn whole without the hook re-running Rune's default pass;
// - `slot-partial`: the same, opted in to partial frames (`Compositor.partialFrames`), its
//   page unchanged each frame (`effectsUnchanged`), so only the grid's rectangles redraw.
//
// Runs in a native window when a display is present. EFFECT_HEADLESS=1
// renders the same scene into an offscreen target. Without an available
// GPU the headless runner falls back to rendering the ordinary image.
// After a two-second warm-up it counts frames over EFFECT_SECONDS (default 10).
// `EFFECT_CHROME=1` adds a sidebar of text rows in shadowed panels; `EFFECT_WINDOW=WxH` sets the
// window's size in points.
//
//   swift run -c release rune-effect-damage-cost
import Foundation
import Rune
#if canImport(Metal)
import Metal
#endif

let page: (Float, Float) = (760, 780)
let textureSide = 1024
let warmupSeconds = 2.0

enum Mode: String { case cpu, slot, slotQuiet = "slot-quiet", slotPartial = "slot-partial" }

let env = ProcessInfo.processInfo.environment
let mode = Mode(rawValue: env["EFFECT_MODE"] ?? "slot") ?? .slot
let seconds = Double(env["EFFECT_SECONDS"] ?? "").flatMap {
    $0.isFinite && $0 >= 0 && $0 < Double(Int.max) ? $0 : nil
} ?? 10
let window: (Float, Float) = {
    if let s = env["EFFECT_WINDOW"], let x = s.firstIndex(of: "x"),
       let w = Float(s[s.startIndex..<x]), let h = Float(s[s.index(after: x)...]),
       w.isFinite, w > 0, h.isFinite, h > 0 {
        return (w, h)
    }
    return (1180, 860)
}()
let scale: Float = 2

/// The page's pixels: a checker with a gradient, so a copy that drops texels shows.
func pageRGBA() -> [UInt8] {
    var px = [UInt8]()
    px.reserveCapacity(textureSide * textureSide * 4)
    for y in 0..<textureSide {
        for x in 0..<textureSide {
            let v = ((x / 32) + (y / 32)) % 2 == 0 ? 235 : 200
            px.append(contentsOf: [UInt8(v), UInt8(v * y / textureSide), UInt8(v * x / textureSide), 255])
        }
    }
    return px
}

struct DamageState {
    var tick: Int = 0
    let pixels: Pixels
    let asImage: Bool
}

let pagePixels = Pixels.fromRGBA(width: UInt32(textureSide), height: UInt32(textureSide), rgba: pageRGBA())

func view(_ s: DamageState, _ cx: inout Cx<DamageState>) -> El<DamageState> {
    let base: El<DamageState> = el()
    let pageEl: El<DamageState>
    if s.asImage {
        pageEl = base.pixels(s.pixels)
    } else {
        pageEl = base.effect(1)
    }
    let cells: [El<DamageState>] = (0..<9).map { i in
        let hue = Float((s.tick * 7 + i * 40) % 360)
        return el().size(12, 12).rounded(3).bg(Color.oklch(0.7, 0.15, hue))
    }
    let gridBase: El<DamageState> = row()
    let grid = gridBase.key("grid").size(42, 42).flexWrap().gap(3).children(cells)
    let header: El<DamageState> = row()
    let caption: El<DamageState> = text("Only the grid changes")
    let bodyBase: El<DamageState> = col()
    let sizedPage = pageEl.key("page").size(page.0, page.1).rounded(8)
    let body = bodyBase.gap(16).child(header.gap(16).centerY().child(grid).child(caption)).child(sizedPage)
    let rootBase: El<DamageState> = row()
    var root = rootBase.wFull().hFull().bg(Color.oklch(0.18, 0.01, 260)).p(24).gap(16)
    if env["EFFECT_CHROME"] != nil {
        let rows: [El<DamageState>] = (0..<36).map { i in
            let r: El<DamageState> = row()
            let dot: El<DamageState> = el()
            let label: El<DamageState> = text("Outline entry \(i): a heading of the document")
            return r.wFull().h(18).px(8).gap(6).centerY()
                .child(dot.size(10, 10).rounded(5).bg(Color.oklch(0.6, 0.1, Float(i * 23 % 360))))
                .child(label.font(TextStyle(size: 11, weight: 400)))
        }
        let sidebar: El<DamageState> = col()
        root = root.child(sidebar.w(320).hFull().gap(8).rounded(12).bg(Color.oklch(0.24, 0.01, 260))
            .shadow(y: 6, blur: 18, color: Color.black.alpha(0.5)).p(8).children(rows))
    }
    return root.child(body)
}

/// The frames drawn over the measured stretch.
final class Meter {
    let start = ProcessInfo.processInfo.systemUptime
    let measuredMode: Mode
    var finished = false
    var from: Int?
    var frames = 0

    init(_ measuredMode: Mode = mode) {
        self.measuredMode = measuredMode
    }

    /// Counts one frame; returns false once the measured stretch is over.
    func frame() -> Bool {
        guard !finished else { return false }
        frames += 1
        let at = ProcessInfo.processInfo.systemUptime - start
        if from == nil, at >= warmupSeconds {
            from = frames
        } else if let from, at >= warmupSeconds + seconds {
            finished = true
            let duration = seconds.rounded() == seconds ? String(Int(seconds)) : String(seconds)
            print("frames \(frames - from) in \(duration) s (mode \(measuredMode.rawValue))")
            return false
        }
        return true
    }
}

#if canImport(Metal) && canImport(QuartzCore)
let shader = """
#include <metal_stdlib>
using namespace metal;
struct Out { float4 pos [[position]]; float2 uv; };
vertex Out page_vs(uint i [[vertex_id]]) {
    float2 p = float2(i == 1 ? 3.0 : -1.0, i == 2 ? 3.0 : -1.0);
    Out o; o.pos = float4(p, 0.0, 1.0); o.uv = float2(p.x * 0.5 + 0.5, 0.5 - p.y * 0.5); return o;
}
fragment float4 page_fs(Out o [[stage_in]], texture2d<float> page [[texture(0)]], sampler smp [[sampler(0)]]) {
    return page.sample(smp, o.uv);
}
"""

/// Paints the page slot from a texture made once.
final class Pages {
    let texture: MTLTexture
    let sampler: MTLSamplerState
    let library: MTLLibrary
    var pipelines: [UInt: MTLRenderPipelineState] = [:]

    init?(device: MTLDevice) {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: textureSide, height: textureSide, mipmapped: false)
        desc.usage = .shaderRead
        guard let tex = device.makeTexture(descriptor: desc),
              let lib = try? device.makeLibrary(source: shader, options: nil) else { return nil }
        let rgba = pageRGBA()
        tex.replace(region: MTLRegionMake2D(0, 0, textureSide, textureSide), mipmapLevel: 0, withBytes: rgba, bytesPerRow: textureSide * 4)
        let sd = MTLSamplerDescriptor()
        sd.minFilter = .linear
        sd.magFilter = .linear
        guard let smp = device.makeSamplerState(descriptor: sd) else { return nil }
        texture = tex
        sampler = smp
        library = lib
    }

    func pipeline(_ device: MTLDevice, _ format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let p = pipelines[format.rawValue] { return p }
        let d = MTLRenderPipelineDescriptor()
        d.vertexFunction = library.makeFunction(name: "page_vs")
        d.fragmentFunction = library.makeFunction(name: "page_fs")
        d.colorAttachments[0].pixelFormat = format
        let p = try? device.makeRenderPipelineState(descriptor: d)
        pipelines[format.rawValue] = p
        return p
    }

    func draw(_ enc: MTLRenderCommandEncoder, site: EffectSite) throws {
        guard let p = pipeline(enc.device, site.pixelFormat) else {
            throw CompositorError.effectPassUnavailable
        }
        let r = site.instance.rect
        enc.setViewport(MTLViewport(originX: Double(r.x - site.origin.x), originY: Double(r.y - site.origin.y),
                                    width: Double(r.z), height: Double(r.w), znear: 0, zfar: 1))
        enc.setRenderPipelineState(p)
        enc.setFragmentTexture(texture, index: 0)
        enc.setFragmentSamplerState(sampler, index: 0)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.setViewport(MTLViewport(originX: 0, originY: 0,
                                    width: Double(site.pixelSize.width), height: Double(site.pixelSize.height),
                                    znear: 0, zfar: 1))
    }
}
#endif

/// A device owns the immutable texture. Let Rune plan damage from the actual
/// instance stream, which includes the grid, the title and optional chrome.
final class PageCompositor: Compositor {
    typealias State = DamageState
    private var key: DeviceKey?
    private var gl: GLPage?
    #if canImport(Metal) && canImport(QuartzCore)
    private var metal: Pages?
    #endif

    var drawsOwnContent: Bool { mode != .slotQuiet }
    var partialFrames: Bool { mode == .slotPartial }
    private(set) var failure: Error?

    func render(frame: CompositorFrame<DamageState>) {
        if key != frame.deviceKey {
            // The old context has already gone away. Never delete its GL
            // objects on the replacement context, which can reuse names.
            key = frame.deviceKey
            gl = nil
            #if canImport(Metal) && canImport(QuartzCore)
            metal = nil
            #endif
        }
        if partialFrames { frame.effectsUnchanged() }
        do {
            try frame.drawUI { [self] pass in
                if let target = pass.openGL {
                    if gl == nil { gl = try GLPage(target: target, side: textureSide, rgba: pageRGBA()) }
                    gl?.draw(pass.site)
                    return
                }
                #if canImport(Metal) && canImport(QuartzCore)
                if let encoder = pass.metalEncoder {
                    if metal == nil { metal = Pages(device: encoder.device) }
                    if let metal {
                        try metal.draw(encoder, site: pass.site)
                        return
                    }
                }
                #endif
                throw CompositorError.effectPassUnavailable
            }
        } catch {
            failure = error
        }
    }

    func releaseGpu() {
        gl?.release()
        gl = nil
        #if canImport(Metal) && canImport(QuartzCore)
        metal = nil
        #endif
        key = nil
    }
}

@MainActor
func runNative() throws {
    let meter = Meter()
    let pages = PageCompositor()
    var app = App("Effect damage cost", size: Vec2(window.0, window.1), init: {
        DamageState(pixels: pagePixels, asImage: mode == .cpu)
    }, view: view).poll { state, _, tx in
        state.tick += 1
        tx.wakeAfter(0)
        return true
    }
    if mode != .cpu { app = app.compositor(pages) }
    let handle = app.handle()
    try app.onFrameDrawn { _ in
        if pages.failure != nil || !meter.frame() { handle.quit() }
    }.run()
    if let failure = pages.failure { throw failure }
}

func runHeadless() throws {
    let gpu = try? OffscreenGPURenderer()
    let pages = PageCompositor()
    let compositor = AnyCompositor(pages)
    let runtime = Runtime(state: DamageState(pixels: pagePixels, asImage: mode == .cpu || gpu == nil),
                          viewport: Vec2(window.0, window.1), pixelScale: scale, view: view)
    let painter = CpuPainter(threads: min(6, max(1, ProcessInfo.processInfo.activeProcessorCount)))
    var target: CpuBootTarget?
    if gpu == nil && mode != .cpu {
        FileHandle.standardError.write(Data("No offscreen GPU. Measuring the ordinary image with the CPU painter.\n".utf8))
    }
    let meter = Meter(gpu == nil ? .cpu : mode)
    var tick = 0
    defer { withExtendedLifetime(gpu) { compositor.releaseGpu() } }
    repeat {
        tick += 1
        let time = Double(tick) / 60
        runtime.update(at: time) { state, _ in state.tick = tick }
        if let gpu {
            let frame = try gpu.frame(runtime, at: time)
            if mode == .cpu {
                try gpu.submitOffscreen(frame)
            } else {
                try gpu.submitOffscreen(frame, compositor: compositor, runtime: runtime, at: time, dt: 1 / 60)
                if let failure = pages.failure { throw failure }
            }
        } else {
            let frame = runtime.renderFrame(at: time)
            if target?.width != frame.width || target?.height != frame.height {
                target = CpuBootTarget(width: frame.width, height: frame.height)
            }
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target!)
        }
    } while meter.frame()
}

let headless: Bool = {
    if let explicit = env["EFFECT_HEADLESS"] { return explicit != "0" }
    #if os(Linux)
    return (env["DISPLAY"] ?? "").isEmpty && (env["WAYLAND_DISPLAY"] ?? "").isEmpty
    #elseif os(macOS) || os(Windows)
    return false
    #else
    return true
    #endif
}()

if headless { try runHeadless() } else { try runNative() }
