#if !os(WASI)
import Foundation
#if os(Android)
import CRuneAndroid
#endif

enum AndroidPrewarm {
    static let defaultFormat: GpuTextureFormat = .rgba8Unorm

    static func shouldStart(cpuFirst: CpuFirst, override: String?, hasGPU: Bool) -> Bool {
        cpuFirst.resolve(override).mobileAutoPrewarm(hasGPU: hasGPU)
    }

    static func shouldStart(specs: [AnyWindowSpec], override: String?) -> Bool {
        specs.contains { shouldStart(cpuFirst: $0.nativeHostEntry?.cpuFirstMode ?? .default, override: override, hasGPU: false) }
    }

    /// Reject a device made for a different backend before a window borrows it.
    static func select<GPU>(
        backends: [Set<GpuBackend>], build: (GpuBackend) throws -> (GPU, GpuBackend)
    ) -> GPU? {
        for mask in backends {
            guard mask.count == 1, let backend = mask.first, backend != .auto,
                  let (device, actual) = try? build(backend), actual == backend else { continue }
            return device
        }
        return nil
    }

    static func recoveryBackends(
        _ backends: [GpuBackend], current: GpuBackend, alreadyLost: Bool, hasPresented: Bool
    ) -> [GpuBackend] {
        guard let index = backends.firstIndex(of: current) else { return [] }
        // A backend that already presented may recover a transient device
        // loss. A failed first attachment must try a different backend.
        let next = alreadyLost && hasPresented ? index : index + 1
        return Array(backends[next...])
    }
}

/// A single background attempt with two completion points. GPU selection
/// can be observed before shader linking finishes. Only one matching window
/// may move the completed renderer onto its UI thread.
final class AndroidPrewarmSlot<GPU: Sendable, Renderer: Sendable>: @unchecked Sendable {
    private enum Stage { case idle, building, ready, failed }
    private enum Output {
        case idle
        case building(GPU, GpuTextureFormat)
        case ready(GPU, GpuTextureFormat, Renderer)
        case done
    }

    private let condition = NSCondition()
    private var gpuStage = Stage.idle
    private var output = Output.idle
    private var cancelled = false

    func beginStart() -> Bool {
        condition.withLock {
            guard !cancelled, gpuStage == .idle else { return false }
            gpuStage = .building
            return true
        }
    }

    func spawnFailed() {
        condition.withLock {
            if gpuStage == .building { gpuStage = .failed }
            output = .done
            condition.broadcast()
        }
    }

    func runWorker(
        buildGPU: () throws -> GPU?,
        buildRenderer: (GPU, GpuTextureFormat) throws -> Renderer?
    ) {
        guard let gpu = try? buildGPU() else { spawnFailed(); return }
        let format = AndroidPrewarm.defaultFormat
        let proceed = condition.withLock {
            guard gpuStage == .building, !cancelled else {
                gpuStage = .failed
                output = .done
                condition.broadcast()
                return false
            }
            gpuStage = .ready
            output = .building(gpu, format)
            condition.broadcast()
            return true
        }
        guard proceed else { return }
        let renderer = try? buildRenderer(gpu, format)
        condition.withLock {
            if !cancelled, case .building = output, let renderer {
                output = .ready(gpu, format, renderer)
            } else {
                output = .done
            }
            condition.broadcast()
        }
        // A cancelled build can destroy a native renderer, including its
        // GL context and asset references, only after unlocking.
        withExtendedLifetime(renderer) {}
    }

    func waitGPU() {
        condition.lock()
        while gpuStage == .building && !cancelled { condition.wait() }
        condition.unlock()
    }

