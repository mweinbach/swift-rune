import Foundation

#if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
import CoreVideo
import IOSurface
@preconcurrency import Metal
import ObjectiveC

/// Retained CoreVideo pixel buffer wrapper with Sendable semantics (`macos::PixelBuffer`).
public final class CoreVideoPixelBuffer: @unchecked Sendable {
    public let cvBuffer: CVPixelBuffer

    private let colorOverride: SurfaceColorInfo?
    private let peakOverride: Float?
    private var release: FrameRelease?
    public let producerFence: ProducerFence?
    public var hasProducerFence: Bool { producerFence != nil }

    private init(_ cvBuffer: CVPixelBuffer, color: SurfaceColorInfo? = nil, peak: Float? = nil,
                 fence: ProducerFence? = nil, release: FrameRelease? = nil) {
        self.cvBuffer = cvBuffer
        colorOverride = color
        peakOverride = peak
        producerFence = fence
        self.release = release
    }

    /// Override metadata for this view without mutating the producer's attachments.
    public func withColor(_ color: SurfaceColorInfo) -> CoreVideoPixelBuffer {
        CoreVideoPixelBuffer(cvBuffer, color: color, peak: peakOverride, fence: producerFence, release: release)
    }

    public func withHDRPeakNits(_ value: Float) -> CoreVideoPixelBuffer {
        CoreVideoPixelBuffer(cvBuffer, color: colorOverride, peak: SurfaceHDR.sanitizePeakNits(value), fence: producerFence, release: release)
    }

    public func withProducerFence(_ fence: ProducerFence) -> CoreVideoPixelBuffer {
        CoreVideoPixelBuffer(cvBuffer, color: colorOverride, peak: peakOverride, fence: fence, release: release)
    }

    public func readyAfter(_ event: MTLSharedEvent, value: UInt64) -> CoreVideoPixelBuffer {
        withProducerFence(.fromMetalSharedEvent(event, value: value))
    }

    public var hasRelease: Bool { release != nil }

    internal consuming func attaching(_ release: FrameRelease) -> CoreVideoPixelBuffer {
        var source = consume self
        if isKnownUniquelyReferenced(&source) { FrameRelease.disarmIfUnique(&source.release) }
        return CoreVideoPixelBuffer(source.cvBuffer, color: source.colorOverride, peak: source.peakOverride,
                                    fence: source.producerFence, release: release)
    }

    /// Each returned publication has its own recycle hook. Keeping an
    /// unarmed producer view alive does not delay recycling a submitted view.
    public consuming func onRelease(_ action: @escaping @Sendable () throws -> Void) -> CoreVideoPixelBuffer {
        attaching(FrameRelease { try? action() })
    }

    fileprivate func retainRelease(on texture: MTLTexture) {
        if let release { MetalPlaneLease.attach(release, to: texture) }
    }

    /// A zero-copy import requires IOSurface storage. An explicit color
    /// description overrides the producer's attachments without editing them.
    public convenience init(validating buffer: CVPixelBuffer, color: SurfaceColorInfo? = nil) throws {
        guard CVPixelBufferGetIOSurface(buffer) != nil else {
            throw NativeSurfaceError.importFailed("CVPixelBuffer must be IOSurface-backed for zero-copy import")
        }
        self.init(buffer, color: color)
        _ = try info()
    }

    public func info() throws -> (size: (UInt32, UInt32), format: SurfacePixelFormat, color: SurfaceColorInfo) {
        let dimensions = size
        try DisplayGeometry.validate(dimensions)
        let format = try surfaceFormat()
        _ = try format.planeByteSizes(width: dimensions.0, height: dimensions.1)
        guard CVPixelBufferGetPlaneCount(cvBuffer) == (format.isBiplanar ? 2 : 0) else {
            throw NativeSurfaceError.importFailed("inconsistent CoreVideo plane count")
        }
        return (dimensions, format, try validatedColorInfo())
    }

