import Foundation
#if os(Linux) && canImport(CRuneGL)
import CRuneGL
#elseif canImport(Darwin)
import Darwin
#endif

/// A producer submission over an allocation that may be reused after the
/// reader completes. Placement variants share the same read and release.
public final class Dmabuf: Sendable {
    public static let formatARGB8888 = DmabufFormat.argb8888.rawValue
    public static let formatXRGB8888 = DmabufFormat.xrgb8888.rawValue
    public static let formatABGR8888 = DmabufFormat.abgr8888.rawValue
    public static let formatXBGR8888 = DmabufFormat.xbgr8888.rawValue
    public static let formatABGR2101010 = DmabufFormat.abgr2101010.rawValue
    public static let formatXBGR2101010 = DmabufFormat.xbgr2101010.rawValue
    public static let formatARGB2101010 = DmabufFormat.argb2101010.rawValue
    public static let formatXRGB2101010 = DmabufFormat.xrgb2101010.rawValue
    public static let formatABGR16161616F = DmabufFormat.abgr16161616F.rawValue
    public static let formatXBGR16161616F = DmabufFormat.xbgr16161616F.rawValue
    public static let formatNV12 = DmabufFormat.nv12.rawValue
    public static let formatP010 = DmabufFormat.p010.rawValue
    public static let modifierLinear: UInt64 = 0
    public static let modifierInvalid: UInt64 = 0x00ff_ffff_ffff_ffff

    public let buffer: DmabufBuffer
    public let color: SurfaceColorInfo
    public let fullRange: Bool
    public let hdrPeakNits: Float?
    public let producerFence: ProducerFence?
    public var hasProducerFence: Bool { producerFence != nil }
    public var width: UInt32 { buffer.size.0 }
    public var height: UInt32 { buffer.size.1 }
    public var size: (UInt32, UInt32) { buffer.size }
    public var drmFormat: UInt32 { buffer.fourcc }
    public var modifier: UInt64 { buffer.modifier }
    public var plane: DmabufPlane { buffer.planes[0] }
    public var format: SurfacePixelFormat { buffer.layout.surfaceFormat(fullRange: fullRange) }

    private typealias Callback = @Sendable (Result<Void, NativeSurfaceError>) throws -> Void

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        var result: Result<[Data], NativeSurfaceError>?
        var callback: Callback?
        var callbackOnSkip = false
        var released = false
        var directSampled = false

        func replace(_ callback: @escaping Callback, onSkip: Bool) {
            let previous = lock.withLock {
                let previous = self.callback
                self.callback = callback
                self.callbackOnSkip = onSkip
                return previous
            }
            withExtendedLifetime(previous) {}
        }

        func take() -> Callback? {
            guard !released else { return nil }
            released = true
            defer { callback = nil }
            return callback
        }

