// crates/rune-render/src/element_shader/mod.rs
// crates/rune/src/{app/options,el/tx/elements,window/host/gpu_loss/residency}.rs

/// Retain the first occurrence of each pipeline in request order. The
/// renderer has a fixed cache capacity, including for an unbounded sequence.
public func dedupPrewarmSpecs(_ specs: some Sequence<ShaderSpec>) -> [ShaderSpec] {
    var result: [ShaderSpec] = []
    result.reserveCapacity(min(specs.underestimatedCount, maxShaderPipelines))
    mergePrewarmSpecs(&result, specs)
    return result
}

/// Return whether the retained batch acquired any new pipeline keys.
@discardableResult
public func mergePrewarmSpecs(_ batch: inout [ShaderSpec],
                              _ specs: some Sequence<ShaderSpec>) -> Bool {
    let initial = batch.count
    guard initial < maxShaderPipelines else { return false }
    for spec in specs where !batch.contains(where: { $0.contentHash == spec.contentHash }) {
        batch.append(spec)
        if batch.count == maxShaderPipelines { break }
    }
    return batch.count != initial
}

extension App {
    /// Compile the requested pipelines after first presentation. Attached
    /// overlays inherit this list unless they specified their own.
    public func prewarmShaders(_ specs: some Sequence<ShaderSpec>) -> Self {
        var copy = self
        copy.prewarmShaderSpecs = dedupPrewarmSpecs(specs)
        return copy
    }
}

extension AppWindowSpec {
    public func prewarmShaders(_ specs: some Sequence<ShaderSpec>) -> Self {
        var copy = self
        copy.prewarmShaderSpecs = dedupPrewarmSpecs(specs)
        return copy
    }
}

extension SharedWindowSpec {
    /// An explicit empty sequence opts this window out of inheritance.
    public func prewarmShaders(_ specs: some Sequence<ShaderSpec>) -> Self {
        var copy = self
        copy.prewarmShaderSpecs = dedupPrewarmSpecs(specs)
        return copy
    }
}

extension OverlaySpec {
    /// An explicit empty sequence opts this overlay out of inheritance.
    public func prewarmShaders(_ specs: some Sequence<ShaderSpec>) -> Self {
        var copy = self
        copy.prewarmShaderSpecs = dedupPrewarmSpecs(specs)
        return copy
    }
}

extension ConfiguredOverlay {
    public func prewarmShaders(_ specs: some Sequence<ShaderSpec>) -> Self {
        var copy = self
        copy.spec = spec.prewarmShaders(specs)
        return copy
    }
}

extension Tx {
    static let prewarmKey = "rune.prewarmShaders"

    /// Ask the current window to start compiling a pipeline before it is drawn.
    public mutating func prewarmShader(_ spec: ShaderSpec) {
        prewarmShaders(CollectionOfOne(spec))
    }

    public mutating func prewarmShaders(_ specs: some Sequence<ShaderSpec>) {
        var batch = runtimeActions[Self.prewarmKey] as? [ShaderSpec] ?? []
        if mergePrewarmSpecs(&batch, specs) { runtimeActions[Self.prewarmKey] = batch }
    }
}

/// Device work lives at the renderer boundary. Transactions may arrive
/// before the first attachment or while the window is recovering from loss.
protocol ShaderPrewarmHost: AnyObject {
    var prewarmShaders: [ShaderSpec] { get }
    func setPrewarmShaders(_ specs: some Sequence<ShaderSpec>)
    func prewarmShader(_ spec: ShaderSpec)
}

extension OffscreenGPURenderer: ShaderPrewarmHost {}
#if canImport(Metal) && canImport(QuartzCore)
extension MetalRenderer: ShaderPrewarmHost {}
#endif
#if canImport(CRuneGL)
extension PortableGLRenderer: ShaderPrewarmHost {}
#endif

extension Runtime {
    var hasPendingShaderPrewarm: Bool { !companions.gpu.prewarm.isEmpty }

    func takePrewarmShaders() -> [ShaderSpec] {
        defer { companions.gpu.prewarm = [] }
        return companions.gpu.prewarm
    }

    /// Retain for reattachment, then start each dynamic request immediately.
    /// A capped retained list still permits a request for a different pipeline.
    @discardableResult
    func retainPrewarmRequests() -> [ShaderSpec] {
        guard hasPendingShaderPrewarm else { return [] }
        let incoming = takePrewarmShaders()
        mergePrewarmSpecs(&sharedWindowSettings.prewarmShaders, incoming)
        return incoming
    }

    func syncPrewarmShaders(_ renderer: (some ShaderPrewarmHost)?) {
        let incoming = retainPrewarmRequests()
        let retained = sharedWindowSettings.prewarmShaders
        guard !retained.isEmpty, let renderer else { return }
        if renderer.prewarmShaders != retained { renderer.setPrewarmShaders(retained) }
        for spec in incoming { renderer.prewarmShader(spec) }
    }
}
