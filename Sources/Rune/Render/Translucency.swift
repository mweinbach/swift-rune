/// Selects the alpha mode used by the window compositor. On Windows the
/// presentation backend matters, even if the driver advertises alpha on
/// other swapchains. Only a DirectComposition swapchain can composite it.
public enum SurfaceTranslucency {
    public static func mode(supported: [SurfaceCompositeAlphaMode],
                            backend: GpuBackend, windows: Bool) -> SurfaceCompositeAlphaMode? {
        guard !windows || backend == .dx12 else { return nil }
        if supported.contains(.preMultiplied) { return .preMultiplied }
        if supported.contains(.postMultiplied) { return .postMultiplied }
        if supported.contains(.inherit) { return .inherit }
        return nil
    }

    /// An existing device must have enabled all requested features the
    /// adapter exposes. Experimental requests count only after opt-in.
    /// A default Metal backend can fall back if its implementation lacks a
    /// requested feature, whereas an explicit backend selection is final.
    public static func serves(_ candidate: GpuAdapterCandidate,
                              enabled: GpuRequiredFeatures, adapter: GpuRequiredFeatures,
                              wanted: GpuRequiredFeatures, experimental: GpuExperimentalFeatures,
                              automaticMetal: Bool, translucent: Bool, windows: Bool,
                              modes: () -> [SurfaceCompositeAlphaMode]) -> Bool {
        guard candidate.supportsSurface && !candidate.isHeadless else { return false }
        let effective = experimental.filter(wanted)
        guard effective.intersection(adapter).isSubset(of: enabled) else { return false }
        if automaticMetal && candidate.presentationBackend == .metal &&
            !effective.isSubset(of: .metal) { return false }
        guard translucent else { return true }
        return composites(candidate, windows: windows, modes: modes)
    }

    /// Look up capabilities lazily. Probing another adapter's surface can
    /// involve a compositor round trip or even an invalid X11 request.
    /// Preserve the original adapter when none can present alpha safely.
    public static func prefer(in candidates: [GpuAdapterCandidate], pick: GpuPickOutcome,
                              windows: Bool, modes: (Int) -> [SurfaceCompositeAlphaMode]) -> Int? {
        guard candidates.indices.contains(pick.index) else { return nil }
        let current = candidates[pick.index]
        if composites(current, windows: windows, modes: { modes(pick.index) }) {
            return pick.index
        }
        let backends = GpuBackendPolicy.defaultWgpuBackends(windows: windows)
        var best: (Int, UInt8, UInt8, Int)?
        for (index, candidate) in candidates.enumerated() where index != pick.index {
            guard backends.contains(candidate.presentationBackend),
                  pick.shows(candidate), current.isSoftware || !candidate.isSoftware,
                  composites(candidate, windows: windows, modes: { modes(index) }) else { continue }
            let rank = (pick.onCompositorDevice(candidate) ? 0 : 1, candidate.backendRank,
                        candidate.powerRank(.lowPower), index)
            if let best, best <= rank { continue }
            best = rank
        }
        return best?.3 ?? pick.index
    }

    private static func composites(_ candidate: GpuAdapterCandidate, windows: Bool,
                                   modes: () -> [SurfaceCompositeAlphaMode]) -> Bool {
        let backend = candidate.presentationBackend
        guard candidate.supportsSurface, !candidate.isHeadless, !windows || backend == .dx12 else { return false }
        return mode(supported: modes(), backend: backend, windows: windows) != nil
    }
}

private extension GpuAdapterCandidate {
    var presentationBackend: GpuBackend {
        switch backend.lowercased() {
        case "metal": .metal
        case "vulkan": .vulkan
        case "dx12", "d3d12", "direct3d12": .dx12
        case "webgpu", "browserwebgpu": .webGpu
        default: backendRank == 1 ? .gl : .auto
        }
    }
}
