#if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
import CoreVideo
import IOSurface
#endif

/// Producer-facing promises for the current native image importer.
public struct GPUFrameContract: Sendable, Hashable {
    public let supported: Bool
    public let zeroCopy: Bool
    public let releaseCallbackOnSkip: Bool
    public let gpuReleaseFence: Bool
    public let oriented: Bool
    public let producerAcquireFence: Bool

    private init(
        supported: Bool, zeroCopy: Bool = false, releaseFence: Bool = false, acquireFence: Bool = true
    ) {
        self.supported = supported
        self.zeroCopy = zeroCopy
        releaseCallbackOnSkip = supported
        gpuReleaseFence = releaseFence
        oriented = supported
        producerAcquireFence = supported && acquireFence
    }

    public static let macOS = Self(supported: true, zeroCopy: true)
    public static let linux = Self(supported: true)
    public static let windows = Self(supported: true, releaseFence: true)
    public static let android = Self(supported: true)
    public static let web = Self(supported: true, acquireFence: false)
    public static let unsupported = Self(supported: false)

    public static func current() -> Self {
        #if os(macOS)
        .macOS
        #elseif os(Linux)
        .linux
        #elseif os(Windows)
        .windows
        #elseif os(Android)
        .android
        #elseif os(WASI)
        .web
        #else
        .unsupported
        #endif
    }
}

public enum GPUFrameHandle: Sendable {
    /// The Swift linear readback path for DRM buffers is portable across
    /// Linux and Darwin in addition to the Linux native graphics importer.
    case dmabuf(Dmabuf)
    #if os(WASI)
    case webExternalImage(WebExternalImage)
    #endif
    #if os(Android) && canImport(CRuneGL)
    case hardwareBuffer(HardwareBuffer)
    #endif
    #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
    case pixelBuffer(CoreVideoPixelBuffer)
    #endif
    #if os(Windows)
    case sharedTexture(SharedTexture)
    #endif
}

/// A single-use publication of a native GPU resource. Finish attaching
/// producer synchronization and metadata before transferring it to a
/// surface, VideoFrame builder, or the platform handle.
public struct GPUFrame: ~Copyable, Sendable {
    public let handle: GPUFrameHandle
    public private(set) var orient = Orient.up
    public private(set) var color: SurfaceColorInfo?
    public private(set) var hdrPeakNits: Float?
    public private(set) var producerFence: ProducerFence?
    private var release: FrameRelease?

    public static func contract() -> GPUFrameContract { .current() }

    public init(handle: GPUFrameHandle) { self.handle = handle }
    public static func fromDmabuf(_ frame: Dmabuf) -> Self { Self(handle: .dmabuf(frame)) }

    #if os(WASI)
    /// The browser bridge validates the JS object and transfers a lease,
    /// preserving its browser identity without crossing WASM as RGBA bytes.
    public static func fromWebExternalImage(_ image: WebExternalImage) -> Self {
        Self(handle: .webExternalImage(image))
    }

    private static func fromWeb(_ image: WebExternalImage, kind: WebExternalImageKind) throws -> Self {
        guard image.kind == kind else {
            throw NativeSurfaceError.importFailed("expected \(kind.name), received \(image.kind.name)")
        }
        return fromWebExternalImage(image)
    }

    public static func fromWebVideoFrame(_ image: WebExternalImage) throws -> Self {
        try fromWeb(image, kind: .videoFrame)
    }

    public static func fromWebImageBitmap(_ image: WebExternalImage) throws -> Self {
        try fromWeb(image, kind: .imageBitmap)
    }

    public static func fromWebHTMLCanvas(_ image: WebExternalImage) throws -> Self {
        try fromWeb(image, kind: .htmlCanvas)
    }

    public static func fromWebOffscreenCanvas(_ image: WebExternalImage) throws -> Self {
        try fromWeb(image, kind: .offscreenCanvas)
    }

    public static func fromWebHTMLVideo(_ image: WebExternalImage) throws -> Self {
        try fromWeb(image, kind: .htmlVideo)
    }
    #endif

    #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
    public static func fromPixelBuffer(_ buffer: CoreVideoPixelBuffer) -> Self {
        Self(handle: .pixelBuffer(buffer))
    }

    public static func fromCVPixelBuffer(_ buffer: CVPixelBuffer) throws -> Self {
        try fromPixelBuffer(CoreVideoPixelBuffer(validating: buffer))
    }