    public var hdrPeakNits: Float? {
        if let peakOverride { return peakOverride }
        if let bytes = CVBufferCopyAttachment(cvBuffer, kCVImageBufferContentLightLevelInfoKey, nil) as? Data,
           bytes.count == 4, let value = SurfaceHDR.parseContentLightLevelInfo(Array(bytes)) { return value }
        if let bytes = CVBufferCopyAttachment(cvBuffer, kCVImageBufferMasteringDisplayColorVolumeKey, nil) as? Data,
           bytes.count == 24 { return SurfaceHDR.parseMasteringDisplayMaxNits(Array(bytes)) }
        return nil
    }

    /// Wraps an already-retained or newly passed `CVPixelBuffer` (`CVPixelBuffer` is CFRetained in Swift ARC).
    public static func fromRaw(_ buffer: CVPixelBuffer) -> CoreVideoPixelBuffer {
        CoreVideoPixelBuffer(buffer)
    }

    /// The pointer must be a live borrowed CVPixelBufferRef.
    public static func fromRaw(_ raw: UnsafeMutableRawPointer?) throws -> CoreVideoPixelBuffer {
        guard let raw else { throw NativeSurfaceError.importFailed("null CVPixelBuffer") }
        let buffer = CoreVideoPixelBuffer(Unmanaged<CVPixelBuffer>.fromOpaque(raw).takeUnretainedValue())
        _ = try buffer.info()
        return buffer
    }

    /// The pointer must be a live borrowed IOSurfaceRef.
    public static func fromIOSurface(_ raw: UnsafeMutableRawPointer?,
                                     color: SurfaceColorInfo) throws -> CoreVideoPixelBuffer {
        guard let raw else { throw NativeSurfaceError.importFailed("null IOSurface") }
        let surface = Unmanaged<IOSurfaceRef>.fromOpaque(raw).takeUnretainedValue()
        return try fromIOSurface(surface, color: color)
    }

    /// Creates a `CVPixelBuffer` backed by an `IOSurface` without copying pixel data.
    public static func fromIOSurface(_ ioSurface: IOSurfaceRef, color: SurfaceColorInfo) throws -> CoreVideoPixelBuffer {
        // The wrapper is newly created and owned by Rune. Keep its public
        // CoreVideo attachments consistent with the metadata on the import.
        let buffer = try fromIOSurface(ioSurface)
        buffer.setColor(matrix: color.matrix, transfer: color.transfer, gamut: color.gamut)
        _ = try buffer.info()
        return buffer
    }

    public static func fromIOSurface(_ ioSurface: IOSurfaceRef) throws -> CoreVideoPixelBuffer {
        var unmanaged: Unmanaged<CVPixelBuffer>?
        let attrs: [CFString: Any] = [
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        let status = CVPixelBufferCreateWithIOSurface(
            kCFAllocatorDefault,
            ioSurface,
            attrs as CFDictionary,
            &unmanaged
        )
        guard status == kCVReturnSuccess, let pb = unmanaged?.takeRetainedValue() else {
            throw NativeSurfaceError.importFailed("CVPixelBufferCreateWithIOSurface failed: \(status)")
        }
        return CoreVideoPixelBuffer(pb)
    }

    /// Creates an IOSurface-backed `CVPixelBuffer` from CPU `ByteFrame` (used by headless/unit tests).
    public static func fromBytes(_ frame: ByteFrame) throws -> CoreVideoPixelBuffer {
        guard frame.width <= MAX_FRAME_DIMENSION && frame.height <= MAX_FRAME_DIMENSION else {
            throw NativeSurfaceError.dimensionsOutOfRange(width: frame.width, height: frame.height)
        }
        let osFmt: OSType
        switch frame.format {
        case .bgra, .rgba:
            osFmt = kCVPixelFormatType_32BGRA
        case .nv12Video:
            osFmt = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        case .nv12Full:
            osFmt = kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        case .rgba16Float:
            osFmt = kCVPixelFormatType_64RGBAHalf
        case .p010Video:
            osFmt = kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
        case .p010Full:
            osFmt = kCVPixelFormatType_420YpCbCr10BiPlanarFullRange
        }
        let attrs: [CFString: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            kCVPixelBufferMetalCompatibilityKey: true
        ]
        var pbOut: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            Int(frame.width),
            Int(frame.height),
            osFmt,
            attrs as CFDictionary,
            &pbOut
        )
        guard status == kCVReturnSuccess, let pb = pbOut else {
            throw NativeSurfaceError.importFailed("CVPixelBufferCreate failed: \(status)")
        }
        guard CVPixelBufferLockBaseAddress(pb, []) == kCVReturnSuccess else {
            throw NativeSurfaceError.importFailed("CVPixelBuffer base address could not be locked")
        }
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }

