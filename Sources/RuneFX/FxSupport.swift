import Foundation
import Rune
#if canImport(Metal)
import Metal
#endif

// MARK: - Device Support (`crates/rune-fx/src/support.rs`)

/// Storage buffers the fragment stage binds (instances and per-layer tables).
public let fxFragmentStorageBuffers: UInt32 = 2

/// Bounded per-frame uniform pool for backdrop blur crossfade weights: slot `0` holds constant
/// `1.0` permanently, and slots `1..<fxBlurSlots` hold up to 255 distinct fractional weights
/// (64 KiB total at 256 B dynamic uniform alignment).
public let fxBlurSlots: Int = 256

/// Why a device can't run rune-fx (`rune_fx::FxUnsupported`).
public enum FxUnsupported: Error, Sendable, Equatable, Hashable, CustomStringConvertible {
    /// The adapter can't read storage buffers in vertex shaders (`DownlevelFlags::VERTEX_STORAGE`),
    /// as on WebGL2.
    case vertexStorage
    /// The adapter can't read storage buffers in fragment shaders (`DownlevelFlags::FRAGMENT_STORAGE`).
    case fragmentStorage
    /// The device allows fewer storage buffers per shader stage than rune-fx binds.
    case storageBuffers(needed: UInt32, allowed: UInt32)

    public var description: String {
        switch self {
        case .vertexStorage:
            return "rune-fx needs storage buffers in vertex shaders (DownlevelFlags::VERTEX_STORAGE), which this adapter (e.g. WebGL2) lacks"
        case .fragmentStorage:
            return "rune-fx needs storage buffers in fragment shaders (DownlevelFlags::FRAGMENT_STORAGE), which this adapter lacks"
        case .storageBuffers(let needed, let allowed):
            return "rune-fx binds \(needed) storage buffers per shader stage, but the device allows \(allowed) (max_storage_buffers_per_shader_stage)"
        }
    }
}

/// Adapter downlevel capability flags corresponding to `wgpu::DownlevelFlags`.
public struct FxDownlevelFlags: OptionSet, Sendable, Equatable, Hashable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public static let vertexStorage = FxDownlevelFlags(rawValue: 1 << 0)
    public static let fragmentStorage = FxDownlevelFlags(rawValue: 1 << 1)
    public static let nonPowerOfTwoMipmappedTextures = FxDownlevelFlags(rawValue: 1 << 2)
    public static let comparisonSamplers = FxDownlevelFlags(rawValue: 1 << 3)
    public static let shaderF16InF32 = FxDownlevelFlags(rawValue: 1 << 4)
    public static let msl2_1 = FxDownlevelFlags(rawValue: 1 << 5)
    public static let computeShaders = FxDownlevelFlags(rawValue: 1 << 6)

    public static let all: FxDownlevelFlags = [
        .vertexStorage,
        .fragmentStorage,
        .nonPowerOfTwoMipmappedTextures,
        .comparisonSamplers,
        .shaderF16InF32,
        .msl2_1,
        .computeShaders,
    ]

    /// Matches `wgpu-hal`'s GLES 3.0 / WebGL2 adapter flags: no storage buffers in any stage.
    public static let webgl2: FxDownlevelFlags = [
        .nonPowerOfTwoMipmappedTextures,
        .comparisonSamplers,
        .shaderF16InF32,
        .msl2_1,
    ]
}

/// Adapter downlevel capabilities corresponding to `wgpu::DownlevelCapabilities`.
public struct FxDownlevelCapabilities: Sendable, Equatable, Hashable {
    public var flags: FxDownlevelFlags

    public init(flags: FxDownlevelFlags = .all) {
        self.flags = flags
    }

    public static let `default` = FxDownlevelCapabilities(flags: .all)
    public static let webgl2 = FxDownlevelCapabilities(flags: .webgl2)
}

/// Device limits checked by `fxSupport` corresponding to `wgpu::Limits`.
public struct FxDeviceLimits: Sendable, Equatable, Hashable {
    public var maxStorageBuffersPerShaderStage: UInt32

    public init(maxStorageBuffersPerShaderStage: UInt32 = 8) {
        self.maxStorageBuffersPerShaderStage = maxStorageBuffersPerShaderStage
    }

