import Foundation

#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Constants matching `crates/rune/src/render/gpu_loss.rs`.
public enum GpuLossConstants {
    public static let printedLimit: Int = 16
}

/// Tracks device loss and bounded uncaptured GPU errors (`crates/rune/src/render/gpu_loss.rs`).
public final class GpuDeviceTracker: @unchecked Sendable {
    let callbacks = GpuLossCallbacks()
    private let lock = NSLock()
    private var lossCallback = MetalDeviceLostState()
    private var errorCallback: (@Sendable (String) -> Void)?
    private var surfaceErrorPolicy = false
    private var lost: Bool = false
    private weak var pipelineOwner: DevicePipelineGuard?
    private weak var imageOwner: ImageUploadGuard?

    #if canImport(Metal)
    private let imageRegistration = NSLock()

    /// Sibling surfaces on a shared lease use one upload queue. Worker
    /// creation queries the loss state, so keep registration off that lock.
    func imageOwnerForDevice(_ key: UInt64, limit: UInt32, writer: any ImageTextureWriter) -> ImageUploadGuard {
        imageRegistration.withLock {
            if let current = lock.withLock({ imageOwner }), current.deviceKey == key { return current }
            let owner = ImageUploadGuard(deviceKey: key, maxTextureDim: limit, tracker: self, writer: writer)
            installImageOwner(owner)
            return owner
        }
    }
    #endif

    func installImageOwner(_ owner: ImageUploadGuard) {
        let alreadyLost = lock.withLock {
            imageOwner = owner
            return lost
        }
        if alreadyLost { owner.evict() }
    }

    func installPipelineOwner(_ owner: DevicePipelineGuard) {
        let alreadyLost = lock.withLock {
            pipelineOwner = owner
            return lost
        }
        if alreadyLost { owner.evict() }
    }

    private func evictPipelines() {
        let owners = lock.withLock { (pipelineOwner, imageOwner) }
        owners.0?.evict()
        owners.1?.evict()
    }

    private var lostReason: String?
    private var totalErrors: Int = 0
    private var printedErrors: Int = 0
    private var printedMessages: Set<Data> = []
    private var mutedNoticeEmitted: Bool = false
    private var lastMessage: String?

    #if canImport(Metal)
    public let device: MTLDevice?

    public init(device: MTLDevice? = nil) {
        self.device = device
        restoreDeviceCallbacks()
    }
    #else
    public init() { restoreDeviceCallbacks() }
    #endif

    /// An embedded engine may temporarily install its own handlers on the
    /// device. Restoring ownership keeps the existing deduplication budget
    /// and the device's original terminal and recovery subscribers.
    public func setDeviceLostCallback(_ callback: @escaping @Sendable (GpuDeviceLostReason, String) -> Void) {
        let slot = lock.withLock { lossCallback }
        slot.setCallback(callback)
    }

    public func setUncapturedErrorCallback(_ callback: @escaping @Sendable (String) -> Void) {
        let previous = lock.withLock {
            let old = errorCallback
            errorCallback = callback
            return old
        }
        withExtendedLifetime(previous) {}
    }

    public func restoreDeviceCallbacks() {
        let (slot, previous) = lock.withLock {
            let old = errorCallback
            errorCallback = nil
            return (lossCallback, old)
        }
        slot.setCallback { [weak self] _, message in self?.markLost(reason: message) }
        withExtendedLifetime(previous) {}
    }

    func installSurfaceErrorPolicy() { lock.withLock { surfaceErrorPolicy = true } }
    var hasSurfaceErrorPolicy: Bool { lock.withLock { surfaceErrorPolicy } }
    var errorGeneration: UInt64 { lock.withLock { UInt64(truncatingIfNeeded: totalErrors) } }

    func driverLost(_ reason: GpuDeviceLostReason, message: String) {
        let slot = lock.withLock { lossCallback }
        slot.markLost(reason: reason, message: message)
    }

    func driverError(kind: String, message: String, fatal: Bool = false) {
        let (callback, surface) = lock.withLock { (errorCallback, surfaceErrorPolicy) }
        if fatal { driverLost(.unknown, message: message) }
        if let callback {
            callback(message)
        } else {
            recordUncapturedError(kind: kind, message: message, emitToStderr: surface)
        }
    }

    /// Whether the tracked GPU device has experienced a fatal/lost condition.
    public var isLost: Bool {
        lock.lock()
        defer { lock.unlock() }
        return lost
    }

