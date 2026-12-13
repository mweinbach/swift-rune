// crates/rune/src/render/facade/damage_pose.rs
public typealias UploadPrefixStats = UploadFastPathSnapshot

extension OffscreenGPURenderer {
    public var uberShader: String {
        #if canImport(Metal)
        metal.uberShader
        #elseif canImport(CRuneOffscreenGL)
        gl.uberShader
        #else
        "classic"
        #endif
    }

    public var uploadStatsEpoch: UInt64 { uploadPrefixStats().producerKey.statsEpoch }

    public func uploadPrefixStats() -> UploadPrefixStats {
        uploadFastPathSnapshot() ?? UploadPrefixStats()
    }

    public func takeUploadPrefixStats() -> UploadPrefixStats {
        #if canImport(Metal)
        metal.takeUploadPrefixStats()
        #elseif canImport(CRuneOffscreenGL)
        gl.takeUploadPrefixStats()
        #else
        UploadPrefixStats()
        #endif
    }

    public func resetUploadPrefixStats() {
        #if canImport(Metal)
        metal.resetUploadPrefixStats()
        #elseif canImport(CRuneOffscreenGL)
        gl.resetUploadPrefixStats()
        #endif
    }

    public func setStrictUploadPrefixCheck(_ strict: Bool) {
        #if canImport(Metal)
        metal.setStrictUploadPrefixCheck(strict)
        #elseif canImport(CRuneOffscreenGL)
        gl.setStrictUploadPrefixCheck(strict)
        #endif
    }

    public func layerEncodePasses() -> UInt64 { UInt64(clamping: layerStats().extraPasses) }

    public func isPoseArmed() -> Bool { poseBackend?.isPoseArmed() ?? false }
    public func pose16BWrites() -> UInt64 { poseBackend?.pose16BWrites() ?? 0 }
    public func poseChromeQuadWrites() -> UInt64 { poseBackend?.poseChromeQuadWrites() ?? 0 }
    public func poseChromeBytes() -> UInt64 { poseBackend?.poseChromeBytes() ?? 0 }
    public func lastPoseSubmit() -> PoseSubmit? { poseBackend?.lastPoseSubmit() }
    public func poseDraws() -> UInt64 { poseBackend?.poseDraws() ?? 0 }

    public func gpuResourceUsageFor(_ windowID: UInt64) -> GpuResourceUsage {
        gpuResourceUsage(windowID: windowID)
    }

    public var prewarmEffects: PrewarmEffects {
        #if canImport(Metal)
        metal.prewarmEffects
        #else
        preparation.prewarmEffects
        #endif
    }

    public func setPrewarmEffects(_ effects: PrewarmEffects) {
        preparation.prewarmEffects = effects
        #if canImport(Metal)
        metal.setPrewarmEffects(effects)
        #endif
    }

    public func setPrewarmEffects(_ enabled: Bool) { setPrewarmEffects(PrewarmEffects(enabled)) }

    public func makeBackdropBlur() throws {
        #if canImport(Metal)
        try metal.makeBackdropBlur()
        #elseif canImport(CRuneOffscreenGL)
        try context.makeCurrent()
        try gl.prepareFrameProgram()
        #else
        throw OffscreenRenderError.unavailable("No GPU blur backend on this platform")
        #endif
    }

    public func makeLayerBlur() throws {
        #if canImport(Metal)
        try metal.makeLayerBlur()
        #else
        // The portable backend links both kernels in the same program.
        try makeBackdropBlur()
        #endif
    }

    #if canImport(Dispatch) && !os(WASI)
    public static func benchCalibrateCpuClock() { EffectWarmTiming.calibrateCpuClock() }

    public func benchTriggerEffectWarm() throws {
        guard !prewarmEffects.isEmpty else { return }
        #if canImport(Metal)
        guard let command = metal.commandQueue.makeCommandBuffer() else {
            throw OffscreenRenderError.capture("Cannot schedule effect prewarm")
        }
        metal.renderEngine.warmAfterPresentation(command)
        command.commit()
        command.waitUntilCompleted()
        if let error = command.error { throw error }
        #elseif canImport(CRuneOffscreenGL)
        // The owning GL context links all built-in layer effects together.
        try preparation.effectWarmTiming.measure { try makeBackdropBlur() }
        #endif
    }

    public func benchWaitEffectWarm() {
        #if canImport(Metal)
        metal.waitEffectWarm()
        #endif
    }

    public func benchEffectWarmTiming() -> EffectWarmTiming {
        #if canImport(Metal)
        metal.benchEffectWarmTiming()
        #else
        preparation.effectWarmTiming
        #endif
    }
    #endif
}
