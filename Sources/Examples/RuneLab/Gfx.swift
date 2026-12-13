import Foundation
#if canImport(Metal)
import Metal
#endif
import Rune
import RuneDemoRendering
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

/// Average the frame reports already produced by the host. Sampling the
/// readout must never turn the display link on for a resting scene.
struct LabReadout {
    private struct Mean {
        var sum: Double = 0
        var count = 0
        var value: Double? { count > 0 ? sum / Double(count) : nil }

        mutating func add(_ ms: Double) {
            guard ms.isFinite, ms >= 0 else { return }
            sum += ms
            count += 1
        }
    }

    private var cpu = Mean()
    private var gpu = Mean()
    private var totalGPU = Mean()
    private var lastPointer: Vec2?
    private var lastPush: Double?
    private var shown: LabPerf?

    mutating func observe(_ event: FrameObservation) {
        guard case .gpuTime(let result) = event else { return }
        let ms = Double(result.gpuUs) / 1000
        gpu.add(ms)
        totalGPU.add(ms)
    }

    mutating func frame(now: Double, pointer: Vec2?, animating: Bool, cpuMs: Double,
                        rebuilt: Bool, draws: UInt32, previous: LabPerf) -> LabPerf? {
        let moved = lastPointer != pointer
        lastPointer = pointer
        if !rebuilt { cpu.add(cpuMs) }
        let due = lastPush.map { now - $0 >= 0.25 } ?? true
        let changed = shown.map { $0.live != animating } ?? false
        guard (due && (animating || moved)) || changed else { return nil }

        let reading = LabPerf(cpuMs: cpu.value.map { Float($0) } ?? previous.cpuMs,
                              gpuMs: gpu.value.map { Float($0) } ?? previous.gpuMs,
                              draws: draws, live: animating)
        cpu = Mean()
        gpu = Mean()
        lastPush = now
        func hundredths(_ value: Float) -> Float { (value * 100).rounded() }
        if let shown, shown.live == reading.live,
           hundredths(shown.cpuMs) == hundredths(reading.cpuMs),
           shown.gpuMs.map(hundredths) == reading.gpuMs.map(hundredths) { return nil }
        shown = reading
        return reading
    }

    var summary: String {
        guard let average = totalGPU.value else { return "lab: no GPU timestamps" }
        return "lab: gpu frame mean \(String(format: "%.3f", average)) ms over \(totalGPU.count) timed frames"
    }
}

/// Custom GPU compositor for `RuneLab` (`examples/lab/src/gfx.rs` & `gfx/gpu.rs`).
/// Tracks `(DeviceKey, size, format)`, drops resources on `releaseGpu()`, rebuilds HDR/FX/Light
/// resources when the device changes, and records FX uploads via `prepareWithEncoder`.
final class LabGfx: Compositor, @unchecked Sendable {
    typealias State = LabState

    private let gpu = DemoGPU(fireSimulation: true)
    private(set) var lastError: String?

    private var animating: Bool = false
    private let live = LabLive()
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

    private var readout = LabReadout()
    private var viewPending = false

    func observe(_ event: FrameObservation) { readout.observe(event) }
    func summary() -> String? { readout.summary }
    var isAnimating: Bool { animating || viewPending }

    var hasResources: Bool { gpu.deviceKey != nil }

    var resourceDeviceKey: DeviceKey? { gpu.deviceKey }

    var uploadStatsSummary: LabUploadStatsSummary? {
        #if canImport(Metal)
        guard let stats = gpu.fx?.uploadStats else { return nil }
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
        gpu.release()
    }

    func render(frame: CompositorFrame<LabState>) {
        let start = ContinuousClock.now
        lastError = nil
        viewPending = false
        guard let source = frame.renderFrame else { frame.drawUI(); return }
        do {
            let canvas = LabCanvas(frame)
            let effects = canvas.effects(live)
            let lit = canvas.state.scene.isLit
            let moving = canvas.state.scene == .motion && !effects.isEmpty
            let plan = try LabPaint(source, scene: canvas.state.scene, movingCard: moving,
                                    cardOffsetPx: canvas.cardOffsetPx)
            let scene = lit && !plan.lit.isEmpty ? canvas.lightScene(plan.surfaces, live) : nil
            animating = live.moving || effects.contains(where: \.layer.isAnimating)
                || (canvas.state.scene == .gi && !canvas.state.reduced)
            try gpu.draw(frame, lighting: scene == nil ? nil : .run) { passes in
                #if canImport(Metal)
                reloadShaders(frame: frame)
                #endif
                try passes.draw(plan, scale: canvas.scale, clip: canvas.clip, lighting: scene, effects: effects)
            }
            let elapsed = start.duration(to: .now).components
            let ms = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) * 1e-15
            if let value = readout.frame(now: frame.clock, pointer: frame.pointer, animating: animating,
                                         cpuMs: frame.updateMilliseconds + ms, rebuilt: gpu.rebuilt,
                                         draws: gpu.effectsDrawn, previous: canvas.state.perf) {
                frame.runtime.state.perf = value
                frame.runtime.invalidate()
                viewPending = true
            }
            frame.runtime.state.now = frame.clock
        } catch {
            lastError = String(describing: error)
            frame.drawUI()
        }
    }

    #if canImport(Metal)
    private func reloadShaders(frame: CompositorFrame<LabState>) {
        guard let fx = gpu.fx else { return }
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
                        try fx.reload(kind: kind, source: item.source)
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
                if let pass = lightMatch, let light = gpu.light {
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

    }
    #endif
}