    public static func fromIOSurface(_ surface: IOSurfaceRef, color: SurfaceColorInfo) throws -> Self {
        try fromPixelBuffer(CoreVideoPixelBuffer.fromIOSurface(surface, color: color))
    }

    /// The pointer borrows a live IOSurfaceRef. The resulting frame retains its storage.
    public static func fromIOSurface(_ raw: UnsafeMutableRawPointer?, color: SurfaceColorInfo) throws -> Self {
        try fromPixelBuffer(CoreVideoPixelBuffer.fromIOSurface(raw, color: color))
    }
    #endif

    #if os(Windows)
    public static func fromSharedTexture(_ texture: SharedTexture) -> Self {
        Self(handle: .sharedTexture(texture))
    }

    /// Transfers ownership of the NT handle to Rune when validation succeeds.
    public static func fromNTHandle(_ handle: UnsafeMutableRawPointer?, width: UInt32,
                                    height: UInt32, format: SurfacePixelFormat) throws -> Self {
        try fromSharedTexture(.fromNTHandle(handle, width: width, height: height, format: format))
    }

    /// Borrow a shareable ID3D11Texture2D and select a single array slice.
    public static func fromD3D11Texture(_ texture: UnsafeMutableRawPointer?, arraySlice: UInt32 = 0) throws -> Self {
        try fromSharedTexture(.fromD3D11Texture(texture, arraySlice: arraySlice))
    }

    /// Borrow a shareable ID3D12Resource and select a single array slice.
    public static func fromD3D12Resource(_ resource: UnsafeMutableRawPointer?, arraySlice: UInt32 = 0) throws -> Self {
        try fromSharedTexture(.fromD3D12Resource(resource, arraySlice: arraySlice))
    }
    #endif

    #if os(Android) && canImport(CRuneGL)
    public static func fromHardwareBuffer(_ buffer: HardwareBuffer) -> Self {
        Self(handle: .hardwareBuffer(buffer))
    }

    public static func fromAHardwareBuffer(_ raw: UnsafeMutableRawPointer?) throws -> Self {
        try fromHardwareBuffer(HardwareBuffer.fromRaw(raw))
    }
    #endif

    public consuming func withOrient(_ value: Orient) -> Self {
        orient = value
        return self
    }

    public consuming func withColor(_ value: SurfaceColorInfo) -> Self {
        color = value
        return self
    }

    public consuming func withHDRPeakNits(_ value: Float) -> Self {
        hdrPeakNits = SurfaceHDR.sanitizePeakNits(value)
        return self
    }

    public consuming func withProducerFence(_ fence: ProducerFence) -> Self {
        producerFence = fence
        return self
    }

    public var hasProducerFence: Bool {
        #if os(WASI)
        if case .webExternalImage = handle { return false }
        #endif
        return producerFence != nil
    }

    /// The most recently supplied hook runs once, even for an abandoned
    /// builder or a rejected publication. It may reenter the surface.
    public consuming func onRelease(_ action: @escaping @Sendable () throws -> Void) -> Self {
        FrameRelease.replace(&release) { try? action() }
        return self
    }

    public var size: (UInt32, UInt32)? {
        switch handle {
        case .dmabuf(let buffer): return buffer.size
        #if os(WASI)
        case .webExternalImage(let image): return (image.size.x, image.size.y)
        #endif
        #if os(Android) && canImport(CRuneGL)
        case .hardwareBuffer(let buffer): return buffer.size
        #endif
        #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
        case .pixelBuffer(let buffer): return try? buffer.info().size
        #endif
        #if os(Windows)
        case .sharedTexture(let texture): return (texture.width, texture.height)
        #endif
        }
    }

    public var uprightSize: (UInt32, UInt32)? {
        size.map { orient.upright(width: $0.0, height: $0.1) }
    }

    /// Transfer synchronization and recycling to the platform handle.
    /// Orientation and color overrides are properties of the publication.
    public consuming func intoHandle() -> GPUFrameHandle {
        let release = self.release
        switch handle {
        case .dmabuf(let buffer):
            let bound = producerFence.map { buffer.withProducerFence($0) } ?? buffer
            if let release {
                bound.onRead { _ in withExtendedLifetime(release) {} }
            }
            return .dmabuf(bound)
        #if os(WASI)
        case .webExternalImage(let image):
            if let release { image.attachRelease(release) }
            return .webExternalImage(image)
        #endif
        #if os(Android) && canImport(CRuneGL)
        case .hardwareBuffer(var buffer):
            if let producerFence { buffer = buffer.withProducerFence(producerFence) }
            if let release { buffer.attachRelease(release) }
            return .hardwareBuffer(buffer)
        #endif
        #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
        case .pixelBuffer(var buffer):
            if let producerFence { buffer = buffer.withProducerFence(producerFence) }
            if let release { buffer = buffer.attaching(release) }
            return .pixelBuffer(buffer)
        #endif
        #if os(Windows)
        case .sharedTexture(var texture):
            if let producerFence { texture = texture.withProducerFence(producerFence) }
            if let release { texture.attachRelease(release) }
            return .sharedTexture(texture)
        #endif
        }
    }

