import Foundation
#if canImport(Metal)
import Metal
#endif

/// Storage-mode policy for sampled textures on Rune's Metal renderer
/// (`crates/rune-gpu/src/shared_texture.rs`, `8da223116`).
///
/// Physical Apple Silicon GPUs share unified memory with the CPU, so sampled textures without
/// GPU-write or copy-source usages may allocate as `MTLStorageMode.shared` and update in place via
/// `replace(region:)`. Intel/AMD GPUs (`!supportsFamily(.apple1)`) and Apple Virtualization
/// paravirtual GPUs (`Apple Paravirtual device`, which advertise `Apple1`...`Apple5` over a
/// guest-to-host command proxy rather than direct unified memory) must not: shared glyph atlases
/// drop texels there. Upstream keeps those `Private` with staged blits; the Swift renderer uploads
/// with `replace(region:)`, so on macOS it keeps them `managed` (a driver-synchronized private GPU
/// copy) instead.
public enum MetalSharedTexturePolicy {
    /// Texture usages relevant to the storage decision (`wgpu::TextureUsages` subset).
    public struct Usage: OptionSet, Sendable, Hashable {
        public let rawValue: UInt32
        public init(rawValue: UInt32) { self.rawValue = rawValue }
        public static let copySrc = Usage(rawValue: 1 << 0)
        public static let copyDst = Usage(rawValue: 1 << 1)
        public static let textureBinding = Usage(rawValue: 1 << 2)
        public static let storageBinding = Usage(rawValue: 1 << 3)
        public static let renderAttachment = Usage(rawValue: 1 << 4)
    }

    /// Format facts the policy needs (`TextureFormat::is_depth_stencil_format`,
    /// `block_copy_size`, `block_dimensions`).
    public struct Format: Sendable, Hashable {
        public var isDepthStencil: Bool
        public var hasBlockCopySize: Bool
        public var isSingleTexelBlock: Bool
        public init(isDepthStencil: Bool = false, hasBlockCopySize: Bool = true, isSingleTexelBlock: Bool = true) {
            self.isDepthStencil = isDepthStencil
            self.hasBlockCopySize = hasBlockCopySize
            self.isSingleTexelBlock = isSingleTexelBlock
        }
        public static let color = Format()
        public static let depthStencil = Format(isDepthStencil: true, hasBlockCopySize: false)
    }

    /// Whether `name` identifies an Apple paravirtualized Metal GPU (`Apple Paravirtual device`,
    /// `Apple Paravirtual device GPU`, ...), matched ASCII case-insensitively (`is_paravirtual_device`).
    public static func isParavirtualDevice(_ name: String) -> Bool {
        let needle = Array("paravirtual".utf8)
        let hay = Array(name.utf8)
        guard hay.count >= needle.count else { return false }
        func lower(_ b: UInt8) -> UInt8 { (b >= 65 && b <= 90) ? b + 32 : b }
        for start in 0...(hay.count - needle.count) {
            var hit = true
            for j in 0..<needle.count where lower(hay[start + j]) != needle[j] {
                hit = false
                break
            }
            if hit { return true }
        }
        return false
    }

    /// Whether a Metal device reporting `appleFamily` (`supportsFamily(.apple1)`) and `name`
    /// should allocate sampled textures as shared (`device_supports_shared_textures`).
    public static func deviceSupportsSharedTextures(appleFamily: Bool, name: String) -> Bool {
        appleFamily && !isParavirtualDevice(name)
    }

    /// Whether a texture with `usage`, `format`, and `sampleCount` should use shared storage on a
    /// device where `deviceSupportsSharedTextures` returned `deviceSupports` (`use_shared_texture`).
    public static func useSharedTexture(deviceSupports: Bool, usage: Usage, format: Format = .color, sampleCount: Int = 1) -> Bool {
        deviceSupports
            && sampleCount == 1
            && !format.isDepthStencil
            && format.hasBlockCopySize
            && format.isSingleTexelBlock
            && !usage.isDisjoint(with: [.copyDst, .textureBinding])
            && usage.isDisjoint(with: [.renderAttachment, .storageBinding, .copySrc])
    }

    #if canImport(Metal)
    private static let overrideLock = NSLock()
    nonisolated(unsafe) private static var overrides: [UInt64: Bool] = [:]

    /// Whether sampled textures on `device` use shared storage: Apple-family GPUs that are not
    /// paravirtual (`Shared::shared_textures`). Tests may override per device with
    /// `setSharedTextures(_:for:)` to exercise both paths on any Mac.
    public static func sharedTextures(on device: MTLDevice) -> Bool {
        if let forced = overrideLock.withLock({ overrides[device.registryID] }) { return forced }
        return deviceSupportsSharedTextures(appleFamily: device.supportsFamily(.apple1), name: device.name)
    }

    /// Overrides `sharedTextures(on:)` for `device` (`Shared::set_shared_textures`, tests only);
    /// `nil` restores the device policy.
    public static func setSharedTextures(_ on: Bool?, for device: MTLDevice) {
        overrideLock.withLock { overrides[device.registryID] = on }
    }

    /// CPU-writable storage for a sampled texture Rune fills with `replace(region:)`: shared on
    /// devices that support shared textures, otherwise managed on macOS (the paravirtual / discrete
    /// mitigation) and shared elsewhere (iOS-family devices always have unified memory).
    public static func cpuWritableSampledStorage(on device: MTLDevice) -> MTLStorageMode {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return sharedTextures(on: device) ? .shared : .managed
        #else
        return .shared
        #endif
    }
    #endif
}
