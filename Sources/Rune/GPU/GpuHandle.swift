import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// What a `GpuHandle` lends: a Rune GPU's device, command queue, and loss tracker
/// (`crates/rune/src/compose.rs::Lease`, `#2990`).
///
/// The owning host (`WarmedGpuHandle` or `MetalRenderer`) holds the strong reference;
/// `GpuHandle` holds only a weak reference so worker threads never keep a lost or dropped
/// GPU device alive after Rune releases it.
public final class GpuLease: @unchecked Sendable {
    #if canImport(Metal)
    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue
    public let errorScopes = GpuErrorScopeStack()
    #if canImport(QuartzCore)
    private let pipelineOwner: DevicePipelineGuard
    #endif
    #endif
    public let tracker: GpuDeviceTracker

    #if canImport(Metal)
    public let limits: GpuDeviceLimits

    public init(device: MTLDevice, commandQueue: MTLCommandQueue, tracker: GpuDeviceTracker,
                limits: GpuDeviceLimits? = nil) {
        self.device = device
        self.commandQueue = commandQueue
        self.tracker = tracker
        self.limits = limits ?? GpuLimits.required(adapter: .metal(device))
        #if canImport(QuartzCore)
        pipelineOwner = ShaderLibraryCache.register(on: device)
        tracker.installPipelineOwner(pipelineOwner)
        #endif
        errorScopes.setUncapturedErrorHandler { [weak tracker] error in
            tracker?.driverError(kind: error.filter.rawValue, message: error.description)
        }
    }
    #else
    public init(tracker: GpuDeviceTracker = GpuDeviceTracker()) {
        self.tracker = tracker
    }
    #endif
}

private final class WeakGpuLease: @unchecked Sendable {
    private weak var lease: GpuLease?

    init(_ lease: GpuLease?) {
        self.lease = lease
    }

    func upgrade() -> GpuLease? {
        lease
    }
}

/// Rune's device and queue for work off the frame (`rune::compose::GpuHandle`, `#2990`).
///
/// Worker threads can upload buffers and textures and build compute/render pipelines ahead of the
/// compositor that draws with them. Take a handle from `CompositorFrame.gpuHandle()` whenever
/// `CompositorFrame.deviceKey` changes, or on macOS before the first frame from `prewarmGpuWith`.
///
/// - **Borrow, don't keep**: `with` lends the Metal device and command queue for one closure.
///   Keep the buffers/textures/pipelines you create, not strong references to the device or queue.
/// - **Weak lifetime**: holds the GPU weakly. Once the device is lost or Rune lets it go,
///   `isLost` turns `true` and `with` returns `nil`.
public struct GpuHandle: Sendable, CustomDebugStringConvertible {
    private let weakLease: WeakGpuLease
    private let tracker: GpuDeviceTracker

    /// The `CompositorFrame.deviceKey` of the frames this device draws.
    public let key: DeviceKey
    public let limits: GpuDeviceLimits

    public init(lease: GpuLease?, tracker: GpuDeviceTracker, key: DeviceKey, limits: GpuDeviceLimits? = nil) {
        self.weakLease = WeakGpuLease(lease)
        self.tracker = tracker
        self.key = key
        #if canImport(Metal)
        self.limits = limits ?? lease?.limits ?? .defaults
        #else
        self.limits = limits ?? .defaults
        #endif
    }

    /// Creates a handle whose lease has already been dropped (useful for tests).
    public static func detached(key: DeviceKey = DeviceKey.next(), lost: Bool = false) -> GpuHandle {
        let tracker = GpuDeviceTracker()
        if lost {
            tracker.markCleanDrop()
        }
        return GpuHandle(lease: nil, tracker: tracker, key: key)
    }

    /// Whether the device was lost or Rune let it go: drop resources created on it.
    public var isLost: Bool {
        if tracker.isLost { return true }
        guard let lease = weakLease.upgrade() else { return true }
        return lease.tracker.isLost
    }

