import Foundation
#if canImport(Metal)
import Metal
#endif
import Rune
import RuneDemoRendering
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

    private let gpu = DemoGPU()
    private let gags = CursedGags()
    private(set) var lastError: String?
    private var frames = 0
    private var litFrames = 0
    private var maxLayers = 0
    private var animating: Bool = false

    init() {}

    var isAnimating: Bool { animating }

    var hasResources: Bool { gpu.deviceKey != nil }

    var resourceDeviceKey: DeviceKey? { gpu.deviceKey }

    var uploadStatsSummary: CursedUploadStatsSummary? {
        #if canImport(Metal)
        guard let stats = gpu.fx?.uploadStats else { return nil }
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
        gpu.release()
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

        CursedPaint.flattened(instances, marks: marks) { flattened, mark in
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
        lastError = nil
        guard let source = frame.renderFrame else { frame.drawUI(); return }
        let runtime = frame.runtime
        var changed = runtime.state.advance(to: frame.clock)
        if runtime.state.showCursor, runtime.state.cursor != frame.pointer {
            runtime.state.cursor = frame.pointer
            changed = true
        }
        if changed { runtime.invalidate() }
        let effects = gags.frame(CursedCanvas(frame))
        let plan = CursedPaint(source, effects: effects, scale: frame.scale)
        animating = changed || effects.animating || effects.layers.contains(where: \.layer.isAnimating)
            || runtime.state.toastUntil != nil || runtime.state.flushT0 != nil
        do {
            try gpu.draw(frame, lighting: plan.lighting == nil ? nil : .run) { passes in
                try plan.draw(passes, scale: frame.scale)
            }
            frames += 1
            if plan.lighting != nil { litFrames += 1 }
            maxLayers = max(maxLayers, plan.ordered.count)
        } catch {
            lastError = String(describing: error)
            frame.drawUI()
        }
    }

    func summary() -> String? {
        "cursed-settings: \(frames) frames, \(litFrames) lit, at most \(maxLayers) effect layers"
    }
}

/// GPU effects helper for `RuneCursedSettings`, rendering `RuneFX` layers
/// (Firewall flames, Electric fence arcs, Hot-reload embers, Spotlight glow) into `RGBA8Atlas`.
enum CursedGfx {
    static let flushSeconds: Double = 1.3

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
        #if canImport(CRuneGL) && canImport(CRuneOffscreenGL)
        if let pixels = try? FxGLRenderer.atlas(width: w, height: h, scale: 1, layers: layers) {
            return pixels
        }
        #endif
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
