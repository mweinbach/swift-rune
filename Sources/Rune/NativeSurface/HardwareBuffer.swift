import Foundation
#if os(Android) && canImport(CRuneGL)
import CRuneGL
#endif

/// Field order and widths match the NDK AHardwareBuffer_Desc structure.
public struct AHardwareBufferDesc: Sendable, Equatable {
    public var width: UInt32
    public var height: UInt32
    public var layers: UInt32
    public var format: UInt32
    public var usage: UInt64
    public var stride: UInt32
    public var rfu0: UInt32
    public var rfu1: UInt64

    public static let rgba8: UInt32 = 1
    public static let rgbx8: UInt32 = 2
    public static let rgb8: UInt32 = 3
    public static let rgb565: UInt32 = 4
    public static let rgba16Float: UInt32 = 0x16
    public static let blob: UInt32 = 0x21
    public static let implementationDefined: UInt32 = 0x22
    public static let yuv420: UInt32 = 0x23
    public static let rgb10a2: UInt32 = 0x2b
    public static let p010: UInt32 = 0x36
    public static let gpuSampledImage: UInt64 = 1 << 8
    public static let gpuFramebuffer: UInt64 = 1 << 9
    public static let protectedContent: UInt64 = 1 << 14

    public init(width: UInt32, height: UInt32, layers: UInt32 = 1, format: UInt32,
                usage: UInt64 = Self.gpuSampledImage, stride: UInt32 = 0,
                rfu0: UInt32 = 0, rfu1: UInt64 = 0) {
        self.width = width
        self.height = height
        self.layers = layers
        self.format = format
        self.usage = usage
        self.stride = stride
        self.rfu0 = rfu0
        self.rfu1 = rfu1
    }

    public enum Layout: Sendable, Equatable {
        case rgba8, rgbx8, rgba16Float, rgb10a2, yuv420, p010, externalOpaque

        public var surfaceFormat: SurfacePixelFormat { self == .rgba16Float ? .rgba16Float : .bgra }

        public var defaultTransfer: SurfaceTransfer {
            switch self {
            case .rgba16Float: .linear
            case .yuv420, .p010, .externalOpaque: .bt709
            case .rgba8, .rgbx8, .rgb10a2: .srgb
            }
        }

        public var requiresExternalSampler: Bool {
            self == .yuv420 || self == .p010 || self == .externalOpaque
        }

        public var opaqueAlpha: Bool { self == .rgbx8 || requiresExternalSampler }
    }

    public func validatedLayout() throws -> Layout {
        try DisplayGeometry.validate((width, height))
        guard layers == 1, format != 0, format != Self.blob else {
            throw NativeSurfaceError.importFailed("AHardwareBuffer must describe one image layer")
        }
        guard usage & Self.gpuSampledImage != 0 else {
            throw NativeSurfaceError.importFailed("AHardwareBuffer requires GPU_SAMPLED_IMAGE usage")
        }
        guard usage & Self.protectedContent == 0 else {
            throw NativeSurfaceError.importFailed("protected AHardwareBuffer content cannot be imported")
        }
        switch format {
        case Self.rgba8: return .rgba8
        case Self.rgbx8: return .rgbx8
        case Self.rgba16Float: return .rgba16Float
        case Self.rgb10a2: return .rgb10a2
        case Self.yuv420: return .yuv420
        case Self.p010: return .p010
        default: return .externalOpaque
        }
    }
}

public struct HardwareBufferImportCapabilities: Sendable, Equatable {
    public let externalMemoryAHB: Bool
    public let externalSemaphoreFD: Bool
    public let samplerYCbCrConversion: Bool
    public let queueFamilyForeign: Bool
    public var canImport: Bool { externalMemoryAHB }
    public var canDirectSample: Bool { externalMemoryAHB }
    public var canImportExternalYCbCr: Bool { externalMemoryAHB && samplerYCbCrConversion }

    public init(externalMemoryAHB: Bool, externalSemaphoreFD: Bool, samplerYCbCrConversion: Bool,
                queueFamilyForeign: Bool = false) {
        self.externalMemoryAHB = externalMemoryAHB
        self.externalSemaphoreFD = externalSemaphoreFD
        self.samplerYCbCrConversion = samplerYCbCrConversion
        self.queueFamilyForeign = queueFamilyForeign
    }
}

#if os(Android) && canImport(CRuneGL)
/// Owns a reference to an NDK AHardwareBuffer. Multiple views can adjust
/// color metadata while sharing one producer release after GPU completion.
public struct HardwareBuffer: Sendable {
    private final class Owner: @unchecked Sendable {
        let raw: UnsafeMutableRawPointer
        let release = FrameReleaseSlot()
        init(_ raw: UnsafeMutableRawPointer) { self.raw = raw }

        deinit {
            // Drop the hardware allocation before the release slot fires.
            rune_gl_hardware_buffer_release(raw)
        }
    }

