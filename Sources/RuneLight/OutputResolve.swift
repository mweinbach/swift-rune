import Foundation
#if canImport(Metal)
import Metal
#endif

/// Output transfer behavior. An sRGB color attachment performs its own encode.
public enum LightOutputFormat: Sendable, Equatable, CaseIterable {
    case rgba8Unorm, bgra8Unorm, rgba8UnormSRGB, bgra8UnormSRGB, rgba16Float, rgba32Float

    public var isFloat: Bool { self == .rgba16Float || self == .rgba32Float }
    public var isSRGB: Bool { self == .rgba8UnormSRGB || self == .bgra8UnormSRGB }

    #if canImport(Metal)
    public init(_ format: MTLPixelFormat) {
        switch format {
        case .rgba16Float: self = .rgba16Float
        case .rgba32Float: self = .rgba32Float
        case .rgba8Unorm_srgb: self = .rgba8UnormSRGB
        case .bgra8Unorm_srgb: self = .bgra8UnormSRGB
        case .bgra8Unorm: self = .bgra8Unorm
        default: self = .rgba8Unorm
        }
    }
    #endif
}

/// The shoulder starts at 80% of the peak and approaches that peak smoothly.
/// Linear leaves exposed radiance unchanged for a later HDR composition pass.
public enum ResolveMode: Sendable, Equatable {
    case sdr
    case headroom(Float)
    case linear

    public func sanitized() -> Self {
        if case .headroom(let h) = self, !h.isFinite || h <= 1 { return .sdr }
        return self
    }

    public func effective(for format: LightOutputFormat) -> Self {
        format.isFloat ? sanitized() : .sdr
    }
}

public enum OutputAlpha: Sendable, Equatable {
    case opaque
    /// Base and text must both be premultiplied. Atmospheric light is additive
    /// and may contribute RGB at a pixel with zero alpha.
    case premultiplied
}

public struct OutputResolve: Sendable, Equatable {
    public var mode: ResolveMode
    public var alpha: OutputAlpha

    public init(mode: ResolveMode = .sdr, alpha: OutputAlpha = .opaque) {
        self.mode = mode
        self.alpha = alpha
    }

    public static let sdrOpaque = Self()
    public static let linearOpaque = Self(mode: .linear)
    public static let linearPremultiplied = Self(mode: .linear, alpha: .premultiplied)

    public static func sdr() -> Self { .sdrOpaque }
    public static func linear() -> Self { .linearOpaque }
    public static func headroom(_ h: Float) -> Self { Self(mode: .headroom(h)).sanitized() }
    public func withAlpha(_ alpha: OutputAlpha) -> Self { Self(mode: mode, alpha: alpha) }

    public func sanitized() -> Self { Self(mode: mode.sanitized(), alpha: alpha) }
    public func effective(for format: LightOutputFormat) -> Self {
        Self(mode: mode.effective(for: format), alpha: alpha)
    }
}

struct PackedResolve: Equatable, Sendable {
    static let encodeSRGB: UInt32 = 1 << 2
    static let linear: UInt32 = 1 << 5
    static let premultiplied: UInt32 = 1 << 6

    var flags: UInt32
    var headroom: Float
}

func packFrameResolve(format: LightOutputFormat, resolve: OutputResolve) -> PackedResolve {
    let effective = resolve.effective(for: format)
    var flags = format.isFloat || format.isSRGB ? 0 : PackedResolve.encodeSRGB
    if effective.alpha == .premultiplied { flags |= PackedResolve.premultiplied }
    switch effective.mode {
    case .sdr: return PackedResolve(flags: flags, headroom: 1)
    case .linear: return PackedResolve(flags: flags | PackedResolve.linear, headroom: 1)
    case .headroom(let h): return PackedResolve(flags: flags, headroom: h)
    }
}

public extension RuneLightCPU {
    /// Reference for the floating-point output stage, before any hardware
    /// transfer function or SDR quantization.
    static func resolveChannel(_ x: Float, mode: ResolveMode) -> Float {
        let h: Float
        switch mode.sanitized() {
        case .sdr: h = 1
        case .headroom(let value): h = value
        case .linear: return x
        }
        let k = 0.8 * h, r = max(h - k, 1e-6)
        return min(x, k) + r * (1 - expf(-max(x - k, 0) / r))
    }
}
