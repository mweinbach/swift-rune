// Structural runs need layout, semantics and the normal script clock. A GPU
// becomes necessary only if a consumer actually requests rendered pixels.
extension ToolingArgs {
    func skipsGPUUpfront(
        hasFrameSink: Bool = false, hasGPUSink: Bool = false, hasCompositor: Bool = false,
        hasInitialGPU: Bool = false
    ) -> Bool {
        #if canImport(Metal)
        if HeadlessExternalGpu.current != nil { return false }
        #endif
        return treePath != nil && snapPath == nil && videoPath == nil && outDir == nil
            && framesDir == nil && stripPath == nil && !firstPixels && cpuBootDirectory == nil
            && !requireGPU && !hasFrameSink && !hasGPUSink && !hasCompositor && !hasInitialGPU
    }
}

enum HeadlessGPUSelection {
    @TaskLocal static var onSelection: (@Sendable () -> Void)?

    static func select(_ args: ToolingArgs) throws -> OffscreenGPURenderer? {
        onSelection?()
        return try OffscreenGPURenderer.selected(for: args)
    }
}

extension ScriptStep {
    var allowsIdleText: Bool {
        switch action {
        case .mark, .awaitKey, .selectWindow: true
        default: false
        }
    }
}

extension Runtime {
    func performHeadlessTextIdle(_ host: HostObservability?) {
        // No frame sequence on a between-frame preparation slice. Its cost
        // must not be included in the following input/update interval.
        let scope = host?.scopeStages(seq: nil)
        defer { scope?.end() }
        _ = textIdleTurn()
    }
}
