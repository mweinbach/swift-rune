// Device setup and fallback for native window and offscreen renderers.
// crates/rune/src/render/surface_setup.rs

extension SurfaceSetupError {
    public static func fromConfigure(_ prefix: String, error: SurfaceConfigureError) -> Self {
        let failure: GpuFallbackFailure = switch error.kind {
        case .outOfMemory: .outOfMemory
        case .deviceLost: .deviceLost
        case .refused, .other: .surfaceRefused
        }
        return Self(kind: failure, message: prefix.isEmpty ? error.message : "\(prefix): \(error.message)")
    }

    static func classify(_ error: any Error, defaultKind: GpuFallbackFailure) -> Self {
        switch error {
        case let error as Self: error
        case let error as SurfaceConfigureError: .fromConfigure("", error: error)
        case let error as ShaderError: .fromShader(error)
        case let error as GpuCapturedError:
            .init(kind: error.filter == .outOfMemory ? .outOfMemory : .shaderRejected, message: error.description)
        default: .init(kind: defaultKind, message: String(describing: error))
        }
    }
}

extension SurfaceSetupPolicy {
    static func shouldRefreshStaleInstance(
        alreadyRefreshed: Bool, pinnedOverride: Bool, kind: GpuFallbackFailure, isCurrent: Bool
    ) -> Bool {
        !alreadyRefreshed && !pinnedOverride && !isCurrent && kind != .outOfMemory
    }

    private static func reportAdapterFallback(
        _ first: GpuFallbackCandidate, _ error: String, _ chosen: GpuFallbackCandidate, presented: Bool
    ) {
        let target = presented ? "this surface" : "offscreen"
        let message = "\(first.name) (\(first.backend)) could not draw \(target) (\(error))"
            + "; falling back to \(chosen.name) (\(chosen.backend), \(chosen.deviceType.rawValue))"
        RuneStandardIO.error("rune: \(message)\n")
        Diagnostic.emit(.gpu, .degraded, .gpuAdapterFallback, message: message)
    }

    /// The driver's first choice pays no fallback enumeration or surface recreation.
    /// Drivers that own a display instance can refresh it once. A backend switch
    /// retries the same physical GPU, while driver widening skips known failures.
    static func trySetup<Instance, Surface, Adapter, Device, Output>(
        instance initial: Instance, policy: GpuFallbackPolicy, pinnedOverride: Bool = false,
        presented: Bool, translucent: Bool = false,
        displays: [(vendor: UInt32, device: UInt32)] = [], compositorPci: String? = nil,
        makeSurface: (Instance) throws -> Surface,
        pick: (Instance, Surface) throws -> Adapter,
        enumerate: (Instance) -> [Adapter],
        describe: (Adapter, Surface, Int) -> GpuFallbackCandidate,
        create: (Adapter) throws -> Device,
        setup: (Device, Surface) throws -> Output,
        isCurrent: (Instance) -> Bool = { _ in true },
        refresh: (Instance) -> Instance = { $0 },
        fallbackInstance: (Instance, _ allowWiden: Bool, SurfaceSetupError) -> (InstanceFallbackAction, Instance)? = { _, _, _ in nil }
    ) throws(SurfaceSetupError) -> Output {
        var instance = initial
        var surface: Surface?
        var refreshed = false
        var replaced = false
        let choice: GpuFallbackPolicy = pinnedOverride ? .pinned : policy

        func ensureSurface() throws(SurfaceSetupError) {
            if surface == nil {
                do { surface = try makeSurface(instance) }
                catch {
                    throw SurfaceSetupError(kind: .surfaceCreate, message: String(describing: error))
                }
            }
        }

        func refreshStale(_ failure: SurfaceSetupError) -> Bool {
            guard shouldRefreshStaleInstance(alreadyRefreshed: refreshed, pinnedOverride: pinnedOverride,
                                            kind: failure.kind, isCurrent: isCurrent(instance)) else { return false }
            refreshed = true
            surface = nil
            instance = refresh(instance)
            return true
        }

        func replace(_ failure: SurfaceSetupError, allowWiden: Bool) -> InstanceFallbackAction? {
            guard !replaced,
                  GpuFallbackChain.decide(policy: .automatic, failure: failure.kind) == .moveOn,
                  let (action, next) = fallbackInstance(instance, allowWiden, failure),
                  action == nextInstanceFallback(canSwitchBackend: action == .switchBackend,
                                                 canWiden: action == .widen && allowWiden,
                                                 kind: failure.kind) else { return nil }
            replaced = true
            surface = nil
            instance = next
            return action
        }

        // Creation has not bound anything to this surface. After a setup
        // rejection a new surface must be made before trying another adapter.
        func attempt(_ adapter: Adapter) -> Result<Output, SurfaceSetupError> {
            let device: Device
            do { device = try create(adapter) }
            catch { return .failure(.classify(error, defaultKind: .deviceCreate)) }
            do { return .success(try setup(device, surface!)) }
            catch {
                surface = nil
                return .failure(.classify(error, defaultKind: .surfaceRefused))
            }
        }

        while true {
            try ensureSurface()
            let adapter: Adapter
            do { adapter = try pick(instance, surface!) }
            catch {
                let failure = SurfaceSetupError.classify(error, defaultKind: .deviceCreate)
                surface = nil
                if refreshStale(failure) || replace(failure, allowWiden: choice == .automatic) != nil { continue }
                throw failure
            }
            let first = describe(adapter, surface!, 0)
            let failure: SurfaceSetupError
            switch attempt(adapter) {
            case let .success(result): return result
            case let .failure(error): failure = error
            }
            if refreshStale(failure) { continue }
            var state = GpuFallbackState.first(policy: choice)
            let failed = GpuFallbackEvent.failed(kind: failure.kind, error: failure.message)
            guard GpuFallbackChain.step(state: &state, event: failed).first == .enumerateFallbacks else {
                if replace(failure, allowWiden: false) == .switchBackend { continue }
                throw failure
            }

            var tried = [first]
            var switchedBackend = false
            while true {
                try ensureSurface()
                let offers = enumerate(instance)
                let candidates = offers.enumerated().map { index, adapter in
                    var candidate = describe(adapter, surface!, index)
                    candidate.index = index
                    return candidate
                }
                let ordered = GpuFallbackChain.orderFallbacks(
                    tried: tried, candidates: candidates, displays: displays,
                    compositorPci: compositorPci, wantTranslucent: translucent)
                var event = GpuFallbackEvent.candidates(ordered)
                var last = failure
                while case let .tryCandidate(index) = GpuFallbackChain.step(state: &state, event: event).first {
                    try ensureSurface()
                    switch attempt(offers[index]) {
                    case let .success(result):
                        _ = GpuFallbackChain.step(state: &state, event: .succeeded)
                        if !switchedBackend {
                            reportAdapterFallback(first, failure.message, candidates[index], presented: presented)
                        }
                        return result
                    case let .failure(error):
                        last = error
                        tried.append(candidates[index])
                        event = .failed(kind: error.kind, error: error.message)
                    }
                }
                if GpuFallbackChain.decide(policy: .automatic, failure: last.kind) == .stop { throw last }
                guard let action = replace(failure, allowWiden: true) else { throw failure }
                if action == .switchBackend {
                    switchedBackend = true
                    tried.removeAll()
                }
                state = .needFallbacks(firstError: failure.message)
            }
        }
    }
}
