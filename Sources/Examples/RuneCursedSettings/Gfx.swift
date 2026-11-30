import Foundation
#if canImport(Metal)
import Metal
#endif
import Rune
import RuneFX
import RuneLight

/// Upload telemetry summary exported to tests without requiring `RuneFX` import.
public struct CursedUploadStatsSummary: Sendable, Equatable {
    public let writes: UInt64
    public let submits: UInt64
    public let flushes: UInt64
    public let direct: UInt64
}

/// Custom GPU compositor for `RuneCursedSettings` (`examples/cursed-settings/src/gfx.rs`).
/// Tracks `DeviceKey`, target size, and pixel format; releases resources on `releaseGpu()`;
/// rebuilds HDR/FX/Light resources when the device changes; and records FX uploads into the
/// active frame's command buffer (`prepareWithEncoder`).
final class CursedCompositor: Compositor, @unchecked Sendable {
    typealias State = CursedState

    #if canImport(Metal)
    private struct Res {
        let deviceKey: DeviceKey
        let size: (Int, Int)
        let format: MTLPixelFormat
        let fx: FxRenderer
        var light: LightRenderer?
        let scene: MTLTexture?
        let backdrop: MTLTexture?
    }

    private var res: Res?
    #else
    private struct Res {
        let deviceKey: DeviceKey
        let size: (Int, Int)
    }

    private var res: Res?
    #endif

    private var animating: Bool = false

    init() {}

    var isAnimating: Bool { animating }

    var hasResources: Bool { res != nil }

    var resourceDeviceKey: DeviceKey? { res?.deviceKey }

    var uploadStatsSummary: CursedUploadStatsSummary? {
        #if canImport(Metal)
        guard let stats = res?.fx.uploadStats else { return nil }
        return CursedUploadStatsSummary(
            writes: stats.writes,
            submits: stats.submits,
            flushes: stats.flushes,
            direct: stats.direct
        )
        #else
        return nil
        #endif
    }

    func releaseGpu() {
        res = nil
    }

    /// Flattens `KIND_LAYER` / `KIND_LAYER_END` scopes before partitioning UI primitives into
    /// background (non-glyph) and foreground (glyph) passes (`examples/cursed-settings/src/gfx.rs`, #2948).
    ///
    /// This demo owns a different effect graph: it splits glyphs from their backgrounds and
    /// inserts effects between individual nodes. Preserving flattened opacity semantics avoids
    /// splitting a `KIND_LAYER` scope across `drawRange` passes or leaving unencoded layer targets.
    static func flattenLayerScopes(
        _ instances: [RenderInstance],
        marks: [UInt32]
    ) -> (bg: [RenderInstance], bgMarks: [UInt32], fg: [RenderInstance], fgMarks: [UInt32]) {
        var bg: [RenderInstance] = []
        var bgMarks: [UInt32] = []
        var fg: [RenderInstance] = []
        var fgMarks: [UInt32] = []
        bg.reserveCapacity(instances.count)
        bgMarks.reserveCapacity(instances.count)
        fg.reserveCapacity(instances.count / 2)
        fgMarks.reserveCapacity(instances.count / 2)

        var opacity: Float = 1.0
        var opacityStack: [Float] = []
        for (i, ins) in instances.enumerated() {
            if ins.params.y == KIND_LAYER {
                opacityStack.append(opacity)
                let layerOpacity: Float = ins.fill.w.isFinite ? min(max(ins.fill.w, 0.0), 1.0) : 1.0
                opacity *= layerOpacity
                continue
            }
            if ins.params.y == KIND_LAYER_END {
                opacity = opacityStack.popLast() ?? 1.0
                continue
            }
            let flattened = CursedGfx.applyOpacity(ins, opacity)
            let mark = i < marks.count ? marks[i] : 0
            if flattened.params.y == KIND_GLYPH {
                fg.append(flattened)
                fgMarks.append(mark)
            } else {
                bg.append(flattened)
                bgMarks.append(mark)
            }
        }
        return (bg, bgMarks, fg, fgMarks)
    }

