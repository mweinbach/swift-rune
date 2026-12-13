public let DEFAULT_MAX_CACHED_LUTS = 16
public let DEFAULT_MAX_PIPELINES = 128
public let DEFAULT_TARGET_POOL_BUDGET: UInt64 = 192 * 1024 * 1024
public let DEFAULT_MAX_IDLE_FRAMES: UInt64 = 60

public enum GradeError: Error, Sendable, Equatable, CustomStringConvertible {
    case zeroDimensions
    case missingSecondaryInput
    case dimensionMismatch(expected: SIMD2<UInt32>, actual: SIMD2<UInt32>)
    case poolBudgetExceeded(required: UInt64, budget: UInt64)
    case invalidCustomShader(String)
    case unsupportedOnCPU(String)
    case externalTextureFailed(String)
    case gpu(String)

    public var description: String {
        switch self {
        case .zeroDimensions: "grading dimensions must be non-zero"
        case .missingSecondaryInput: "grading chain requires a secondary comparison input"
        case let .dimensionMismatch(expected, actual):
            "grading expected \(expected.x)x\(expected.y), got \(actual.x)x\(actual.y)"
        case let .poolBudgetExceeded(required, budget):
            "intermediate target pool budget exceeded (need \(required) bytes, budget \(budget))"
        case .invalidCustomShader(let message): "invalid custom grading shader (\(message))"
        case .unsupportedOnCPU(let stage): "\(stage) is unsupported on CPU evaluator"
        case .externalTextureFailed(let message): "surface import failed (\(message))"
        case .gpu(let message): message
        }
    }
}

/// Half-float intermediates require a renderable, sampleable and filterable
/// texture. The fallback keeps the chain usable on constrained GPUs.
public func chooseIntermediateFormat(canRenderRGBA16F: Bool, canSampleRGBA16F: Bool,
                                     canFilterRGBA16F: Bool) -> GpuTextureFormat {
    canRenderRGBA16F && canSampleRGBA16F && canFilterRGBA16F ? .rgba16Float : .rgba8Unorm
}

public struct GradeConfig: Sendable, Equatable {
    public var intermediateFormat, lutFormat: GpuTextureFormat
    public var poolBudgetBytes: UInt64
    public var maxCachedPipelines, maxCachedLUTs: Int

    public init(intermediateFormat: GpuTextureFormat = .rgba16Float, lutFormat: GpuTextureFormat = .rgba16Float,
                poolBudgetBytes: UInt64 = DEFAULT_TARGET_POOL_BUDGET, maxCachedPipelines: Int = DEFAULT_MAX_PIPELINES,
                maxCachedLUTs: Int = DEFAULT_MAX_CACHED_LUTS) {
        self.intermediateFormat = intermediateFormat
        self.lutFormat = lutFormat
        self.poolBudgetBytes = poolBudgetBytes
        self.maxCachedPipelines = max(0, maxCachedPipelines)
        self.maxCachedLUTs = max(0, maxCachedLUTs)
    }

    public static func forAdapter(canRenderRGBA16F: Bool, canSampleRGBA16F: Bool, canFilterRGBA16F: Bool) -> Self {
        let format = chooseIntermediateFormat(canRenderRGBA16F: canRenderRGBA16F, canSampleRGBA16F: canSampleRGBA16F,
                                              canFilterRGBA16F: canFilterRGBA16F)
        return Self(intermediateFormat: format, lutFormat: format)
    }

    public func withIntermediateFormat(_ value: GpuTextureFormat) -> Self {
        var copy = self
        copy.intermediateFormat = value
        return copy
    }

    public func withLUTFormat(_ value: GpuTextureFormat) -> Self {
        var copy = self
        copy.lutFormat = value
        return copy
    }

    public func withPoolBudgetBytes(_ value: UInt64) -> Self {
        var copy = self
        copy.poolBudgetBytes = value
        return copy
    }

    public func withMaxCachedPipelines(_ value: Int) -> Self {
        var copy = self
        copy.maxCachedPipelines = max(0, value)
        return copy
    }

    public func withMaxCachedLUTs(_ value: Int) -> Self {
        var copy = self
        copy.maxCachedLUTs = max(0, value)
        return copy
    }
}