    func take(format target: GpuTextureFormat, sameGPU: (GPU) -> Bool) -> Renderer? {
        condition.lock()
        while true {
            switch output {
            case .ready(let gpu, let format, let renderer):
                output = .done
                condition.unlock()
                return format == target && sameGPU(gpu) ? renderer : nil
            case .building(let gpu, let format):
                if format != target || !sameGPU(gpu) {
                    cancelAndUnlock()
                    return nil
                }
                condition.wait()
            case .idle:
                guard gpuStage == .building && !cancelled else {
                    condition.unlock()
                    return nil
                }
                guard target == AndroidPrewarm.defaultFormat else {
                    cancelAndUnlock()
                    return nil
                }
                condition.wait()
            case .done:
                condition.unlock()
                return nil
            }
        }
    }

    private func cancelAndUnlock() {
        let retired = output
        cancelled = true
        if gpuStage == .ready { gpuStage = .failed }
        output = .done
        condition.broadcast()
        condition.unlock()
        withExtendedLifetime(retired) {}
    }

    func discard() {
        condition.lock()
        cancelAndUnlock()
    }
}

#if os(Android)
/// No EGL state is shared between activity or embedded-view renderers.
/// A successful transfer moves both the context and its owning GL objects.
final class AndroidRendererPrewarm {
    private final class Device: @unchecked Sendable {
        let raw: OpaquePointer
        init?(_ activity: UnsafeMutableRawPointer?) {
            guard let raw = rune_android_warm_assets(activity) else { return nil }
            self.raw = raw
        }
        deinit { rune_android_warm_destroy(raw) }

        func read(_ name: String) throws -> String {
            guard let raw = rune_android_warm_shader(self.raw, name) else {
                throw PortableGLRenderer.RenderError("Missing APK shader asset GL/\(name)")
            }
            defer { rune_android_free_string(raw) }
            return String(cString: raw)
        }
    }

    private final class Prepared: @unchecked Sendable {
        let device: Device
        var renderer: PortableGLRenderer?
        init(_ device: Device, _ renderer: PortableGLRenderer) {
            self.device = device
            self.renderer = renderer
        }

        deinit {
            // A discarded result has no current context on this thread.
            // Drop its host allocations before Device destroys the context.
            renderer?.abandon()
        }
    }

    private let slot = AndroidPrewarmSlot<Device, Prepared>()

    init<State>(activity: UnsafeMutableRawPointer?, app: App<State>) {
        guard AndroidPrewarm.shouldStart(
            cpuFirst: app.cpuFirstMode, override: ProcessInfo.processInfo.environment["RUNE_CPU_FIRST"], hasGPU: false
        ), GpuBackendPolicy.windowBackend(app.gpuBackendPreference) == .gl,
              let device = Device(activity), slot.beginStart() else { return }
        let thread = Thread { [slot] in
            slot.runWorker {
                AndroidPrewarm.select(backends: [[.gl]]) { backend in
                    guard rune_android_warm_open(device.raw) != 0 else {
                        throw PortableGLRenderer.RenderError("EGL did not provide a prewarm context")
                    }
                    return (device, backend)
                }
            } buildRenderer: { device, _ in
                let renderer = try PortableGLRenderer.forSurface(
                    resolve: rune_android_resolve, isGLES: true, bundledShaderAssets: true, shaderSource: device.read)
                try renderer.prepareFrameProgram()
                guard rune_android_warm_complete(device.raw) != 0 else {
                    renderer.abandon()
                    return nil
                }
                return Prepared(device, renderer)
            }
        }
        thread.name = "rune-android-gpu-prewarm"
        thread.start()
    }

    func take(
        display: UnsafeMutableRawPointer?, config: UnsafeMutableRawPointer?,
        renderer: inout PortableGLRenderer?
    ) -> UnsafeMutableRawPointer? {
        guard renderer == nil else { slot.discard(); return nil }
        guard let prepared = slot.take(format: AndroidPrewarm.defaultFormat, sameGPU: {
            rune_android_warm_matches($0.raw, display, config) != 0
        }), let context = rune_android_warm_take(prepared.device.raw) else { return nil }
        renderer = prepared.renderer
        prepared.renderer = nil
        return context
    }

    deinit { slot.discard() }
}
#endif
#endif