    private let owner: Owner
    public let desc: AHardwareBufferDesc
    public let layout: AHardwareBufferDesc.Layout
    public var size: (UInt32, UInt32) { (desc.width, desc.height) }
    public var ahbFormat: UInt32 { desc.format }
    public var format: SurfacePixelFormat { layout.surfaceFormat }
    public private(set) var color: SurfaceColorInfo
    public private(set) var fullRange = false
    public private(set) var hdrPeakNits: Float?
    public private(set) var producerFence: ProducerFence?
    public var hasProducerFence: Bool { producerFence != nil }

    private init(_ pointer: UnsafeMutableRawPointer?, takingOwnership: Bool) throws {
        var rawDesc = RuneHardwareBufferDesc()
        guard let pointer, rune_gl_hardware_buffer_ref(pointer, takingOwnership ? 1 : 0, &rawDesc) != 0 else {
            throw NativeSurfaceError.importFailed("null AHardwareBuffer or unavailable Android NDK API")
        }
        owner = Owner(pointer)
        desc = AHardwareBufferDesc(width: rawDesc.width, height: rawDesc.height, layers: rawDesc.layers,
                                   format: rawDesc.format, usage: rawDesc.usage, stride: rawDesc.stride,
                                   rfu0: rawDesc.rfu0, rfu1: rawDesc.rfu1)
        layout = try desc.validatedLayout()
        color = SurfaceColorInfo(transfer: layout.defaultTransfer)
    }

    /// The borrowed pointer must identify a live NDK AHardwareBuffer during
    /// this call. Rune retains its own reference before inspecting the image.
    public static func fromRaw(_ pointer: UnsafeMutableRawPointer?) throws -> Self {
        try Self(pointer, takingOwnership: false)
    }

    /// Transfer an existing NDK reference, including on validation failure.
    public static func fromRawOwned(_ pointer: UnsafeMutableRawPointer?) throws -> Self {
        try Self(pointer, takingOwnership: true)
    }

    public func withColor(_ value: SurfaceColorInfo) -> Self {
        var copy = self
        copy.color = value
        return copy
    }

    public func withFullRange(_ value: Bool) -> Self {
        var copy = self
        copy.fullRange = value
        return copy
    }

    public func withHDRPeakNits(_ value: Float) -> Self {
        var copy = self
        copy.hdrPeakNits = SurfaceHDR.sanitizePeakNits(value)
        return copy
    }

    public func withProducerFence(_ fence: ProducerFence) -> Self {
        var copy = self
        copy.producerFence = fence
        return copy
    }

    public func acquireFence(_ fd: Int32) -> Self { withProducerFence(.fromSyncFile(fd)) }

    public func onRelease(_ callback: @escaping @Sendable () throws -> Void) -> Self {
        attachRelease(FrameRelease { try? callback() })
        return self
    }

    internal func attachRelease(_ release: FrameRelease) { owner.release.attach(release) }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var capabilities: HardwareBufferImportCapabilities?

    public static func importCapabilities() -> HardwareBufferImportCapabilities? {
        lock.withLock { capabilities }
    }

    public static var isSupported: Bool { importCapabilities()?.canImport == true }

    internal static func noteDevice(_ renderer: OpaquePointer) {
        let bits = rune_gl_hardware_buffer_capabilities(renderer)
        let caps = HardwareBufferImportCapabilities(externalMemoryAHB: bits & 1 != 0,
                                                     externalSemaphoreFD: bits & 2 != 0,
                                                     samplerYCbCrConversion: bits & 4 != 0)
        lock.withLock { capabilities = caps }
    }

    internal func importTextures(_ renderer: OpaquePointer, cache: EGLImageCache, key: UInt64, token: UInt64, acquireFD: Int32) -> Bool {
        var source = RuneGLExternalImage()
        source.hardware_buffer = owner.raw
        source.hardware_format = ahbFormat
        source.matrix = color.matrix.rawValue
        source.full_range = fullRange ? 1 : 0
        source.fourcc = layout.opaqueAlpha ? Dmabuf.formatXRGB8888 : Dmabuf.formatARGB8888
        source.acquire_fd = acquireFD
        return cache.bind(renderer, key: key, token: token, size: size, format: format,
                          allocation: .init(raw: owner.raw, desc: desc), source: source)
    }
}

public extension NativeSurface {
    func pushHardwareBuffer(_ buffer: HardwareBuffer, frameId: UInt64) throws {
        try pushHardwareBufferOriented(buffer, orient: .up, frameId: frameId)
    }

    func pushHardwareBufferOriented(_ buffer: HardwareBuffer, orient: Orient, frameId: UInt64) throws {
        try pushGPUFrameOriented(.fromHardwareBuffer(buffer), orient: orient, frameId: frameId)
    }
}
#endif