    internal consuming func intoFrame(frameId: UInt64, orient override: Orient? = nil) throws -> NativeSurfaceVideoFrame {
        let orientation = override ?? orient
        let requested = color
        let peak = hdrPeakNits
        guard orientation.isValid else { throw FrameError.invalidOrient }
        let size: (UInt32, UInt32)
        let format: SurfacePixelFormat
        let color: SurfaceColorInfo
        let source: FrameSource
        let detectedPeak: Float?
        switch intoHandle() {
        case .dmabuf(let buffer):
            let frame = requested.map { buffer.withColor($0) } ?? buffer
            size = frame.size
            format = frame.format
            color = frame.color
            source = .dmabuf(frame)
            detectedPeak = frame.hdrPeakNits
        #if os(WASI)
        case .webExternalImage(let image):
            guard (try? validateWebExternalSize(image.size)) != nil else { throw FrameError.invalidCodedSize }
            let frame = requested.map { image.withColor($0) } ?? image
            size = (frame.size.x, frame.size.y)
            format = frame.format
            color = frame.color
            source = .webExternal(frame)
            detectedPeak = frame.hdrPeakNits
        #endif
        #if os(Android) && canImport(CRuneGL)
        case .hardwareBuffer(let buffer):
            let frame = requested.map { buffer.withColor($0) } ?? buffer
            size = frame.size
            format = frame.format
            color = frame.color
            source = .hardwareBuffer(frame)
            detectedPeak = frame.hdrPeakNits
        #endif
        #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
        case .pixelBuffer(let buffer):
            do {
                let info = try buffer.info()
                size = info.size
                format = info.format
                color = requested ?? info.color
                source = .pixelBuffer(buffer)
                detectedPeak = color.transfer.isHDR && peak == nil ? buffer.hdrPeakNits : nil
            } catch {
                throw FrameError.handleInspectionFailed(String(describing: error))
            }
        #endif
        #if os(Windows)
        case .sharedTexture(let texture):
            do { try texture.validate() }
            catch { throw FrameError.fromSource(error, format: texture.format) }
            size = (texture.width, texture.height)
            format = texture.format
            color = requested ?? texture.color
            source = .shared(WindowsSharedFrame(texture))
            detectedPeak = texture.hdrPeakNits
        #endif
        }
        try DisplayGeometry.validate(size)
        _ = try format.planeByteSizes(width: size.0, height: size.1)
        return NativeSurfaceVideoFrame(id: frameId, size: size, format: format, color: color, orient: orientation,
                                       source: source, hdrPeakNits: color.transfer.isHDR ? peak ?? detectedPeak : nil)
    }
}

public extension NativeSurface {
    static func gpuFrameContract() -> GPUFrameContract { .current() }

    func pushGPUFrame(_ frame: consuming GPUFrame, frameId: UInt64) throws {
        replaceFrame(try frame.intoFrame(frameId: frameId))
    }

    func pushGPUFrameOriented(_ frame: consuming GPUFrame, orient: Orient, frameId: UInt64) throws {
        replaceFrame(try frame.intoFrame(frameId: frameId, orient: orient))
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public extension VideoFrame {
    static func fromGPU(_ frame: consuming GPUFrame, frameId: UInt64) throws -> VideoFrame {
        try builderFromGPU(frame, frameId: frameId).build()
    }

    static func builderFromGPU(_ frame: consuming GPUFrame, frameId: UInt64) throws -> VideoFrameBuilder {
        try VideoFrameBuilder(gpu: frame, frameId: frameId)
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public extension VideoFrameBuilder {
    init(gpu frame: consuming GPUFrame, frameId: UInt64) throws {
        try self.init(frame: frame.intoFrame(frameId: frameId))
    }
}

public typealias GpuFrame = GPUFrame
public typealias GpuFrameHandle = GPUFrameHandle
public typealias GpuFrameContract = GPUFrameContract
