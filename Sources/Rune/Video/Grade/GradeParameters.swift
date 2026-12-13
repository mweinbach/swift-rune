public let MAX_BLUR_RADIUS: Float = 32
public let DEFAULT_CONTRAST_PIVOT: Float = 0.18

private let gradeIdentityEpsilon: Float = 1e-6

@inline(__always)
internal func gradeFinite(_ value: Float, _ fallback: Float) -> Float {
    value.isFinite ? value : fallback
}

@inline(__always)
internal func gradeClamped(_ value: Float, _ low: Float, _ high: Float, _ fallback: Float) -> Float {
    guard value.isFinite else { return fallback }
    return value < low ? low : value > high ? high : value
}

private func gradeNear(_ value: Float, _ expected: Float) -> Bool {
    value.isFinite && abs(value - expected) <= gradeIdentityEpsilon
}

private func gradeNear(_ value: SIMD3<Float>, _ expected: Float) -> Bool {
    gradeNear(value.x, expected) && gradeNear(value.y, expected) && gradeNear(value.z, expected)
}

private protocol GradeBuilder {}
private extension GradeBuilder {
    func updated<T>(_ key: WritableKeyPath<Self, T>, _ value: T) -> Self {
        var copy = self
        copy[keyPath: key] = value
        return copy
    }
}

/// Grading normally operates on linear RGB. Use sourceEncoded for transforms
/// calibrated against the source's encoded channels, including display LUTs.
public enum GradingSpace: Sendable, Hashable {
    case linear, sourceEncoded
}

public struct PrimaryGrade: Sendable, Equatable, GradeBuilder {
    public var lift, gamma, gain: SIMD3<Float>
    public var exposure, contrast, pivot, saturation, temperature, tint: Float

    public init(lift: SIMD3<Float> = .zero, gamma: SIMD3<Float> = .one, gain: SIMD3<Float> = .one,
                exposure: Float = 0, contrast: Float = 1, pivot: Float = DEFAULT_CONTRAST_PIVOT,
                saturation: Float = 1, temperature: Float = 0, tint: Float = 0) {
        self.lift = lift
        self.gamma = gamma
        self.gain = gain
        self.exposure = exposure
        self.contrast = contrast
        self.pivot = pivot
        self.saturation = saturation
        self.temperature = temperature
        self.tint = tint
    }

    public static let identity = Self()
    public var isIdentity: Bool {
        gradeNear(lift, 0) && gradeNear(gamma, 1) && gradeNear(gain, 1) && gradeNear(exposure, 0)
            && gradeNear(contrast, 1) && gradeNear(saturation, 1) && gradeNear(temperature, 0) && gradeNear(tint, 0)
    }

    internal var whiteBalanceRGB: SIMD3<Float> {
        let temp = gradeClamped(temperature, -1, 1, 0)
        let tint = gradeClamped(tint, -1, 1, 0)
        return SIMD3(max(1 + temp * 0.18 + tint * 0.06, 0.1),
                     max(1 - tint * 0.12, 0.1),
                     max(1 - temp * 0.18 + tint * 0.06, 0.1))
    }

    public func withLift(_ value: SIMD3<Float>) -> Self { updated(\.lift, value) }
    public func withGamma(_ value: SIMD3<Float>) -> Self { updated(\.gamma, value) }
    public func withGain(_ value: SIMD3<Float>) -> Self { updated(\.gain, value) }
    public func withExposure(_ value: Float) -> Self { updated(\.exposure, value) }
    public func withContrast(_ value: Float) -> Self { updated(\.contrast, value) }
    public func withPivot(_ value: Float) -> Self { updated(\.pivot, value) }
    public func withSaturation(_ value: Float) -> Self { updated(\.saturation, value) }
    public func withTemperature(_ value: Float) -> Self { updated(\.temperature, value) }
    public func withTint(_ value: Float) -> Self { updated(\.tint, value) }
}

/// American Society of Cinematographers Color Decision List (ASC CDL v1.2).
public struct ASCCDL: Sendable, Equatable, GradeBuilder {
    public var slope, offset, power: SIMD3<Float>
    public var saturation: Float

    public init(slope: SIMD3<Float> = .one, offset: SIMD3<Float> = .zero, power: SIMD3<Float> = .one,
                saturation: Float = 1) {
        self.slope = slope
        self.offset = offset
        self.power = power
        self.saturation = saturation
    }

    public static let identity = Self()
    public var isIdentity: Bool {
        gradeNear(slope, 1) && gradeNear(offset, 0) && gradeNear(power, 1) && gradeNear(saturation, 1)
    }