    func render(frame: CompositorFrame<CursedState>) {
        let state = frame.runtime.state
        let p = state.p
        let needsLight = p.appearance == .dark || p.spotlight || p.firewall || p.fence || p.hotReload
        animating = p.firewall || p.fence || p.hotReload

        #if canImport(Metal)
        guard let device = frame.device,
              let cmd = frame.commandBuffer else {
            return
        }

        let deviceKey = frame.deviceKey
        let size = frame.pixelSize
        let format = frame.pixelFormat
        if res == nil || res?.deviceKey != deviceKey || res?.size.0 != size.0 || res?.size.1 != size.1 || res?.format != format {
            res = nil
            let w = max(1, size.0)
            let h = max(1, size.1)
            let td = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .rgba16Float,
                width: w,
                height: h,
                mipmapped: false
            )
            td.usage = [.renderTarget, .shaderRead]
            td.storageMode = .private
            let sceneTex = device.makeTexture(descriptor: td)
            let backdropTex = device.makeTexture(descriptor: td)
            if let fx = try? FxRenderer(device: device, pixelFormat: .rgba16Float, options: FxOptions(dither: false, srgbBlend: false)) {
                fx.addFormat(format)
                res = Res(
                    deviceKey: deviceKey,
                    size: size,
                    format: format,
                    fx: fx,
                    light: nil,
                    scene: sceneTex,
                    backdrop: backdropTex
                )
            }
        }

        guard var current = res else { return }
        let w = UInt32(max(1, size.0))
        let h = UInt32(max(1, size.1))
        if needsLight && current.light == nil {
            current.light = try? LightRenderer(device: device, width: w, height: h, outputFormat: .rgba16Float)
            res = current
        }

        var flatRenderFrame: RenderFrame? = nil
        var bgCount = 0
        var fgCount = 0
        if var rf = frame.renderFrame {
            let split = Self.flattenLayerScopes(rf.instances, marks: rf.marks)
            bgCount = split.bg.count
            fgCount = split.fg.count
            var combined: [RenderInstance] = []
            combined.reserveCapacity(bgCount + fgCount)
            combined.append(contentsOf: split.bg)
            combined.append(contentsOf: split.fg)
            var combinedMarks: [UInt32] = []
            combinedMarks.reserveCapacity(bgCount + fgCount)
            combinedMarks.append(contentsOf: split.bgMarks)
            combinedMarks.append(contentsOf: split.fgMarks)
            rf.instances = combined
            rf.marks = combinedMarks
            flatRenderFrame = rf
        }

        if let uiRenderer = frame.renderer, let target = frame.targetTexture, let flatFrame = flatRenderFrame {
            _ = uiRenderer.prepare(frame: flatFrame, viewport: size)
            if bgCount > 0 {
                _ = uiRenderer.drawRange(
                    frame: flatFrame,
                    into: target,
                    commandBuffer: cmd,
                    range: 0..<bgCount
                )
            }
        }

        var layers: [FxLayer] = []
        let wf = Float(w)
        let hf = Float(h)
        let t = Float(state.now)
        if p.firewall {
            layers.append(CursedGfx.firewallLayer(width: wf, height: hf, time: t, reducedMotion: p.reduceMotion))
        }
        if p.fence {
            layers.append(CursedGfx.electricFenceLayer(width: wf, height: hf, time: t, reducedMotion: p.reduceMotion))
        }
        if p.hotReload {
            layers.append(CursedGfx.hotReloadLayer(width: wf, height: hf, time: t, reducedMotion: p.reduceMotion))
        }