    /// Total uncaptured GPU errors observed on this tracker.
    public var uncapturedErrorCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalErrors
    }

    /// Number of uncaptured errors actually printed (capped at `GpuLossConstants.printedLimit = 16`).
    public var printedErrorCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return printedErrors
    }

    /// Whether further error printing has been muted after hitting `printedLimit`.
    public var isMuted: Bool {
        lock.lock()
        defer { lock.unlock() }
        return mutedNoticeEmitted
    }

    /// Most recent error description recorded on this tracker.
    public var lastErrorDescription: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastMessage
    }

    /// Reason recorded when `markLost(reason:)` was triggered.
    public var lossReason: String? {
        lock.lock()
        defer { lock.unlock() }
        return lostReason
    }

    /// Marks the device as lost (idempotent).
    public func markLost(reason: String? = nil) {
        markLost(reason: reason, removed: false)
    }

    /// A host intentionally released this lease. Existing handles become
    /// invalid, while clean teardown stays silent for observers.
    func markCleanDrop() {
        lock.withLock {
            if !lost { lost = true; lostReason = "detached" }
        }
    }

    static func reportDeviceLost(_ reason: String?, removed: Bool = false) {
        Diagnostic.emit(.gpu, .error, .gpuDeviceLost, message: {
            let text = "the GPU device was lost (\(removed ? "Removed" : "Unknown"))"
            guard let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return text }
            return text + ": " + reason
        }())
    }

    func markLost(reason: String?, removed: Bool) {
        lock.lock()
        let first = !lost
        if !lost {
            lost = true
            lostReason = reason
        }
        lock.unlock()
        if first {
            evictPipelines()
            callbacks.notify(removed ? .deviceRemoved : .deviceLost, message: reason ?? TerminalLoss.defaultLostReason)
            Self.reportDeviceLost(reason, removed: removed)
        }
    }

    /// Records an uncaptured GPU error with bounded logging (`printedLimit = 16`).
    /// Returns `true` if this error was within the printed cap.
    @discardableResult
    public func recordUncapturedError(
        kind: String = "metal",
        message: String,
        marksLost: Bool = false,
        emitToStderr: Bool = false
    ) -> Bool {
        lock.lock()
        totalErrors &+= 1
        lastMessage = message
        let firstLoss = marksLost && !lost
        if firstLoss {
            lost = true
            lostReason = message
        }

        let printed: Bool
        var emitLine: String?
        let key = Data(message.utf8)
        if mutedNoticeEmitted || printedMessages.contains(key) {
            printed = false
        } else if printedErrors < GpuLossConstants.printedLimit {
            printedMessages.insert(key)
            printedErrors += 1
            printed = true
            if emitToStderr {
                emitLine = "rune: uncaptured \(kind) GPU error (\(printedErrors)/\(GpuLossConstants.printedLimit)): \(message)\n"
            }
        } else {
            printed = false
            if !mutedNoticeEmitted {
                mutedNoticeEmitted = true
                if emitToStderr {
                    emitLine = "rune: further uncaptured GPU errors muted (lost=\(lost))\n"
                }
            }
        }
        lock.unlock()

        if firstLoss { evictPipelines() }
        callbacks.notify(marksLost ? .deviceLost : .uncapturedError, message: message)
        if firstLoss { Self.reportDeviceLost(message) }
        Diagnostic.emit(.gpu, .error, .gpuUncapturedError,
                        message: "a GPU error went uncaptured: \(message)")
        if let emitLine {
            RuneStandardIO.error(emitLine)
        }
        return printed
    }

    #if canImport(Metal)
    /// Attaches a completion handler to `commandBuffer` to capture command buffer execution failures and device-loss codes.
    public func attach(to commandBuffer: MTLCommandBuffer) {
        commandBuffer.addCompletedHandler { [weak self] buf in
            guard let self, let err = buf.error else { return }
            let nsErr = err as NSError
            let fatal: Bool
            if nsErr.domain == MTLCommandBufferErrorDomain,
               let code = MTLCommandBufferError.Code(rawValue: UInt(nsErr.code)) {
                switch code {
                case .internal, .timeout, .pageFault, .blacklisted, .notPermitted, .outOfMemory, .accessRevoked:
                    fatal = true
                default:
                    fatal = false
                }
            } else {
                fatal = false
            }
            self.driverError(
                kind: "commandBuffer(\(nsErr.code))",
                message: nsErr.localizedDescription,
                fatal: fatal
            )
        }
    }
    #endif

    /// Resets tracker state (for tests).
    public func resetForTesting() {
        lock.lock()
        let previous = lossCallback
        lossCallback = MetalDeviceLostState()
        surfaceErrorPolicy = false
        lost = false
        lostReason = nil
        totalErrors = 0
        printedErrors = 0
        printedMessages.removeAll()
        mutedNoticeEmitted = false
        lastMessage = nil
        lock.unlock()
        restoreDeviceCallbacks()
        withExtendedLifetime(previous) {}
    }
}