    public func withSlope(_ value: SIMD3<Float>) -> Self { updated(\.slope, value) }
    public func withOffset(_ value: SIMD3<Float>) -> Self { updated(\.offset, value) }
    public func withPower(_ value: SIMD3<Float>) -> Self { updated(\.power, value) }
    public func withSaturation(_ value: Float) -> Self { updated(\.saturation, value) }
}

public typealias AscCdl = ASCCDL

public struct LUTStage: Sendable, Equatable, GradeBuilder {
    public var lut: LUT3D
    public var intensity: Float
    public var interpolation: LUTInterpolation

    public init(_ lut: LUT3D, intensity: Float = 1, interpolation: LUTInterpolation = .tetrahedral) {
        self.lut = lut
        self.intensity = intensity
        self.interpolation = interpolation
    }

    public var isIdentity: Bool { !intensity.isFinite || intensity <= gradeIdentityEpsilon }
    public func withIntensity(_ value: Float) -> Self { updated(\.intensity, value) }
    public func withInterpolation(_ value: LUTInterpolation) -> Self { updated(\.interpolation, value) }
}

public typealias LutStage = LUTStage

public struct FilmGrain: Sendable, Equatable, GradeBuilder {
    public var amount, size, roughness: Float
    public var seed: UInt32
    public var monochrome: Bool

    public init(amount: Float = 0, seed: UInt32 = 0, size: Float = 1, roughness: Float = 0.5,
                monochrome: Bool = true) {
        self.amount = amount
        self.size = size
        self.roughness = roughness
        self.seed = seed
        self.monochrome = monochrome
    }

    public static let identity = Self()
    public var isIdentity: Bool { !amount.isFinite || amount <= gradeIdentityEpsilon }

    public func withSize(_ value: Float) -> Self { updated(\.size, value) }
    public func withRoughness(_ value: Float) -> Self { updated(\.roughness, value) }
    public func withSeed(_ value: UInt32) -> Self { updated(\.seed, value) }
    public func withMonochrome(_ value: Bool) -> Self { updated(\.monochrome, value) }
}

public struct PreviewBlur: Sendable, Equatable {
    /// Gaussian sigma in pixels. Each axis uses up to 32 samples on each side.
    public var radius: Float

    public init(radius: Float = 0) { self.radius = radius }
    public static let identity = Self()
    public var isIdentity: Bool { !radius.isFinite || radius <= 1e-4 }

    internal var kernelParams: (sigma: Float, radius: Int) {
        let sigma = gradeClamped(radius, 0, MAX_BLUR_RADIUS, 0)
        return (sigma, Int(min(MAX_BLUR_RADIUS, max(1, (sigma * 2.5).rounded(.up)))))
    }
}

public enum WipeMode: Sendable, Equatable {
    case vertical, horizontal
    case diagonal(angleRad: Float)
    case blend, difference
}

public struct WipeComposite: Sendable, Equatable, GradeBuilder {
    public var mode: WipeMode
    public var position, feather, dividerWidth: Float
    public var dividerColor: SIMD4<Float>
    public var differenceGain: Float
    public var swapAB: Bool

    public init(mode: WipeMode = .vertical, position: Float = 0.5, feather: Float = 0,
                dividerWidth: Float = 0, dividerColor: SIMD4<Float> = [1, 1, 1, 0.85],
                differenceGain: Float = 1, swapAB: Bool = false) {
        self.mode = mode
        self.position = position
        self.feather = feather
        self.dividerWidth = dividerWidth
        self.dividerColor = dividerColor
        self.differenceGain = differenceGain
        self.swapAB = swapAB
    }

    public static func vertical(_ position: Float) -> Self { Self(position: position) }
    public static func horizontal(_ position: Float) -> Self { Self(mode: .horizontal, position: position) }
    public static func diagonal(_ position: Float, angleRad: Float) -> Self {
        Self(mode: .diagonal(angleRad: angleRad), position: position)
    }
    public static func blend(_ factor: Float) -> Self { Self(mode: .blend, position: factor) }
    public static func difference(_ gain: Float) -> Self { Self(mode: .difference, differenceGain: gain) }

    public func withDivider(width: Float, color: SIMD4<Float>) -> Self {
        updated(\.dividerWidth, width).updated(\.dividerColor, color)
    }
    public func withFeather(_ value: Float) -> Self { updated(\.feather, value) }
    public func withSwapAB(_ value: Bool) -> Self { updated(\.swapAB, value) }

    public var isIdentity: Bool {
        !swapAB && mode == .blend && (!position.isFinite || position <= gradeIdentityEpsilon)
    }
}