        let fxFrame = FxFrame(
            viewport: SIMD2<UInt32>(w, h),
            scale: 1.0,
            layers: layers,
            backdrop: current.backdrop,
            sources: []
        )
        let graph = current.fx.prepareWithEncoder(commandBuffer: cmd, frame: fxFrame, slots: [])
        if let hdrTarget = current.scene {
            let rpd = MTLRenderPassDescriptor()
            rpd.colorAttachments[0].texture = hdrTarget
            rpd.colorAttachments[0].loadAction = .clear
            rpd.colorAttachments[0].storeAction = .store
            rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
            if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
                try? current.fx.encode(
                    graph: graph,
                    viewport: SIMD2<UInt32>(w, h),
                    encoder: enc,
                    backdrop: current.backdrop
                )
                enc.endEncoding()
            }
        }

        if let uiRenderer = frame.renderer, let target = frame.targetTexture, let flatFrame = flatRenderFrame, fgCount > 0 {
            _ = uiRenderer.drawRange(
                frame: flatFrame,
                into: target,
                commandBuffer: cmd,
                range: bgCount..<(bgCount + fgCount)
            )
        }
        #else
        let deviceKey = frame.deviceKey
        let size = frame.pixelSize
        if res == nil || res?.deviceKey != deviceKey || res?.size.0 != size.0 || res?.size.1 != size.1 {
            res = nil
            res = Res(deviceKey: deviceKey, size: size)
        }
        #endif
    }
}

/// GPU effects helper for `RuneCursedSettings`, rendering `RuneFX` layers
/// (Firewall flames, Electric fence arcs, Hot-reload embers, Spotlight glow) into `RGBA8Atlas`.
enum CursedGfx {
    static let flushSeconds: Double = 1.6

    /// Applies flattened `KIND_LAYER` opacity to `ins` without corrupting non-colour `border` payloads
    /// (Windfoil outline glyphs store their GPU outline record metadata in `border`, wrapped images
    /// store their placed rect in `border`, and layer headers store rotation/pivot in `border`).
    /// Port of `examples/cursed-settings/src/gfx.rs::apply_opacity` (#2948).
    static func applyOpacity(_ ins: RenderInstance, _ opacity: Float) -> RenderInstance {
        var out = ins
        out.scaleOpacity(opacity)
        return out
    }

    #if canImport(Metal)
    private final class Box: @unchecked Sendable {
        let device: MTLDevice?
        let queue: MTLCommandQueue?
        let fx: FxRenderer?

        init() {
            if let dev = MTLCreateSystemDefaultDevice(),
               let q = dev.makeCommandQueue(),
               let r = try? FxRenderer(device: dev, pixelFormat: .rgba8Unorm, options: FxOptions(dither: true, srgbBlend: false)) {
                device = dev
                queue = q
                fx = r
            } else {
                device = nil
                queue = nil
                fx = nil
            }
        }
    }

    private static let shared = Box()
    #endif

    static func renderLayers(width: Float, height: Float, layers: [FxLayer]) -> RGBA8Atlas {
        let w = max(1, Int(width.rounded(.up)))
        let h = max(1, Int(height.rounded(.up)))
        #if canImport(Metal)
        guard let dev = shared.device,
              let queue = shared.queue,
              let fx = shared.fx,
              !layers.isEmpty else {
            return RGBA8Atlas(width: w, height: h)
        }

        let td = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba8Unorm,
            width: w,
            height: h,
            mipmapped: false
        )
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        guard let tex = dev.makeTexture(descriptor: td),
              let cmd = queue.makeCommandBuffer() else {
            return RGBA8Atlas(width: w, height: h)
        }

        let vp = SIMD2<UInt32>(UInt32(w), UInt32(h))
        let graph = fx.prepareWithEncoder(
            commandBuffer: cmd,
            frame: FxFrame(viewport: vp, scale: 1.0, layers: layers),
            slots: []
        )