    public static let `default` = FxDeviceLimits(maxStorageBuffersPerShaderStage: 8)
    public static let downlevelDefaults = FxDeviceLimits(maxStorageBuffersPerShaderStage: 4)
    public static let downlevelWebGL2Defaults = FxDeviceLimits(maxStorageBuffersPerShaderStage: 0)
}

/// Checks an adapter's downlevel capabilities and a device's limits against what rune-fx binds.
/// `FxRenderer.supported` calls this with a live adapter/device or explicit capabilities and limits.
public func fxSupport(
    downlevel: FxDownlevelCapabilities,
    limits: FxDeviceLimits
) -> Result<Void, FxUnsupported> {
    if !downlevel.flags.contains(.vertexStorage) {
        return .failure(.vertexStorage)
    }
    if !downlevel.flags.contains(.fragmentStorage) {
        return .failure(.fragmentStorage)
    }
    let allowed = limits.maxStorageBuffersPerShaderStage
    if allowed < fxFragmentStorageBuffers {
        return .failure(.storageBuffers(needed: fxFragmentStorageBuffers, allowed: allowed))
    }
    return .success(())
}

/// Checks a Rune `DisplayGpuAdapter` backend against rune-fx storage-buffer requirements.
public func fxSupport(adapter: DisplayGpuAdapter) -> Result<Void, FxUnsupported> {
    switch adapter.backend {
    case .webGL2:
        return fxSupport(downlevel: .webgl2, limits: .downlevelWebGL2Defaults)
    case .metal, .openGL, .openGLES:
        return fxSupport(downlevel: .default, limits: .default)
    }
}

// MARK: - Blur Weight Slot Pool & Lazy Pyramid Attachment Clear

/// Resolve the dynamic uniform slot for a blur pyramid's crossfade weight `frac`.
/// Slot `0` permanently holds `1.0`; slots `1..<fxBlurSlots` hold distinct fractional weights
/// for the current frame. Returns `(slot, needsUpload)`, or `nil` once the bounded pool is full.
public func allocBlurWeight(_ weights: inout [UInt32], frac: Float) -> (slot: Int, needsUpload: Bool)? {
    let bits: UInt32 = (frac == 0.0) ? Float(0.0).bitPattern : frac.bitPattern
    if bits == Float(1.0).bitPattern {
        return (0, false)
    }
    if let at = weights.firstIndex(of: bits) {
        return (at + 1, false)
    }
    let slot = weights.count + 1
    if slot >= fxBlurSlots {
        return nil
    }
    weights.append(bits)
    return (slot, true)
}

/// Portable load action returned by `blurLoad` (maps to `MTLLoadAction` on Apple Metal).
public enum FxBlurLoadOp: Sendable, Equatable, Hashable {
    case clear
    case load

    #if canImport(Metal)
    public var mtlLoadAction: MTLLoadAction {
        switch self {
        case .clear: return .clear
        case .load: return .load
        }
    }
    #endif
}

/// The load op for blur pyramid attachment `attachment` (bits `0..` down mips, `16..` up mips):
/// cleared at its first pass of a frame so a tiled GPU never reads back a stale level, and
/// loaded after so a frame that blurs several layers before drawing them keeps the regions
/// earlier ones wrote.
public func blurLoad(_ cleared: inout UInt32, attachment: UInt32) -> FxBlurLoadOp {
    guard attachment < 32 else { return .clear }
    let bit = UInt32(1) << attachment
    if cleared & bit != 0 {
        return .load
    }
    cleared |= bit
    return .clear
}

// MARK: - Upload Staging Telemetry (`rune_staging::Stats` parity)

/// Upload telemetry counters exposed by `FxRenderer.uploadStats`.
public struct FxUploadStats: Sendable, Equatable, Hashable {
    public var chunks: UInt64
    public var writes: UInt64
    public var bytes: UInt64
    public var flushes: UInt64
    public var submits: UInt64
    public var direct: UInt64

    public init(
        chunks: UInt64 = 0,
        writes: UInt64 = 0,
        bytes: UInt64 = 0,
        flushes: UInt64 = 0,
        submits: UInt64 = 0,
        direct: UInt64 = 0
    ) {
        self.chunks = chunks
        self.writes = writes
        self.bytes = bytes
        self.flushes = flushes
        self.submits = submits
        self.direct = direct
    }
}
