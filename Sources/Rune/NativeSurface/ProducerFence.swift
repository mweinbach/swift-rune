import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
#if os(Linux)
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
#elseif os(Android)
import Android
#endif
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// The default queues a wait on the GPU when supported. Choose
/// deferUntilSignaled for producers that could exit without signaling.
public enum FenceWaitMode: UInt8, Sendable, Hashable {
    case gpuOrDefer, deferUntilSignaled
}

internal enum FenceWaitStrategy: Sendable, Equatable {
    case readyNow, gpuWait, deferOffThread

    static func resolve(hasFence: Bool, signaled: Bool, mode: FenceWaitMode, supportsGPUWait: Bool) -> Self {
        guard hasFence && !signaled else { return .readyNow }
        return mode == .gpuOrDefer && supportsGPUWait ? .gpuWait : .deferOffThread
    }
}

/// A retained synchronization primitive signaled once the producer has
/// finished writing its frame. Clones share the underlying event or fd.
public struct ProducerFence: Sendable {
    public private(set) var waitMode: FenceWaitMode = .gpuOrDefer
    public let value: UInt64?
    private let probe: @Sendable () throws -> Bool
    #if os(Linux) || os(Android)
    private var file: SyncFile?
    #endif
    #if os(Windows)
    internal var d3d12: WindowsAcquireFence?
    #endif
    #if canImport(Metal)
    private var metal: MetalEvent?
    #endif

    internal init(value: UInt64?, probe: @escaping @Sendable () throws -> Bool) {
        self.value = value
        self.probe = probe
    }

    public func withWaitMode(_ mode: FenceWaitMode) -> Self {
        var copy = self
        copy.waitMode = mode
        return copy
    }

    /// A nil answer indicates a failed poll or a fence requiring a device.
    public func tryIsSignaled() -> Bool? {
        #if os(Windows)
        return nil
        #else
        return try? probe()
        #endif
    }

    internal func pollReady() throws -> Bool { try probe() }

    internal func requireReadyForCPU() throws {
        guard try probe() else {
            throw NativeSurfaceError.importFailed("producer fence is pending")
        }
    }

    #if os(Linux) || os(Android)
    private final class SyncFile: Sendable {
        let fd: Int32
        init(_ fd: Int32) { self.fd = fd }
        deinit { if fd >= 0 { _ = close(fd) } }

        func ready() throws -> Bool {
            guard fd >= 0 else { throw NativeSurfaceError.importFailed("invalid sync_file fence descriptor") }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            while true {
                let rc = poll(&pfd, 1, 0)
                if rc < 0 {
                    if errno == EINTR { continue }
                    throw NativeSurfaceError.importFailed("poll sync_file failed with errno \(errno)")
                }
                guard rc > 0 else { return false }
                if pfd.revents & Int16(POLLNVAL) != 0 {
                    throw NativeSurfaceError.importFailed("invalid sync_file fence descriptor")
                }
                if pfd.revents & Int16(POLLERR) != 0 {
                    throw NativeSurfaceError.importFailed("producer sync_file fence signaled with error")
                }
                return pfd.revents & Int16(POLLIN | POLLHUP) != 0
            }
        }
    }

    /// Takes ownership of the supplied descriptor. For a borrowed descriptor
    /// call fromSyncFile(borrowing:) to create a private close-on-exec copy.
    public static func fromSyncFile(_ fd: Int32) -> Self {
        let file = SyncFile(fd)
        var fence = Self(value: nil) { try file.ready() }
        fence.file = file
        return fence
    }

    public static func fromSyncFile(borrowing fd: Int32) throws -> Self {
        let copy = fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard copy >= 0 else {
            throw NativeSurfaceError.importFailed("dup sync_file fence fd failed with errno \(errno)")
        }
        return fromSyncFile(copy)
    }

    internal var syncFileDescriptor: Int32? { file?.fd }
    #endif

    #if canImport(Metal)
    private final class MetalEvent: @unchecked Sendable {
        let event: MTLSharedEvent
        init(_ event: MTLSharedEvent) { self.event = event }
    }

    public static func fromMetalSharedEvent(_ event: MTLSharedEvent, value: UInt64) -> Self {
        let metal = MetalEvent(event)
        var fence = Self(value: value) { metal.event.signaledValue >= value }
        fence.metal = metal
        return fence
    }

    internal func canWait(on device: MTLDevice) -> Bool {
        guard let metal, value != nil, waitMode == .gpuOrDefer else { return false }
        return device === metal.event.device
    }

    internal func encodeWait(on commandBuffer: MTLCommandBuffer) -> Bool {
        guard let metal, let value, canWait(on: commandBuffer.device) else { return false }
        commandBuffer.encodeWaitForEvent(metal.event, value: value)
        return true
    }
    #endif
}

/// A single watcher lives in each pending surface slot. All placed copies
/// share that slot. The scheduled closure owns neither the surface nor the
/// frame so cancellation and supersession release producers immediately.
internal final class DeferredFenceWaiter: Sendable {
    private let poll: @Sendable () throws -> Bool?
    private let finish: @Sendable (String?) -> Void

    init(poll: @escaping @Sendable () throws -> Bool?,
         finish: @escaping @Sendable (String?) -> Void) {
        self.poll = poll
        self.finish = finish
    }

    func start() {
        #if canImport(Dispatch)
        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
            guard let self else { return }
            do {
                guard let ready = try poll() else { return }
                if ready { finish(nil) }
                else { start() }
            } catch {
                finish(String(describing: error))
            }
        }
        #else
        finish("asynchronous frame imports require a dispatch worker")
        #endif
    }
}

extension NativeSurfaceVideoFrame {
    public var producerFence: ProducerFence? {
        switch source {
        case .dmabuf(let frame): return frame.producerFence
        #if os(Android) && canImport(CRuneGL)
        case .hardwareBuffer(let buffer): return buffer.producerFence
        #endif
        #if canImport(CoreVideo) && canImport(IOSurface) && canImport(Metal)
        case .pixelBuffer(let buffer): return buffer.producerFence
        #endif
        #if os(Windows)
        case .shared(let frame): return frame.texture.producerFence
        #endif
        default: return nil
        }
    }
}
