#if canImport(Metal) && canImport(QuartzCore)
import Foundation
@preconcurrency import Metal

/// The diagnostic redraw goes to a private texture. Both blits are encoded
/// before presenting the retained frame and read back only on GPU completion.
final class MetalLoopPixelCheck: @unchecked Sendable {
    let monitor: LoopPixelMonitor
    private let lock = NSLock()
    private var spare: Slot?
    private var generation: UInt64 = 0

    init(_ monitor: LoopPixelMonitor) { self.monitor = monitor }

    /// Exactly one command buffer owns a slot until its completion handler
    /// returns it. The buffers are CPU readable, never read while in flight.
    final class Slot: @unchecked Sendable {
        let texture: MTLTexture
        let kept: MTLBuffer
        let whole: MTLBuffer
        let rowBytes: Int
        let generation: UInt64

        init?(like source: MTLTexture, generation: UInt64) {
            let w = source.width
            let h = source.height
            guard w > 0, h > 0, w <= (Int.max - 255) / 4 else { return nil }
            let row = (w * 4 + 255) & ~255
            let device = source.device
            guard row <= device.maxBufferLength / h else { return nil }
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: source.pixelFormat, width: w, height: h, mipmapped: false
            )
            desc.storageMode = .private
            desc.usage = [.renderTarget, .shaderRead]
            guard let texture = device.makeTexture(descriptor: desc),
                  let kept = device.makeBuffer(length: row * h, options: .storageModeShared),
                  let whole = device.makeBuffer(length: row * h, options: .storageModeShared) else { return nil }
            self.texture = texture
            self.kept = kept
            self.whole = whole
            self.rowBytes = row
            self.generation = generation
        }

        func difference() -> LoopPixelDifference? {
            LoopPixelDifference.measure(
                kept: UnsafeRawBufferPointer(start: kept.contents(), count: kept.length),
                whole: UnsafeRawBufferPointer(start: whole.contents(), count: whole.length),
                width: texture.width, height: texture.height, rowBytes: rowBytes
            )
        }
    }

    func acquire(_ source: MTLTexture) -> Slot? {
        switch source.pixelFormat {
        case .rgba8Unorm, .rgba8Unorm_srgb, .bgra8Unorm, .bgra8Unorm_srgb: break
        default: return nil
        }
        let (cached, epoch): (Slot?, UInt64) = lock.withLock {
            defer { spare = nil }
            return (spare, generation)
        }
        if let cached,
           cached.texture.device === source.device,
           cached.texture.width == source.width, cached.texture.height == source.height,
           cached.texture.pixelFormat == source.pixelFormat { return cached }
        return Slot(like: source, generation: epoch)
    }

    func encode(_ slot: Slot, kept: MTLTexture, command: MTLCommandBuffer, rects: [SIMD4<UInt32>]) {
        guard let encoder = command.makeRuneBlitCommandEncoder() else { return }
        let size = MTLSize(width: kept.width, height: kept.height, depth: 1)
        func copy(_ texture: MTLTexture, to buffer: MTLBuffer) {
            encoder.copy(
                from: texture, sourceSlice: 0, sourceLevel: 0,
                sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0), sourceSize: size,
                to: buffer, destinationOffset: 0, destinationBytesPerRow: slot.rowBytes,
                destinationBytesPerImage: slot.rowBytes * kept.height
            )
        }
        copy(kept, to: slot.kept)
        copy(slot.texture, to: slot.whole)
        encoder.endEncoding()
        command.addCompletedHandler { [weak self, monitor] completed in
            guard completed.status == .completed, let difference = slot.difference() else { return }
            monitor.record(difference, rects: rects)
            guard let self else { return }
            self.lock.withLock {
                if self.generation == slot.generation && self.spare == nil { self.spare = slot }
            }
        }
    }

    func release() {
        let drop: Slot? = lock.withLock {
            generation &+= 1
            defer { spare = nil }
            return spare
        }
        withExtendedLifetime(drop) {}
    }
}
#endif