        let planar = frame.format.isBiplanar
        guard CVPixelBufferGetPlaneCount(pb) == (planar ? 2 : 0) else {
            throw NativeSurfaceError.importFailed("unexpected CoreVideo plane layout")
        }
        let rowBytes = Int(frame.width) * frame.format.rowBytesPerPixel
        for (plane, bytes) in frame.planes.enumerated() {
            let base = planar ? CVPixelBufferGetBaseAddressOfPlane(pb, plane) : CVPixelBufferGetBaseAddress(pb)
            let stride = planar ? CVPixelBufferGetBytesPerRowOfPlane(pb, plane) : CVPixelBufferGetBytesPerRow(pb)
            let rows = planar ? CVPixelBufferGetHeightOfPlane(pb, plane) : CVPixelBufferGetHeight(pb)
            let height = Int(frame.height) / (plane == 0 ? 1 : 2)
            guard let base, stride >= rowBytes, rows >= height else {
                throw NativeSurfaceError.importFailed("undersized CoreVideo destination plane")
            }
            bytes.withUnsafeBytes { (src: UnsafeRawBufferPointer) in
                for row in 0..<height {
                    let dst = base.advanced(by: row * stride)
                    let source = src.baseAddress!.advanced(by: row * rowBytes)
                    if frame.format == .rgba {
                        // CoreVideo's IOSurface-backed 8-bit packed format is BGRA.
                        let target = dst.assumingMemoryBound(to: UInt8.self)
                        let input = source.assumingMemoryBound(to: UInt8.self)
                        for x in 0..<Int(frame.width) {
                            let i = x * 4
                            target[i] = input[i + 2]
                            target[i + 1] = input[i + 1]
                            target[i + 2] = input[i]
                            target[i + 3] = input[i + 3]
                        }
                    } else {
                        dst.copyMemory(from: source, byteCount: rowBytes)
                    }
                }
            }
        }