/// A grade_custom WGSL function. Compile-time defines select a shader
/// variant. The four vector parameters can change without recompilation.
public struct CustomPass: Sendable, Equatable, GradeBuilder {
    public var wgsl: String
    public var defines: [(String, String)] = []
    public var params: [SIMD4<Float>] = Array(repeating: .zero, count: 4) {
        didSet {
            if params.count > 4 { params.removeLast(params.count - 4) }
            if params.count < 4 { params += Array(repeating: .zero, count: 4 - params.count) }
        }
    }
    public var enabled = true
    public var usesSecondary = false

    public init(_ wgsl: String) { self.wgsl = wgsl }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.wgsl == rhs.wgsl && lhs.defines.elementsEqual(rhs.defines, by: ==) && lhs.params == rhs.params
            && lhs.enabled == rhs.enabled && lhs.usesSecondary == rhs.usesSecondary
    }

    public func withDefine(_ name: String, _ value: String) -> Self {
        var copy = self
        copy.defines.append((name, value))
        return copy
    }

    public func withParams(_ value: [SIMD4<Float>]) -> Self { updated(\.params, value) }
    public func withEnabled(_ value: Bool) -> Self { updated(\.enabled, value) }
    public func withUsesSecondary(_ value: Bool) -> Self { updated(\.usesSecondary, value) }
    public var isIdentity: Bool { !enabled }
    public var shaderHash: UInt64 {
        var hash = GradeHash()
        hash.append(wgsl)
        return hash.value
    }

    public var variantHash: UInt64 {
        var hash = GradeHash()
        let sorted = defines.sorted { a, b in
            if a.0.utf8.elementsEqual(b.0.utf8) { return a.1.utf8.lexicographicallyPrecedes(b.1.utf8) }
            return a.0.utf8.lexicographicallyPrecedes(b.0.utf8)
        }
        for (key, value) in sorted {
            hash.append(key)
            hash.append("=")
            hash.append(value)
            hash.append(";")
        }
        return hash.value
    }
}

public enum GradeStage: Sendable, Equatable {
    case primary(PrimaryGrade)
    case cdl(ASCCDL)
    case lut3D(LUTStage)
    case grain(FilmGrain)
    case blur(PreviewBlur)
    case wipe(WipeComposite)
    case custom(CustomPass)

    public var isIdentity: Bool {
        switch self {
        case .primary(let grade): grade.isIdentity
        case .cdl(let cdl): cdl.isIdentity
        case .lut3D(let stage): stage.isIdentity
        case .grain(let grain): grain.isIdentity
        case .blur(let blur): blur.isIdentity
        case .wipe(let wipe): wipe.isIdentity
        case .custom(let custom): custom.isIdentity
        }
    }

    public var usesSecondary: Bool {
        guard !isIdentity else { return false }
        switch self {
        case .wipe: return true
        case .custom(let custom): return custom.usesSecondary
        default: return false
        }
    }

    public var gpuPassCount: Int {
        if isIdentity { return 0 }
        if case .blur = self { return 2 }
        return 1
    }
}

public struct GradeChain: Sendable, Equatable, GradeBuilder {
    public var space: GradingSpace
    public var stages: [GradeStage]

    public init(space: GradingSpace = .linear, stages: [GradeStage] = []) {
        self.space = space
        self.stages = stages
    }

    public mutating func push(_ stage: GradeStage) { stages.append(stage) }
    public func withSpace(_ value: GradingSpace) -> Self { updated(\.space, value) }
    public func withStage(_ stage: GradeStage) -> Self {
        var copy = self
        copy.push(stage)
        return copy
    }
    public func withPrimary(_ value: PrimaryGrade) -> Self { withStage(.primary(value)) }
    public func withCDL(_ value: ASCCDL) -> Self { withStage(.cdl(value)) }
    public func withLUT(_ value: LUTStage) -> Self { withStage(.lut3D(value)) }
    public func withGrain(_ value: FilmGrain) -> Self { withStage(.grain(value)) }
    public func withBlur(_ value: PreviewBlur) -> Self { withStage(.blur(value)) }
    public func withWipe(_ value: WipeComposite) -> Self { withStage(.wipe(value)) }
    public func withCustom(_ value: CustomPass) -> Self { withStage(.custom(value)) }

    public var isIdentity: Bool { stages.allSatisfy(\.isIdentity) }
    public var activeStages: [GradeStage] { stages.filter { !$0.isIdentity } }
    public var totalGPUPasses: Int { stages.reduce(0) { $0 + $1.gpuPassCount } }
    public var usesSecondary: Bool { stages.contains(where: \.usesSecondary) }
}
