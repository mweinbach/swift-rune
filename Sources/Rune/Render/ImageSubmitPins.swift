import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// A submission can be split into several passes or follow an explicit upload. A head
/// stays pinned while *any* of those passes is being handed to its command queue.
public final class PlainSubmitPinGuard: @unchecked Sendable {
    private final class Owners: @unchecked Sendable {
        private let lock = NSLock()
        private var uses: [UInt64: Int] = [:]

        func take(_ id: UInt64) {
            lock.withLock {
                uses[id, default: 0] += 1
                // The atlas may have acquired additional heads since the last pass.
                ImageResidency.pinAtlasForSubmit(id)
            }
        }

        func drop(_ id: UInt64) {
            lock.withLock {
                guard let n = uses[id] else { return }
                if n > 1 {
                    uses[id] = n - 1
                } else {
                    uses[id] = nil
                    ImageResidency.unpinAtlasAfterSubmit(id)
                }
            }
        }
    }

    private static let owners = Owners()
    private let id: UInt64
    #if DEBUG
    private let coordinator = ImageResidency.testCoordinator
    #endif

    init?(atlasID: UInt64?) {
        guard let atlasID, ImageResidency.gpuBudgetActive() else { return nil }
        id = atlasID
        Self.owners.take(id)
    }

    deinit {
        #if DEBUG
        ImageResidency.$testCoordinator.withValue(coordinator) { Self.owners.drop(id) }
        #else
        Self.owners.drop(id)
        #endif
    }
}

extension RenderFrame {
    internal func pinImagesForSubmit() -> PlainSubmitPinGuard? {
        PlainSubmitPinGuard(atlasID: imageAtlasID)
    }

    #if canImport(Metal)
    /// A caller-supplied command buffer can be committed after draw() returns. Keep
    /// its pins until it is scheduled. Abandoning a buffer releases the callback too.
    internal func pinImagesForSubmit(_ commandBuffer: MTLCommandBuffer) {
        guard let pin = pinImagesForSubmit() else { return }
        commandBuffer.addScheduledHandler { _ in withExtendedLifetime(pin) {} }
    }
    #endif
}