        let out = CoreVideoPixelBuffer(pb)
        out.setColor(matrix: frame.color.matrix, transfer: frame.color.transfer, gamut: frame.color.gamut)
        return out
    }

    public var size: (UInt32, UInt32) {
        (UInt32(CVPixelBufferGetWidth(cvBuffer)), UInt32(CVPixelBufferGetHeight(cvBuffer)))
    }

    /// Attach the matrix, transfer curve and color primaries to a buffer owned by the caller.
    public func setColor(matrix: SurfaceMatrix, transfer: SurfaceTransfer, gamut: ColorGamut = .srgb) {
        let matrixVal: CFString = switch matrix {
        case .bt601: kCVImageBufferYCbCrMatrix_ITU_R_601_4
        case .bt709: kCVImageBufferYCbCrMatrix_ITU_R_709_2
        case .bt2020: kCVImageBufferYCbCrMatrix_ITU_R_2020
        }
        let transferVal: CFString = switch transfer {
        case .srgb: kCVImageBufferTransferFunction_sRGB
        case .bt709: kCVImageBufferTransferFunction_ITU_R_709_2
        case .linear: kCVImageBufferTransferFunction_Linear
        case .pq: kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ
        case .hlg: kCVImageBufferTransferFunction_ITU_R_2100_HLG
        }
        let primaries: CFString = switch gamut {
        case .srgb: kCVImageBufferColorPrimaries_ITU_R_709_2
        case .displayP3: kCVImageBufferColorPrimaries_P3_D65
        case .bt2020: kCVImageBufferColorPrimaries_ITU_R_2020
        }
        CVBufferSetAttachment(cvBuffer, kCVImageBufferYCbCrMatrixKey, matrixVal, .shouldPropagate)
        CVBufferSetAttachment(cvBuffer, kCVImageBufferTransferFunctionKey, transferVal, .shouldPropagate)
        CVBufferSetAttachment(cvBuffer, kCVImageBufferColorPrimariesKey, primaries, .shouldPropagate)
    }

    public func surfaceFormat() throws -> SurfacePixelFormat {
        let pf = CVPixelBufferGetPixelFormatType(cvBuffer)
        switch pf {
        case kCVPixelFormatType_32BGRA:
            return .bgra
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return .nv12Video
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return .nv12Full
        case kCVPixelFormatType_64RGBAHalf:
            return .rgba16Float
        case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange:
            return .p010Video
        case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange:
            return .p010Full
        default:
            throw NativeSurfaceError.importFailed("unsupported CVPixelFormatType \(pf)")
        }
    }

    /// Parses a CoreVideo `kCVImageBufferYCbCrMatrixKey` attachment string into `SurfaceMatrix`.
    /// Accepts `"YCbCrMatrix#5"` (BT.470BG / BT.601-7 625) and `"YCbCrMatrix#6"` (SMPTE 170M /
    /// BT.601-7 525) in addition to `kCVImageBufferYCbCrMatrix_ITU_R_601_4` as BT.601 (`#1517`).
    public static func parseYCbCrMatrixAttachment(_ value: String?, width: Int, height: Int) -> SurfaceMatrix {
        if let value, let matrix = matrixAttachment(value) { return matrix }
        return height <= 576 ? .bt601 : .bt709
    }

    private static func name(_ value: CFString) -> String { value as String }

    private static func matrixAttachment(_ value: String) -> SurfaceMatrix? {
        switch value {
        case Self.name(kCVImageBufferYCbCrMatrix_ITU_R_601_4), "YCbCrMatrix#5", "YCbCrMatrix#6": .bt601
        case Self.name(kCVImageBufferYCbCrMatrix_ITU_R_709_2): .bt709
        case Self.name(kCVImageBufferYCbCrMatrix_ITU_R_2020), "YCbCrMatrix#9": .bt2020
        default: nil
        }
    }

    private func attachment(_ key: CFString) throws -> String? {
        guard let value = CVBufferCopyAttachment(cvBuffer, key, nil) else { return nil }
        guard let name = value as? String else {
            throw NativeSurfaceError.importFailed("CoreVideo color attachment is not a string")
        }
        return name
    }

    /// Validate producer metadata before publication. Untagged SD material uses
    /// BT.601 and an untagged half-float texture contains linear components.
    public func validatedColorInfo() throws -> SurfaceColorInfo {
        if let colorOverride { return colorOverride }
        let matrix: SurfaceMatrix
        if let tag = try attachment(kCVImageBufferYCbCrMatrixKey) {
            guard let known = Self.matrixAttachment(tag) else {
                throw NativeSurfaceError.importFailed("unsupported CoreVideo YCbCr matrix")
            }
            matrix = known
        } else {
            matrix = CVPixelBufferGetHeight(cvBuffer) <= 576 ? .bt601 : .bt709
        }
        let transfer: SurfaceTransfer
        if let tag = try attachment(kCVImageBufferTransferFunctionKey) {
            switch tag {
            case Self.name(kCVImageBufferTransferFunction_sRGB): transfer = .srgb
            case Self.name(kCVImageBufferTransferFunction_Linear): transfer = .linear
            case Self.name(kCVImageBufferTransferFunction_ITU_R_709_2),
                 Self.name(kCVImageBufferTransferFunction_ITU_R_2020): transfer = .bt709
            case Self.name(kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ), "TransferFunction#16": transfer = .pq
            case Self.name(kCVImageBufferTransferFunction_ITU_R_2100_HLG), "TransferFunction#18": transfer = .hlg
            default: throw NativeSurfaceError.importFailed("unsupported CoreVideo transfer function")
            }
        } else {
            switch try surfaceFormat() {
            case .bgra, .rgba: transfer = .srgb
            case .rgba16Float: transfer = .linear
            case .nv12Video, .nv12Full, .p010Video, .p010Full: transfer = .bt709
            }
        }
        let gamut: ColorGamut
        if let tag = try attachment(kCVImageBufferColorPrimariesKey) {
            switch tag {
            case Self.name(kCVImageBufferColorPrimaries_P3_D65): gamut = .displayP3
            case Self.name(kCVImageBufferColorPrimaries_ITU_R_2020): gamut = .bt2020
            case Self.name(kCVImageBufferColorPrimaries_ITU_R_709_2), Self.name(kCVImageBufferColorPrimaries_SMPTE_C),
                 Self.name(kCVImageBufferColorPrimaries_EBU_3213): gamut = .srgb
            default: throw NativeSurfaceError.importFailed("unsupported CoreVideo color primaries")
            }
        } else {
            gamut = .srgb
        }
        return SurfaceColorInfo(matrix: matrix, transfer: transfer, gamut: gamut)
    }

    /// Convenience probe for clients that accept unrecognized color metadata.
    public func colorInfo() -> SurfaceColorInfo { (try? validatedColorInfo()) ?? .bt709 }

}

