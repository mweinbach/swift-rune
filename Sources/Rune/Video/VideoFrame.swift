import Foundation

/// Budget attribution for a single decoded frame or an in-flight decode.
public struct FrameMemory: Sendable, Hashable {
    public let cpuBytes: UInt64
    public let gpuBytes: UInt64
    public static let zero = Self(cpuBytes: 0, gpuBytes: 0)
    public static func cpu(_ bytes: UInt64) -> Self { Self(cpuBytes: bytes, gpuBytes: 0) }
    public static func gpu(_ bytes: UInt64) -> Self { Self(cpuBytes: 0, gpuBytes: bytes) }

    public init(cpuBytes: UInt64, gpuBytes: UInt64) {
        self.cpuBytes = cpuBytes
        self.gpuBytes = gpuBytes
    }

    public var isEmpty: Bool { cpuBytes == 0 && gpuBytes == 0 }
    public var totalBytes: UInt64 { Self.add(cpuBytes, gpuBytes) }

    public func saturatingAdd(_ rhs: Self) -> Self {
        Self(cpuBytes: Self.add(cpuBytes, rhs.cpuBytes), gpuBytes: Self.add(gpuBytes, rhs.gpuBytes))
    }

    public func saturatingSub(_ rhs: Self) -> Self {
        Self(cpuBytes: cpuBytes - min(cpuBytes, rhs.cpuBytes), gpuBytes: gpuBytes - min(gpuBytes, rhs.gpuBytes))
    }

    private static func add(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let (sum, overflow) = a.addingReportingOverflow(b)
        return overflow ? .max : sum
    }
}

public enum FrameStorageKind: Sendable {
    case cpu, gpu
}

// Legacy NativeSurface snapshots can carry a handle without requiring the Int128 clock APIs.
internal protocol VideoFrameHandle: AnyObject, Sendable {
    var display: DisplayGeometry { get }
}