        let rpd = MTLRenderPassDescriptor()
        rpd.colorAttachments[0].texture = tex
        rpd.colorAttachments[0].loadAction = .clear
        rpd.colorAttachments[0].storeAction = .store
        rpd.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)

        if let enc = cmd.makeRenderCommandEncoder(descriptor: rpd) {
            try? fx.encode(graph: graph, viewport: vp, encoder: enc)
            enc.endEncoding()
        }
        cmd.commit()
        cmd.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        tex.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return RGBA8Atlas(width: w, height: h, texels: bytes)
        #else
        return RGBA8Atlas(width: w, height: h)
        #endif
    }

    static func firewallLayer(width: Float, height: Float, time: Float, reducedMotion: Bool) -> FxLayer {
        let fire = FireParams(
            style: .border,
            low: rgb(0x8a1405),
            mid: rgb(0xff5a14),
            hot: rgb(0xffc65a),
            height: reducedMotion ? 22.0 : 48.0,
            scale: 20.0,
            speed: reducedMotion ? 0.35 : 1.7,
            intensity: reducedMotion ? 0.65 : 1.15,
            embers: reducedMotion ? 2 : 18,
            emberRise: 56.0,
            emberSize: 0.85,
            emberLife: 1.4,
            warp: reducedMotion ? 0.25 : 1.0,
            sides: 0.45,
            baseGlow: 0.55,
            occlusion: 0.2,
            swirl: 0.0,
            smoke: 0.45
        )
        let shape = FxShape.rounded(x: 36, y: 24, w: max(80, width - 72), h: max(60, height - 48), radius: 10)
        return FxLayer(fx: .fire(fire), shape: shape, time: time)
    }

    static func firewallOverlay(width: Float, height: Float, time: Float, reducedMotion: Bool) -> RGBA8Atlas {
        renderLayers(width: width, height: height, layers: [
            firewallLayer(width: width, height: height, time: time, reducedMotion: reducedMotion),
        ])
    }

    static func electricFenceLayer(width: Float, height: Float, time: Float, reducedMotion: Bool) -> FxLayer {
        let elec = ElectricParams(
            style: .border,
            color: rgb(0x4f8dff),
            core: rgb(0xeaf3ff),
            cool: rgb(0x7a4dff),
            amplitude: reducedMotion ? 2.0 : 5.5,
            frequency: 2.6,
            speed: reducedMotion ? 0.4 : 3.4,
            coreWidth: 0.65,
            intensity: 1.15,
            glow: 5.5,
            forks: reducedMotion ? 0.15 : 0.6,
            flicker: reducedMotion ? 0.1 : 0.45,
            strands: 2,
            gap: 2.0,
            forkLen: 20.0,
            occlusion: 0.12
        )
        let shape = FxShape.rounded(x: 24, y: 20, w: max(80, width - 48), h: max(60, height - 40), radius: 10)
        return FxLayer(fx: .electric(elec), shape: shape, time: time)
    }

    static func electricFenceOverlay(width: Float, height: Float, time: Float, reducedMotion: Bool) -> RGBA8Atlas {
        renderLayers(width: width, height: height, layers: [
            electricFenceLayer(width: width, height: height, time: time, reducedMotion: reducedMotion),
        ])
    }

    static func hotReloadLayer(width: Float, height: Float, time: Float, reducedMotion: Bool) -> FxLayer {
        let embers = FireParams(
            style: .embers,
            low: rgb(0x8a1405),
            mid: rgb(0xff5a14),
            hot: rgb(0xffc65a),
            height: 28.0,
            scale: 16.0,
            speed: reducedMotion ? 0.3 : 1.5,
            intensity: 1.0,
            embers: reducedMotion ? 4 : 20,
            emberRise: 52.0,
            emberSize: 0.9,
            emberLife: 1.5
        )
        let shape = FxShape.rounded(x: width - 150, y: 12, w: 124, h: 36, radius: 8)
        return FxLayer(fx: .fire(embers), shape: shape, time: time)
    }

    static func hotReloadOverlay(width: Float, height: Float, time: Float, reducedMotion: Bool) -> RGBA8Atlas {
        renderLayers(width: width, height: height, layers: [
            hotReloadLayer(width: width, height: height, time: time, reducedMotion: reducedMotion),
        ])
    }
}