    #if canImport(Metal)
    /// Runs `body` with the Metal device and command queue, or returns `nil` once `isLost`.
    /// The lease stays alive for the duration of `body` even if Rune releases the GPU concurrently.
    public func with<R>(_ body: (MTLDevice, MTLCommandQueue) throws -> R) rethrows -> R? {
        if tracker.isLost { return nil }
        guard let lease = weakLease.upgrade(), !lease.tracker.isLost else { return nil }
        return try body(lease.device, lease.commandQueue)
    }

    /// Lend a thread-confined recording queue with the window device's
    /// error scopes. Submit and poll within the lease to receive completion
    /// callbacks. Destroying this local queue does not destroy the host GPU.
    public func withUploadQueue<R>(_ body: (MetalUploadQueue) throws -> R) rethrows -> R? {
        guard !tracker.isLost, let lease = weakLease.upgrade(), !lease.tracker.isLost else { return nil }
        let uploads = MetalUploadQueue(lease.commandQueue, scopes: lease.errorScopes)
        uploads.retirement.setDeviceLostCallback { [weak owner = lease.tracker] reason, message in
            if reason != .destroyed { owner?.driverLost(reason, message: message) }
        }
        return try withExtendedLifetime(lease) { try body(uploads) }
    }
    #elseif canImport(CRuneGL)
    /// Resolves GL functions only during a compositor or warm-up callback
    /// for this exact device. A stale or off-thread handle returns nil.
    public func withOpenGL<R>(_ body: (OpenGLCompositorTarget.ProcResolver) throws -> R) rethrows -> R? {
        guard !tracker.isLost, let access = OpenGLDeviceAccess.current, access.handle.key == key,
              let lease = weakLease.upgrade(), lease === access.lease, !lease.tracker.isLost else { return nil }
        return try body(access.resolve)
    }
    #endif

    public var debugDescription: String {
        "GpuHandle(key: \(key.rawValue), lost: \(isLost))"
    }
}

extension CompositorFrame {
    /// A handle to this frame's device and queue for worker threads (`Frame::gpu_handle`, `#2990`),
    /// when the renderer belongs to a Rune host; `nil` when no host GPU lease is attached.
    public func gpuHandle() -> GpuHandle? {
        guard isActiveFrame else { return nil }
        #if canImport(Metal) && canImport(QuartzCore)
        return renderer?.gpuHandle()
        #elseif canImport(CRuneGL)
        guard openGL != nil, let handle = OpenGLDeviceAccess.current?.handle,
              handle.key == deviceKey, !handle.isLost else { return nil }
        return handle
        #else
        return nil
        #endif
    }
}

/// Starts prewarming the GPU on macOS so the first window opens faster (`rune::prewarm_gpu`).
public func prewarmGpu() {
    #if os(macOS) && canImport(Metal)
    WarmGpuCoordinator.shared.slot.start(emitEvents: true)
    #endif
}

/// Calls `prewarmGpu()` and runs `prepare` on a dedicated thread with a `GpuHandle` to the
/// prewarmed device as soon as it exists (`rune::prewarm_gpu_with`, `#2991`).
///
/// Called after the prewarmed device already exists, `prepare` runs immediately on its own thread.
/// The handle's `key` matches `CompositorFrame.deviceKey` / `CompositorFrame.gpuHandle()?.key`
/// when the first window adopts the prewarmed device. If the window does not adopt it (for
/// instance, mismatched display GPU), the prewarmed device is dropped and the handle reports
/// `isLost == true`. On non-macOS platforms, `prepare` never runs.
public func prewarmGpuWith(_ prepare: @escaping @Sendable (GpuHandle) -> Void) {
    #if os(macOS) && canImport(Metal)
    PrewarmPrepared.shared.add(prepare)
    WarmGpuCoordinator.shared.slot.start(emitEvents: true)
    #else
    _ = prepare
    #endif
}