/// Shared, immutable decoder output. Keep a weak reference to monitor residency.
/// The release hook is shared by the cache, surface snapshots, and in-flight Metal draws.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public final class VideoFrame: VideoFrameHandle {
    private let frame: NativeSurfaceVideoFrame
    private let release: FrameRelease?
    public let display: DisplayGeometry
    public let streamId: UInt64
    public let frameIndex: FrameIndex?
    public let pts: RationalTime?
    public let duration: RationalTime?
    public let memory: FrameMemory
    public let storageKind: FrameStorageKind

    public var id: UInt64 { frame.id }
    public var format: SurfacePixelFormat { frame.format }
    public var color: SurfaceColorInfo { frame.color }
    public let hdrPeakNits: Float?
    public var codedWidth: UInt32 { display.codedWidth }
    public var codedHeight: UInt32 { display.codedHeight }
    public var displayWidth: UInt32 { display.displayWidth }
    public var displayHeight: UInt32 { display.displayHeight }
    public var orient: Orient { display.orient }
    public var codedSize: (UInt32, UInt32) { display.codedSize }
    public var displaySize: (UInt32, UInt32) { display.displaySize }
    public var displayAspect: Double { display.displayAspect }
    public var crop: CropRect { display.crop }
    public var sampleAspect: SampleAspect { display.sampleAspect }
    public var byteSize: UInt64 { memory.totalBytes }
    public var bytes: ByteFrame? {
        if case .bytes(let bytes) = frame.source { return bytes }
        return nil
    }

    /// Diagnostics only. ARC can extend temporary lifetimes during an expression.
    /// Never use these counts to authorize buffer reuse. Use the release hook.
    public var refCount: Int { measuredRetainCount() }
    public var weakCount: Int { max(0, Int(_getWeakRetainCount(self)) - 1) }
    public var isUnique: Bool { refCount == 1 }

    // Keep the measurement out of ARC optimization so the extra reference held
    // for the call is consistent across debug and release configurations.
    @inline(never) @_optimize(none)
    private func measuredRetainCount() -> Int { max(1, Int(_getRetainCount(self)) - 1) }

    public func ptrEq(_ other: VideoFrame) -> Bool { self === other }
    public func downgrade() -> WeakVideoFrame { WeakVideoFrame(self) }

    /// Admit a decoder's raw plane pair directly. For RGB formats the second
    /// plane must be empty. Source errors use the same domain as frame geometry.
    public static func fromBytes(
        width: UInt32, height: UInt32, format: SurfacePixelFormat, color: SurfaceColorInfo = .srgb,
        plane0: Data, plane1: Data = Data(), frameId: UInt64
    ) throws(FrameError) -> VideoFrame {
        try builderFromBytes(width: width, height: height, format: format, color: color,
                             plane0: plane0, plane1: plane1, frameId: frameId).build()
    }

    /// Validate the plane sizes before attaching metadata, leases or release hooks.
    public static func builderFromBytes(
        width: UInt32, height: UInt32, format: SurfacePixelFormat, color: SurfaceColorInfo = .srgb,
        plane0: Data, plane1: Data = Data(), frameId: UInt64
    ) throws(FrameError) -> VideoFrameBuilder {
        do {
            try DisplayGeometry.validate((width, height))
            let bytes = try ByteFrame(width: width, height: height, format: format, color: color,
                                      planes: format.isBiplanar ? [plane0, plane1] : [plane0])
            if !format.isBiplanar && !plane1.isEmpty {
                throw FrameError.planeLengthMismatch(plane: 1, expected: 0, actual: plane1.count)
            }
            return try VideoFrameBuilder(bytes: bytes, frameId: frameId)
        } catch {
            throw FrameError.fromSource(error, format: format)
        }
    }

    public static func builderFromBytes(_ bytes: ByteFrame, frameId: UInt64) throws -> VideoFrameBuilder {
        try VideoFrameBuilder(bytes: bytes, frameId: frameId)
    }

    public convenience init(
        bytes: ByteFrame, frameId: UInt64, display: DisplayGeometry? = nil,
        streamId: UInt64 = 0, frameIndex: FrameIndex? = nil,
        pts: RationalTime? = nil, duration: RationalTime? = nil,
        hdrPeakNits: Float? = nil, residentMemory: FrameMemory? = nil, onRelease: (@Sendable () -> Void)? = nil
    ) throws {
        let frame = NativeSurfaceVideoFrame(id: frameId, size: (bytes.width, bytes.height), format: bytes.format,
                                            color: bytes.color, orient: .up, source: .bytes(bytes))
        try self.init(frame: frame, display: display, streamId: streamId, frameIndex: frameIndex,
                      pts: pts, duration: duration, hdrPeakNits: hdrPeakNits, residentMemory: residentMemory, onRelease: onRelease)
    }

    /// Wraps existing byte-backed or native decoder resources without copying the planes.
    public convenience init(
        frame: NativeSurfaceVideoFrame, display: DisplayGeometry? = nil,
        streamId: UInt64 = 0, frameIndex: FrameIndex? = nil,
        pts: RationalTime? = nil, duration: RationalTime? = nil,
        hdrPeakNits: Float? = nil, residentMemory: FrameMemory? = nil, onRelease: (@Sendable () -> Void)? = nil
    ) throws {
        var builder = try VideoFrameBuilder(frame: frame, display: display)
        builder.streamID = streamId
        builder.index = frameIndex
        builder.timestamp = pts
        builder.interval = duration
        if let hdrPeakNits { builder.peak = SurfaceHDR.sanitizePeakNits(hdrPeakNits) }
        if let residentMemory { builder.memory = residentMemory }
        if let onRelease { FrameRelease.replace(&builder.release, onRelease) }
        self.init(validated: builder)
    }

    fileprivate init(validated builder: consuming VideoFrameBuilder) {
        frame = builder.frame
        display = builder.geometry
        streamId = builder.streamID
        frameIndex = builder.index
        pts = builder.timestamp
        duration = builder.interval
        hdrPeakNits = builder.peak
        memory = builder.memory
        storageKind = builder.storageKind
        release = builder.release
    }

    internal var snapshot: NativeSurfaceVideoFrame {
        var result = NativeSurfaceVideoFrame(id: id, size: codedSize, format: format, color: color,
                                             orient: orient, source: frame.source, hdrPeakNits: hdrPeakNits)
        result.handle = self
        return result
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public extension NativeSurface {
    func pushVideoFrame(_ frame: VideoFrame) { replaceFrame(frame.snapshot) }
}

/// Observes a decoded frame without extending its residency.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct WeakVideoFrame: Sendable {
    private weak var frame: VideoFrame?

    fileprivate init(_ frame: VideoFrame) { self.frame = frame }
    public func upgrade() -> VideoFrame? { frame }
    public var isAlive: Bool { frame != nil }
    public var strongCount: Int {
        // A successful weak read acquires one temporary strong reference.
        guard let frame else { return 0 }
        return max(0, frame.refCount - 1)
    }
}

