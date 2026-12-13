/// Settled window rendering capability, independent of the renderer used
/// for a transient CPU-first frame. A pending GPU handover has no tier yet.
public enum RenderTier: UInt8, Sendable, Hashable, Codable, CaseIterable {
    case hardwareGpu = 1
    case softwareCpu = 2
    case softwareGpu = 3

    public var isHardware: Bool { self == .hardwareGpu }
    public var isSoftware: Bool { self == .softwareCpu || self == .softwareGpu }
    public var isCpu: Bool { self == .softwareCpu }
    public var isSoftwareGpu: Bool { self == .softwareGpu }

    public static func forGpu(_ softwareAdapter: Bool) -> Self {
        softwareAdapter ? .softwareGpu : .hardwareGpu
    }

    public func toU8() -> UInt8 { rawValue }
    public static func encodeOpt(_ tier: Self?) -> UInt8 { tier?.rawValue ?? 0 }
}

/// GPU tier classifies the actual driver. It is independent of the backend
/// used to allocate images, which remains GPU-backed for a software adapter.
func renderTierForAdapter(_ adapter: GpuFallbackCandidate, driver: String = "") -> RenderTier {
    .forGpu(GpuAdapterPicker.isSoftwareInfo(adapter, driver: driver))
}

func initialCpuRenderTier(_ mode: CpuFirst, gpuFailed: Bool, handoverPossible: Bool) -> RenderTier? {
    if !handoverPossible || gpuFailed || mode == .only { return .softwareCpu }
    return nil
}

extension DisplayGpuAdapter {
    /// Metal and OpenGL identify a running context by name. Neither API
    /// guarantees PCI identifiers, so retain the backend's native strings.
    var tierCandidate: GpuFallbackCandidate {
        .forDriver(backend: backend.rawValue, device: device, vendor: vendor)
    }
}

extension GpuFallbackCandidate {
    /// Browser adapters expose driver strings and an optional software flag.
    /// Use the same classification as desktop contexts without PCI IDs.
    static func forDriver(backend: String, device: String, vendor: String?, software: Bool = false) -> Self {
        let intel = (vendor ?? "").lowercased().contains("intel") || device.lowercased().contains("intel")
        let software = software || device.lowercased().contains("gdi generic")
        return GpuFallbackCandidate(index: 0, name: device, backend: backend,
            deviceType: software ? .cpu : (intel ? .integratedGpu : .other),
            vendor: intel ? GpuPresentPolicy.intelVendorID : 0)
    }
}

extension Runtime {
    func installGpuTier(_ adapter: DisplayGpuAdapter) {
        let candidate = adapter.tierCandidate
        let driver = adapter.version ?? ""
        setRendererKind(.gpu)
        setRenderTier(renderTierForAdapter(candidate, driver: driver))
        setOutlineGliding(GpuPresentPolicy.outlineGlidingForAdapter(candidate, driver: driver))
    }

    func installCpuTier(_ tier: RenderTier?) {
        setRendererKind(.cpu)
        setRenderTier(tier)
    }
}
