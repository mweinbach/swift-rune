#if canImport(Metal)
import Foundation
@preconcurrency import Metal

/// Count successful creations, including blits used only for resolves or clears.
package enum MetalEncoderCount {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var total: UInt64 = 0
    private nonisolated(unsafe) static var perDevice = [UInt64: UInt64]()

    package static func count(on device: MTLDevice? = nil) -> UInt64 {
        lock.withLock {
            if let device { return perDevice[device.registryID] ?? 0 }
            return total
        }
    }

    package static func record(_ encoder: MTLBlitCommandEncoder?) -> MTLBlitCommandEncoder? {
        guard let encoder else { return nil }
        let key = encoder.device.registryID
        lock.withLock {
            total &+= 1
            perDevice[key, default: 0] &+= 1
        }
        return encoder
    }
}

extension MTLCommandBuffer {
    func makeRuneBlitCommandEncoder() -> MTLBlitCommandEncoder? {
        MetalEncoderCount.record(makeBlitCommandEncoder())
    }
}
#endif
