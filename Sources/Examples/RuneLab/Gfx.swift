import Foundation
#if canImport(Metal)
import Metal
#endif
import Rune
import RuneFX
import RuneLight

/// Upload telemetry summary exported to tests without requiring `RuneFX` import.
public struct LabUploadStatsSummary: Sendable, Equatable {
    public let writes: UInt64
    public let submits: UInt64
    public let flushes: UInt64
    public let direct: UInt64
}

/// Applies flattened `KIND_LAYER` opacity to `ins` without corrupting non-colour `border` payloads
/// (Windfoil outline glyphs store their GPU outline record metadata in `border`, wrapped images
/// store their placed rect in `border`, and layer headers store rotation/pivot in `border`).
/// Port of `examples/lab/src/gfx.rs::apply_opacity` (#2141 / #2148).
func applyOpacity(_ ins: RenderInstance, _ opacity: Float) -> RenderInstance {
    var out = ins
    out.scaleOpacity(opacity)
    return out
}

/// Custom GPU compositor for `RuneLab` (`examples/lab/src/gfx.rs` & `gfx/gpu.rs`).
/// Tracks `(DeviceKey, size, format)`, drops resources on `releaseGpu()`, rebuilds HDR/FX/Light
/// resources when the device changes, and records FX uploads via `prepareWithEncoder`.
final class LabGfx: Compositor, @unchecked Sendable {
    typealias State = LabState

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
    private let shaderReloadLock = NSLock()
    private var pendingShaderReloads: [(key: String, source: String, url: URL)] = []

    init() {}

    /// Queues a live `.metal` shader reload (from `--hot-shaders`) to be compiled before swap
    /// on the next GPU render pass, preserving active pipelines on compile error.
    func enqueueShaderReload(key: String, source: String, url: URL) {
        shaderReloadLock.lock()
        pendingShaderReloads.append((key: key, source: source, url: url))
        shaderReloadLock.unlock()
    }

    private func drainPendingShaderReloads() -> [(key: String, source: String, url: URL)] {
        shaderReloadLock.lock()
        let items = pendingShaderReloads
        pendingShaderReloads.removeAll()
        shaderReloadLock.unlock()
        return items
    }

    var isAnimating: Bool { animating }

    var hasResources: Bool { res != nil }

    var resourceDeviceKey: DeviceKey? { res?.deviceKey }

    var uploadStatsSummary: LabUploadStatsSummary? {
        #if canImport(Metal)
        guard let stats = res?.fx.uploadStats else { return nil }
        return LabUploadStatsSummary(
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

    func render(frame: CompositorFrame<LabState>) {
        let state = frame.runtime.state
        animating = !state.shots.isEmpty

        #if canImport(Metal)
        guard let device = frame.device,
              let cmd = frame.commandBuffer else {
            return
        }

        let deviceKey = frame.deviceKey
        let size = frame.pixelSize
        let format = frame.pixelFormat
        let rebuilt = res == nil
            || res?.deviceKey != deviceKey
            || res?.size.0 != size.0
            || res?.size.1 != size.1
            || res?.format != format

        if rebuilt {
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

        if state.scene.isLit && current.light == nil {
            current.light = try? LightRenderer(device: device, width: w, height: h, outputFormat: .rgba16Float)
            res = current
        }

        let shaderUpdates = drainPendingShaderReloads()
        if !shaderUpdates.isEmpty {
            var reloadErrors: [HotBuildError] = []
            for item in shaderUpdates {
                let normalized = item.key.lowercased()
                let fxMatch = FxEffectKind.allCases.first { kind in
                    normalized == kind.shaderName || normalized == "fx_\(kind.shaderName)"
                }
                if let kind = fxMatch {
                    do {
                        try current.fx.reload(kind: kind, source: item.source)
                    } catch {
                        reloadErrors.append(HotBuildError(
                            source: "metal",
                            file: item.url.path,
                            message: "FxRenderer(\(kind.shaderName)): \(error.localizedDescription)"
                        ))
                    }
                }
                let lightMatch = LightRenderer.LightShaderPass.allCases.first { pass in
                    normalized == pass.rawValue || normalized == "light_\(pass.rawValue)"
                }
                if let pass = lightMatch, let light = current.light {
                    do {
                        try light.reload(pass: pass, source: item.source)
                    } catch {
                        reloadErrors.append(HotBuildError(
                            source: "metal",
                            file: item.url.path,
                            message: "LightRenderer(\(pass.rawValue)): \(error.localizedDescription)"
                        ))
                    }
                }
            }
            if reloadErrors.isEmpty {
                frame.runtime.setHotOverlayStatus(.idle)
            } else {
                frame.runtime.setHotOverlayStatus(.failed(reloadErrors))
            }
        }

        let layers: [FxLayer]
        let t = Float(state.now)
        switch state.scene {
        case .lens:
            let lr = lensRect(state.lens)
            let shape = FxShape.rounded(x: lr.x, y: lr.y, w: lr.w, h: lr.h, radius: lr.h * 0.5)
            layers = [FxLayer(fx: .lens(labLensParams(state)), shape: shape, time: t)]
        case .fire:
            let shape = FxShape.rounded(x: flamesRect.x, y: flamesRect.y, w: flamesRect.w, h: flamesRect.h, radius: 18)
            layers = [FxLayer(fx: .fire(FireParams()), shape: shape, time: t)]
        default:
            let shape = FxShape.rounded(x: 24, y: 24, w: max(32, Float(w) - 48), h: max(32, Float(h) - 48), radius: 12)
            layers = [FxLayer(fx: .glow(GlowParams()), shape: shape, time: t)]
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
