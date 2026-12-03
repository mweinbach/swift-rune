// Port of `crates/rune/examples/effect_damage_cost.rs` (`73a372dd6`): what a frame costs when only a
// small element changes over a compositor's effect slot.
//
// A 1180 x 860 point scene shows a large static "page" and a 42 x 42 point grid whose cells change
// colour every frame. `EFFECT_MODE` picks how the page is drawn:
// - `cpu`: an ordinary image (`El.pixels`), with no compositor;
// - `slot`: an effect slot (`El.effect`) the hook paints from a texture it keeps;
// - `slot-quiet`: the same, drawn whole without the hook re-running Rune's default pass;
// - `slot-partial`: the same, opted in to partial frames (`MetalRenderer.armForCompositor`), its
//   page unchanged each frame (`effectsUnchanged`), so only the grid's rectangles redraw.
//
// Upstream drives a window; this Swift port renders the same frames offscreen (Metal when
// available, otherwise the CPU painter) so it runs headless. After `WARMUP` frames it counts the
// frames drawn over `EFFECT_SECONDS` (default 10) and prints `frames N in S s`.
// `EFFECT_CHROME=1` adds a sidebar of text rows in shadowed panels; `EFFECT_WINDOW=WxH` sets the
// window's size in points.
//
//   xcrun swift run -c release rune-effect-damage-cost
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
let seconds = Double(env["EFFECT_SECONDS"] ?? "") ?? 10
let window: (Float, Float) = {
    if let s = env["EFFECT_WINDOW"], let x = s.firstIndex(of: "x"),
       let w = Float(s[s.startIndex..<x]), let h = Float(s[s.index(after: x)...]) {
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
}

let pagePixels = Pixels.fromRGBA(width: UInt32(textureSide), height: UInt32(textureSide), rgba: pageRGBA())

func view(_ s: DamageState, _ cx: inout Cx<DamageState>) -> El<DamageState> {
    let base: El<DamageState> = el()
    let pageEl: El<DamageState>
    if mode == .cpu {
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
                .child(label)
        }
        let sidebar: El<DamageState> = col()
        root = root.child(sidebar.w(320).hFull().gap(8).rounded(12).bg(Color.oklch(0.24, 0.01, 260)).p(8).children(rows))
    }
    return root.child(body)
}

/// The frames drawn over the measured stretch.
final class Meter {
    let start = Date()
    var from: Int?
    var frames = 0

    /// Counts one frame; returns false once the measured stretch is over.
    func frame() -> Bool {
        frames += 1
        let at = Date().timeIntervalSince(start)
        if from == nil, at >= warmupSeconds {
            from = frames
        } else if let from, at >= warmupSeconds + seconds {
            print("frames \(frames - from) in \(Int(seconds)) s (mode \(mode.rawValue))")
            return false
        }
        return true
    }
}

let rt = Runtime(state: DamageState(pixels: pagePixels), viewport: Vec2(window.0, window.1), pixelScale: scale, view: view)
let meter = Meter()
var tick = 0

@MainActor
func step() -> RenderFrame {
    tick += 1
    let t = Double(tick) / 60
    rt.update(at: t) { s, _ in s.tick = tick }
    return rt.renderFrame(at: t)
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

    func hook(_ device: MTLDevice) -> EffectHook {
        { [self] enc, site in
            guard let p = pipeline(device, site.pixelFormat) else { return }
            let r = site.instance.rect
            enc.setViewport(MTLViewport(originX: Double(r.x - site.origin.x), originY: Double(r.y - site.origin.y),
                                        width: Double(r.z), height: Double(r.w), znear: 0, zfar: 1))
            enc.setRenderPipelineState(p)
            enc.setFragmentTexture(texture, index: 0)
            enc.setFragmentSamplerState(sampler, index: 0)
            enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        }
    }
}

@MainActor
func runMetal() -> Bool {
    guard mode != .cpu, let renderer = try? MetalRenderer(), let pages = Pages(device: renderer.device) else { return false }
    let device = renderer.device
    let first = rt.renderFrame(at: 0)
    let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: first.width, height: first.height, mipmapped: false)
    desc.usage = [.renderTarget, .shaderRead]
    desc.storageMode = .private
    guard let target = device.makeTexture(descriptor: desc) else { return false }
    let hook = pages.hook(device)
    var drawn = 0
    repeat {
        let frame = step()
        guard let cb = renderer.commandQueue.makeCommandBuffer() else { return false }
        if mode == .slotPartial && drawn > 0 {
            // The grid is the only thing that changes: redraw its rectangle into the kept frame.
            renderer.armForCompositor(true)
            let grid = rt.elements().first { $0.key == "grid" }
            var rect = SIMD4<UInt32>(0, 0, UInt32(frame.width), UInt32(frame.height))
            if let r = grid?.rect, r.count == 4 {
                let x = UInt32(max(0, r[0] * scale)), y = UInt32(max(0, r[1] * scale))
                let w = UInt32(max(1, r[2] * scale)), h = UInt32(max(1, r[3] * scale))
                rect = SIMD4(x, y, w, h)
            }
            renderer.armDamage(rects: [rect], clear: frame.clearColor, size: (UInt32(frame.width), UInt32(frame.height)), format: target.pixelFormat)
            renderer.effectsUnchanged()
            if !renderer.drawArmed(frame: frame, into: target, commandBuffer: cb, hook: hook, clear: frame.clearColor) {
                _ = renderer.drawRangeWith(frame: frame, into: target, commandBuffer: cb, hook: hook)
            }
            _ = renderer.damageDrawn()
        } else if mode == .slotQuiet {
            _ = renderer.drawRangeWith(frame: frame, into: target, commandBuffer: cb, hook: hook)
        } else {
            _ = renderer.drawRangeWith(frame: frame, into: target, commandBuffer: cb, hook: hook)
            if mode == .slotPartial {
                // Seed the kept frame whole once.
                renderer.armForCompositor(true)
                renderer.armDamage(rects: [SIMD4(0, 0, UInt32(frame.width), UInt32(frame.height))], clear: frame.clearColor,
                                   size: (UInt32(frame.width), UInt32(frame.height)), format: target.pixelFormat)
                _ = renderer.drawArmed(frame: frame, into: target, commandBuffer: cb, hook: hook, clear: frame.clearColor)
                _ = renderer.damageDrawn()
            }
        }
        cb.commit()
        cb.waitUntilCompleted()
        drawn += 1
    } while meter.frame()
    return true
}
#else
func runMetal() -> Bool { false }
#endif

if !runMetal() {
    // CPU painter: `cpu` mode, or no Metal device.
    let painter = CpuPainter(threads: min(6, max(1, ProcessInfo.processInfo.activeProcessorCount)))
    var target: CpuBootTarget?
    repeat {
        let frame = step()
        if target?.width != frame.width || target?.height != frame.height {
            target = CpuBootTarget(width: frame.width, height: frame.height)
        }
        _ = try? painter.paint(CpuBootScene(frame: frame), into: &target!)
    } while meter.frame()
}
