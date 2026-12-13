#if !os(WASI)
import Foundation

/// A backend instance owns its native dispatch tables. Vulkan and GLES
/// surfaces must never be constructed through one another's instance.
final class AndroidBackendInstances<Instance> {
    private var instances: [GpuBackend: Instance] = [:]

    func instance(_ backend: GpuBackend, make: (GpuBackend) throws -> Instance) rethrows -> Instance {
        if let existing = instances[backend] { return existing }
        let fresh = try make(backend)
        instances[backend] = fresh
        return fresh
    }
}

enum AndroidCachedGPUOrigin: Equatable {
    case prewarm
    case verified(hasPresented: Bool)
}

struct AndroidAcquiredSurface<GPU, Surface, Config> {
    let gpu: GPU
    let surface: Surface
    let configured: Config
    let replacedGPU: Bool
}

/// Anchor the animation clock to vsync even when GPU work delayed the
/// callback. A late callback must never undo a previously sampled target.
struct AndroidFrameTargetClock {
    private(set) var last: Double = 0

    mutating func advance(now: Double, scale: Double, lagNanos: Int64) -> Double {
        if scale > 0, scale.isFinite,
           let target = AndroidSurfaceGuard.frameTarget(now: now / scale, lagNanos: lagNanos) {
            last = max(last, target * scale)
        } else {
            last = max(last, now)
        }
        return last
    }
}

extension AndroidSurfaceGuard {
    static func presentMode(_ offered: [WindowPresentMode]) -> WindowPresentMode {
        .select(offered, frameCallbackPaced: true, allowNoVsync: false)
    }

    /// GLES has a thread-bound EGL context. Native video waits also need
    /// ordering against the UI-thread queue and may not be offloaded.
    static func canOffloadPresent(backend: GpuBackend, submitsPlainly: Bool, gpuLost: Bool) -> Bool {
        backend == .vulkan && submitsPlainly && !gpuLost
    }

    /// The first Vulkan present on a new window must finish before the
    /// ready hook and shader warmup. GLES always stays on its owning thread.
    static func canOffloadSurfacePresent(backend: GpuBackend, submitsPlainly: Bool,
                                         gpuLost: Bool, surfacePresented: Bool) -> Bool {
        surfacePresented && canOffloadPresent(backend: backend, submitsPlainly: submitsPlainly, gpuLost: gpuLost)
    }

    static func frameTarget(now: Double, lagNanos: Int64) -> Double? {
        guard now.isFinite, lagNanos != 0, (-50_000_000...100_000_000).contains(lagNanos) else { return nil }
        let target = now - Double(lagNanos) * 1e-9
        return target.isFinite && target >= 0 ? target : nil
    }

    static func reportBackendFallback(_ backend: GpuBackend, priorErrors: [String]) {
        let message = "android GPU surface using \(backend.rawValue) after prior backend failure (\(priorErrors.joined(separator: "; ")))"
        Diagnostic.emit(.gpu, .degraded, .gpuAdapterFallback, message: message)
        FileHandle.standardError.write(Data("rune: \(message)\n".utf8))
    }

    /// A probe is successful only when a frame could actually be submitted.
    /// In particular, a Vulkan device can be created successfully and still
    /// run out of memory when configuring the native window.
    static func select<Instance, GPU, Surface, Config>(
        priorErrors: [String] = [],
        backends: [Set<GpuBackend>],
        instance: (GpuBackend) throws -> Instance,
        makeSurface: (Instance, GpuBackend) throws -> Surface,
        makeGPU: (Instance, Surface, GpuBackend) throws -> (GPU, GpuBackend, Bool),
        configure: (GPU, Surface) throws -> Config
    ) throws(AndroidSurfaceError) -> AndroidAcquiredSurface<GPU, Surface, Config> {
        var errors = priorErrors
        for mask in backends {
            guard mask.count == 1, let backend = mask.first, backend != .auto else {
                let names = mask.map(\.rawValue).sorted().joined(separator: ", ")
                errors.append("[\(names)]: expected a single backend mask")
                continue
            }
            // Keep these scoped to this attempt. Some drivers reject an
            // ANativeWindow while an earlier backend still owns its surface.
            do {
                let source = try instance(backend)
                let surface = try makeSurface(source, backend)
                let (gpu, actual, supported) = try makeGPU(source, surface, backend)
                guard GpuBackendPolicy.singleBackendMatches(actual, expected: mask) else {
                    throw AndroidSurfaceError("adapter backend \(actual.rawValue) does not match surface backend \(backend.rawValue)")
                }
                guard supported else {
                    throw AndroidSurfaceError("adapter backend \(actual.rawValue) does not support ANativeWindow surface")
                }
                let config = try configure(gpu, surface)
                if !errors.isEmpty { reportBackendFallback(backend, priorErrors: errors) }
                return AndroidAcquiredSurface(gpu: gpu, surface: surface, configured: config, replacedGPU: true)
            } catch {
                errors.append("\(backend.rawValue): \(error)")
            }
        }
        if errors.isEmpty { throw AndroidSurfaceError("no Android GPU backends configured") }
        throw AndroidSurfaceError("no usable Android GPU surface backend (\(errors.joined(separator: "; ")))")
    }

    /// Reuse a device only after verifying it against this window. Reprobe
    /// a backend after device loss if it actually presented before the loss.
    static func acquireConfigured<Instance, GPU, Surface, Config>(
        cached: (GPU, AndroidCachedGPUOrigin)?,
        backends: [GpuBackend] = GpuBackendPolicy.androidSurfaceBackends,
        backendOf: (GPU) -> GpuBackend,
        isLost: (GPU) -> Bool,
        surfaceForCachedGPU: (GPU) throws -> Surface,
        isSupported: (GPU, Surface) -> Bool,
        discardCached: () -> Void,
        instance: (GpuBackend) throws -> Instance,
        makeSurface: (Instance, GpuBackend) throws -> Surface,
        makeGPU: (Instance, Surface, GpuBackend) throws -> (GPU, GpuBackend, Bool),
        configure: (GPU, Surface) throws -> Config,
        storeVerified: (GPU) -> Void
    ) throws(AndroidSurfaceError) -> AndroidAcquiredSurface<GPU, Surface, Config> {
        var probes = backends
        var errors: [String] = []
        if let (gpu, origin) = cached {
            let backend = backendOf(gpu)
            let lost = isLost(gpu)
            var unsupportedPrewarm = false
            do {
                guard !lost else { throw AndroidSurfaceError("cached GPU device was lost") }
                let surface = try surfaceForCachedGPU(gpu)
                guard isSupported(gpu, surface) else {
                    unsupportedPrewarm = origin == .prewarm
                    throw AndroidSurfaceError("cached Android GPU adapter does not support ANativeWindow surface")
                }
                let config = try configure(gpu, surface)
                storeVerified(gpu)
                return AndroidAcquiredSurface(gpu: gpu, surface: surface, configured: config, replacedGPU: false)
            } catch {
                discardCached()
                if !unsupportedPrewarm {
                    probes = AndroidPrewarm.recoveryBackends(
                        backends, current: backend, alreadyLost: lost, hasPresented: origin == .verified(hasPresented: true))
                }
                let reason = "\(backend.rawValue): \(error)"
                guard !probes.isEmpty else { throw AndroidSurfaceError(reason) }
                errors.append(reason)
            }
        }
        let result = try select(
            priorErrors: errors, backends: probes.map { [$0] }, instance: instance,
            makeSurface: makeSurface, makeGPU: makeGPU, configure: configure
        )
        storeVerified(result.gpu)
        return result
    }
}
#endif