/// A single-use builder. Validation precedes ownership transfer and each chained
/// operation consumes its input, so a pool callback cannot escape twice.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct VideoFrameBuilder: ~Copyable, Sendable {
    fileprivate let frame: NativeSurfaceVideoFrame
    fileprivate let storageKind: FrameStorageKind
    fileprivate var geometry: DisplayGeometry
    fileprivate var streamID: UInt64 = 0
    fileprivate var index: FrameIndex?
    fileprivate var timestamp: RationalTime?
    fileprivate var interval: RationalTime?
    fileprivate var memory: FrameMemory
    fileprivate var peak: Float?
    fileprivate var release: FrameRelease?

    public init(bytes: ByteFrame, frameId: UInt64) throws {
        try self.init(frame: NativeSurfaceVideoFrame(id: frameId, size: (bytes.width, bytes.height),
                                                    format: bytes.format, color: bytes.color,
                                                    orient: .up, source: .bytes(bytes)))
    }

    public init(frame: NativeSurfaceVideoFrame, display: DisplayGeometry? = nil) throws {
        let geometry = try display ?? frame.handle?.display ?? DisplayGeometry(codedSize: frame.size, orient: frame.orient)
        guard geometry.codedSize == frame.size else { throw FrameError.codedSizeMismatch }
        let (w, h) = frame.size
        let planeSizes: [Int]
        do { planeSizes = try frame.format.planeByteSizes(width: w, height: h) }
        catch { throw FrameError.fromSource(error, format: frame.format) }
        switch frame.source {
        case .bytes(let bytes):
            guard frame.size == (bytes.width, bytes.height), frame.format == bytes.format else {
                throw FrameError.sourceMismatch
            }
        #if os(Android) && canImport(CRuneGL)
        case .hardwareBuffer(let buffer):
            guard frame.size == buffer.size, frame.format == buffer.format else { throw FrameError.sourceMismatch }
        #endif
        case .dmabuf(let buffer):
            guard frame.size == buffer.size, frame.format == buffer.format else { throw FrameError.sourceMismatch }
        #if os(Windows)
        case .shared(let buffer):
            guard frame.size == buffer.texture.size,
                  frame.format == buffer.texture.format else { throw FrameError.sourceMismatch }
        #if canImport(CRuneMedia)
        case .decoded(let buffer):
            guard frame.size == (buffer.width, buffer.height),
                  frame.format == buffer.format else { throw FrameError.sourceMismatch }
        #endif
        #endif
        #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
        case .pixelBuffer(let buffer):
            guard frame.size == buffer.size, frame.format == (try buffer.surfaceFormat()) else {
                throw FrameError.sourceMismatch
            }
        #endif
        #if os(WASI)
        case .webVideo: break
        case .webExternal(let image):
            guard frame.size == (image.size.x, image.size.y), frame.format == image.format else {
                throw FrameError.sourceMismatch
            }
        #endif
        }
        if case .bytes(let bytes) = frame.source {
            storageKind = .cpu
            memory = .cpu(bytes.planes.reduce(0) { $0 + UInt64($1.count) })
        } else {
            storageKind = .gpu
            memory = .gpu(planeSizes.reduce(UInt64.zero) { $0 + UInt64($1) })
        }
        self.frame = frame
        self.geometry = geometry
        self.peak = frame.hdrPeakNits
    }

    public consuming func displayGeometry(_ display: DisplayGeometry) throws -> Self {
        guard display.codedSize == frame.size else { throw FrameError.codedSizeMismatch }
        geometry = display
        return self
    }

    public consuming func crop(_ crop: CropRect) throws -> Self {
        geometry = try geometry.withCrop(crop)
        return self
    }

    public consuming func cropInsets(left: UInt32, top: UInt32, right: UInt32, bottom: UInt32) throws -> Self {
        geometry = try geometry.withCropInsets(left: left, top: top, right: right, bottom: bottom)
        return self
    }

    public consuming func sampleAspect(_ ratio: SampleAspect) -> Self {
        geometry = geometry.withSampleAspect(ratio)
        return self
    }

    public consuming func orient(_ orient: Orient) throws -> Self {
        geometry = try geometry.withOrient(orient)
        return self
    }

    public consuming func rotation(_ rotation: Rotation, flip: Flip = .none) -> Self {
        geometry = geometry.withRotation(rotation, flip: flip)
        return self
    }

    public consuming func displayTransform(a: Double, b: Double, c: Double, d: Double) -> Self {
        geometry = geometry.withTransform(a: a, b: b, c: c, d: d)
        return self
    }

    public consuming func hdrPeakNits(_ nits: Float) -> Self {
        peak = SurfaceHDR.sanitizePeakNits(nits)
        return self
    }

    public consuming func streamId(_ id: UInt64) -> Self {
        streamID = id
        return self
    }

    public consuming func frameIndex(_ value: FrameIndex) -> Self {
        index = value
        return self
    }

    public consuming func pts(_ value: RationalTime) -> Self {
        timestamp = value
        return self
    }

    public consuming func duration(_ value: RationalTime) -> Self {
        interval = value
        return self
    }

    public consuming func residentMemory(_ value: FrameMemory) -> Self {
        memory = value
        return self
    }

    public consuming func onRelease(_ action: @escaping @Sendable () -> Void) -> Self {
        FrameRelease.replace(&release, action)
        return self
    }

    public consuming func build() -> VideoFrame { VideoFrame(validated: self) }
}