        deinit {
            if callbackOnSkip || directSampled { try? callback?(.success(())) }
        }
    }

    private let state: State

    private init(buffer: DmabufBuffer, state: State, color: SurfaceColorInfo,
                 fullRange: Bool, peak: Float?, fence: ProducerFence? = nil) {
        self.buffer = buffer
        self.state = state
        self.color = color
        self.fullRange = fullRange
        hdrPeakNits = peak
        producerFence = fence
    }

    public convenience init(buffer: DmabufBuffer) {
        let color = SurfaceColorInfo(transfer: buffer.layout.defaultTransfer)
        self.init(buffer: buffer, state: State(), color: color, fullRange: false, peak: nil)
    }

    /// Original linear, single-plane convenience API. It accepts borrowed
    /// descriptors whose availability is checked at read time. Multi-plane
    /// submissions and explicit tiled layouts use DmabufBuffer.
    public convenience init(
        width: UInt32, height: UInt32, drmFormat: UInt32 = Dmabuf.formatARGB8888,
        modifier: UInt64 = Dmabuf.modifierLinear, plane: DmabufPlane,
        ownsFd: Bool = false, onRelease: (@Sendable () -> Void)? = nil
    ) throws {
        do {
            guard modifier == Self.modifierLinear, plane.modifier == Self.modifierLinear else {
                throw NativeSurfaceError.importFailed("single-plane dmabuf convenience requires a linear modifier")
            }
            let buffer = try DmabufBuffer(planes: [plane], size: (width, height), fourcc: drmFormat,
                                          ownsFds: ownsFd, inspectDescriptors: false)
            self.init(buffer: buffer)
            if let onRelease { setOnRelease(onRelease) }
        } catch {
            onRelease?()
            throw error
        }
    }

    public func withColor(_ color: SurfaceColorInfo) -> Dmabuf {
        Dmabuf(buffer: buffer, state: state, color: color, fullRange: fullRange, peak: hdrPeakNits, fence: producerFence)
    }

    public func withFullRange(_ value: Bool) -> Dmabuf {
        Dmabuf(buffer: buffer, state: state, color: color, fullRange: value, peak: hdrPeakNits, fence: producerFence)
    }

    public func withHDRPeakNits(_ value: Float) -> Dmabuf {
        Dmabuf(buffer: buffer, state: state, color: color, fullRange: fullRange, peak: SurfaceHDR.sanitizePeakNits(value), fence: producerFence)
    }

    public func withProducerFence(_ fence: ProducerFence) -> Dmabuf {
        Dmabuf(buffer: buffer, state: state, color: color, fullRange: fullRange, peak: hdrPeakNits, fence: fence)
    }

    #if os(Linux)
    /// Transfer ownership of a sync_file descriptor to the frame.
    public func acquireFence(_ fd: Int32) -> Dmabuf { withProducerFence(.fromSyncFile(fd)) }
    #endif

    /// Reports read or import errors exactly once. Unused submissions do not
    /// call this hook. Use GPUFrame.onRelease to recycle even skipped frames.
    @discardableResult
    public func onRead(_ callback: @escaping @Sendable (Result<Void, NativeSurfaceError>) -> Void) -> Self {
        state.replace(callback, onSkip: false)
        return self
    }

    @discardableResult
    public func setOnRelease(_ callback: @escaping @Sendable () -> Void) -> Self {
        setThrowingOnRelease(callback)
    }

    @discardableResult
    internal func setThrowingOnRelease(_ callback: @escaping @Sendable () throws -> Void) -> Self {
        state.replace({ _ in try callback() }, onSkip: true)
        return self
    }

    public func notifyReleased() {
        let callback = state.lock.withLock { state.take() }
        try? callback?(.success(()))
    }

    internal func failRead(_ error: NativeSurfaceError) {
        let callback = state.lock.withLock { state.take() }
        try? callback?(.failure(error))
    }

    /// A direct import borrows the original allocation until all sampling
    /// submissions and all views of this frame have finished. Serialize the
    /// first import with the software copy and its producer notification.
    internal func importDirect(_ importTextures: () -> Bool) -> Bool {
        state.lock.withLock {
            guard !state.released, state.result == nil, importTextures() else { return false }
            state.directSampled = true
            return true
        }
    }

    public func readLinearBGRA() throws -> Data {
        guard format == .bgra else { throw NativeSurfaceError.importFailed("expected a packed BGRA surface") }
        return try readLinearPlanes()[0]
    }

    /// Cache a private immutable copy before releasing the producer. A second
    /// view can then read this submission even after the fd has been recycled.
    public func readLinearPlanes() throws -> [Data] {
        try producerFence?.requireReadyForCPU()
        let (result, callback) = state.lock.withLock { () -> (Result<[Data], NativeSurfaceError>, Callback?) in
            if let result = state.result { return (result, nil) }
            let result: Result<[Data], NativeSurfaceError>
            do throws(NativeSurfaceError) { result = .success(try copyPlanes()) }
            catch { result = .failure(error) }
            state.result = result
            return (result, state.directSampled ? nil : state.take())
        }
        try? callback?(result.map { _ in () })
        return try result.get()
    }

    private func copyPlanes() throws(NativeSurfaceError) -> [Data] {
        guard modifier == Self.modifierLinear else {
            throw .importFailed("tiled dmabuf needs an external image importer")
        }
        guard !state.released else { throw .importFailed("dmabuf producer has already been released") }
        var result: [Data] = []
        let row = width * UInt32(format.rowBytesPerPixel)
        for (index, plane) in buffer.planes.enumerated() {
            let rows = height >> index
            let count = Int(row) * Int(rows)
            var raw = Data(count: count)
            let copied = raw.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) -> Bool in
                guard let base = bytes.baseAddress else { return false }
                #if os(Linux) && canImport(CRuneGL)
                return rune_dmabuf_copy_plane(plane.fd, plane.offset, plane.stride, row, rows,
                                               base.assumingMemoryBound(to: UInt8.self), count) != 0
                #elseif canImport(Darwin)
                for y in 0..<Int(rows) {
                    let at = off_t(plane.offset) + off_t(y) * off_t(plane.stride)
                    guard pread(plane.fd, base.advanced(by: Int(row) * y), Int(row), at) == Int(row) else { return false }
                }
                return true
                #else
                return false
                #endif
            }
            guard copied else { throw .importFailed("unable to read dmabuf plane \(index)") }
            if index == 0 { buffer.layout.normalize(&raw) }
            result.append(raw)
        }
        return result
    }
}

public extension NativeSurface {
    func pushDmabuf(_ frame: Dmabuf, frameId: UInt64) throws {
        try pushDmabufOriented(frame, orient: .up, frameId: frameId)
    }

    func pushDmabufOriented(_ frame: Dmabuf, orient: Orient, frameId: UInt64) throws {
        guard orient.isValid else {
            frame.notifyReleased()
            throw FrameError.invalidOrient
        }
        replaceFrame(NativeSurfaceVideoFrame(
            id: frameId, size: frame.size, format: frame.format, color: frame.color, orient: orient,
            source: .dmabuf(frame), hdrPeakNits: frame.color.transfer.isHDR ? frame.hdrPeakNits : nil
        ))
    }
}