/// Metal retains resources for a normal command buffer even when a caller
/// submits an external pass directly. Attach the release guard alone to each
/// plane, never the cache or the CVMetalTexture that owns this Metal object.
private final class MetalPlaneLease {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var key: UInt8 = 0
    private var guards: [FrameRelease] = []

    static func attach(_ release: FrameRelease, to texture: MTLTexture) {
        lock.withLock {
            let lease: MetalPlaneLease
            if let existing = objc_getAssociatedObject(texture, &key) as? MetalPlaneLease {
                lease = existing
            } else {
                lease = MetalPlaneLease()
                objc_setAssociatedObject(texture, &key, lease, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
            if !lease.guards.contains(where: { $0 === release }) { lease.guards.append(release) }
        }
    }
}

internal final class RetainedPlaneToken: @unchecked Sendable {
    private var cvTextures: [CVMetalTexture]
    private let pixelBuffer: CoreVideoPixelBuffer
    private let importer: CVPixelBufferImporter
    var hasRelease: Bool { pixelBuffer.hasRelease }

    init(cvTextures: [CVMetalTexture], pixelBuffer: CoreVideoPixelBuffer, importer: CVPixelBufferImporter) {
        self.cvTextures = cvTextures
        self.pixelBuffer = pixelBuffer
        self.importer = importer
        importer.incrementLivePlanes(by: cvTextures.count)
        if pixelBuffer.hasRelease {
            for cvTexture in cvTextures {
                if let texture = CVMetalTextureGetTexture(cvTexture) { pixelBuffer.retainRelease(on: texture) }
            }
        }
    }

    deinit {
        let count = cvTextures.count
        autoreleasepool {
            cvTextures.removeAll()
            // A stale direct import may be the last use of this cache. Release
            // unused CoreVideo textures even if no new frame is ever imported.
            importer.flush()
        }
        importer.decrementLivePlanes(by: count)
        withExtendedLifetime(pixelBuffer) {}
    }
}

/// Zero-copy `CVMetalTextureCache` importer for `CoreVideoPixelBuffer` -> Metal textures (`macos::Importer`).
public final class CVPixelBufferImporter: @unchecked Sendable {
    private let device: MTLDevice
    private let cache: CVMetalTextureCache
    private let lock = NSLock()
    private var _livePlanes: Int = 0

    public init(device: MTLDevice) throws {
        self.device = device
        var cacheOut: CVMetalTextureCache?
        let status = CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cacheOut)
        guard status == kCVReturnSuccess, let cacheOut else {
            throw NativeSurfaceError.importFailed("CVMetalTextureCacheCreate failed: \(status)")
        }
        self.cache = cacheOut
    }

    public var livePlanes: Int {
        lock.lock()
        defer { lock.unlock() }
        return _livePlanes
    }

    internal func incrementLivePlanes(by count: Int) {
        lock.lock()
        _livePlanes += count
        lock.unlock()
    }

    internal func decrementLivePlanes(by count: Int) {
        lock.lock()
        _livePlanes -= count
        lock.unlock()
    }

    /// Flushes any unused textures from the CoreVideo Metal texture cache (`macos.rs::flush`).
    public func flush() {
        CVMetalTextureCacheFlush(cache, 0)
    }

    /// Import IOSurface-backed BGRA, half-float, NV12 or P010 planes without copying.
    internal func `import`(_ buffer: CoreVideoPixelBuffer, format: SurfacePixelFormat,
                               size: (UInt32, UInt32)) throws -> ([MTLTexture], RetainedPlaneToken) {
        flush()
        guard size == buffer.size, try buffer.surfaceFormat() == format,
              CVPixelBufferGetPlaneCount(buffer.cvBuffer) == (format.isBiplanar ? 2 : 0) else {
            throw NativeSurfaceError.importFailed("inconsistent CoreVideo frame layout")
        }
        let firstFormat: MTLPixelFormat = switch format {
        case .bgra: .bgra8Unorm
        case .rgba: .rgba8Unorm
        case .rgba16Float: .rgba16Float
        case .nv12Video, .nv12Full: .r8Unorm
        case .p010Video, .p010Full: .r16Unorm
        }
        let first = try createTexture(from: buffer.cvBuffer, pixelFormat: firstFormat,
                                      width: Int(size.0), height: Int(size.1), planeIndex: 0)
        if !format.isBiplanar {
            let token = RetainedPlaneToken(cvTextures: [first.cvTex], pixelBuffer: buffer, importer: self)
            return ([first.mtlTex, first.mtlTex], token)
        }
        let second = try createTexture(from: buffer.cvBuffer, pixelFormat: format.isP010 ? .rg16Unorm : .rg8Unorm,
                                       width: Int(size.0) / 2, height: Int(size.1) / 2, planeIndex: 1)
        let token = RetainedPlaneToken(cvTextures: [first.cvTex, second.cvTex], pixelBuffer: buffer, importer: self)
        return ([first.mtlTex, second.mtlTex], token)
    }

    private func createTexture(
        from pb: CVPixelBuffer,
        pixelFormat: MTLPixelFormat,
        width: Int,
        height: Int,
        planeIndex: Int
    ) throws -> (cvTex: CVMetalTexture, mtlTex: MTLTexture) {
        try MetalTextureLimits.validate(width: width, height: height, resource: "CoreVideo plane", on: device)
        var cvTexOut: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pb,
            nil,
            pixelFormat,
            width,
            height,
            planeIndex,
            &cvTexOut
        )
        guard status == kCVReturnSuccess, let cvTex = cvTexOut, let mtlTex = CVMetalTextureGetTexture(cvTex) else {
            throw NativeSurfaceError.importFailed("CVMetalTextureCacheCreateTextureFromImage plane \(planeIndex) failed: \(status)")
        }
        return (cvTex, mtlTex)
    }
}
#endif
