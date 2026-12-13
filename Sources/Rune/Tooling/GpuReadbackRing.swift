// crates/rune/src/tooling/record.rs
import Foundation
import RuneRef
#if canImport(Metal)
import Metal
#elseif canImport(CRuneOffscreenGL)
import CRuneGL
#endif

/// One independently reusable staging allocation. Submissions can reuse the
/// color target immediately after encoding the transfer to this slot.
final class GpuReadbackSlot {
    let device: GpuFrameDevice
    let width: Int
    let height: Int
    let format: GpuTextureFormat
    let rowBytes: Int
    #if canImport(Metal)
    let buffer: MTLBuffer
    let padded: Int
    #elseif canImport(CRuneOffscreenGL)
    let buffer: OpaquePointer
    #endif

    init(_ source: GpuFrameTexture) throws {
        device = source.device
        width = source.width
        height = source.height
        format = source.format
        guard width > 0, height > 0, width <= (Int.max / height - 255) / 16 else {
            throw OffscreenRenderError.capture("Invalid GPU recording size")
        }
        rowBytes = width * (format == .rgba16Float ? 8 : 4)
        #if canImport(Metal)
        padded = (rowBytes + 255) & ~255
        guard let staging = device.metalDevice.makeBuffer(length: height * padded, options: .storageModeShared) else {
            throw OffscreenRenderError.capture("Cannot allocate a Metal recording buffer")
        }
        staging.label = "Rune recording readback"
        buffer = staging
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        var error = [CChar](repeating: 0, count: 512)
        guard let allocation = rune_gl_readback_open(device.pass, Int32(width), Int32(height),
                                                      GpuFrameTexture.glFormat(format), &error, 512) else {
            throw GpuFrameDevice.glError(error)
        }
        buffer = allocation
        #else
        throw OffscreenRenderError.unavailable("No GPU recording device")
        #endif
    }

    func copy(_ commands: GpuFrameCommands, source: GpuFrameTexture) throws {
        #if canImport(Metal)
        guard let blit = commands.commandBuffer.makeRuneBlitCommandEncoder() else {
            throw OffscreenRenderError.capture("Cannot encode a Metal recording copy")
        }
        blit.copy(from: source.metalTexture, sourceSlice: 0, sourceLevel: 0,
                  sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
                  sourceSize: MTLSize(width: width, height: height, depth: 1),
                  to: buffer, destinationOffset: 0, destinationBytesPerRow: padded,
                  destinationBytesPerImage: padded * height)
        blit.endEncoding()
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        var error = [CChar](repeating: 0, count: 512)
        guard rune_gl_readback_copy(device.pass, buffer, source.target, &error, 512) != 0 else {
            throw GpuFrameDevice.glError(error)
        }
        #else
        throw OffscreenRenderError.unavailable("No GPU recording device")
        #endif
    }

    func take() throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: rowBytes * height)
        #if canImport(Metal)
        bytes.withUnsafeMutableBytes { dst in
            for y in 0..<height {
                dst.baseAddress!.advanced(by: y * rowBytes).copyMemory(
                    from: buffer.contents().advanced(by: y * padded), byteCount: rowBytes
                )
            }
        }
        return bytes
        #elseif canImport(CRuneOffscreenGL)
        try device.renderer.context.makeCurrent()
        func read(_ dst: UnsafeMutableRawBufferPointer) throws {
            var error = [CChar](repeating: 0, count: 512)
            guard rune_gl_readback_take(device.pass, buffer, dst.baseAddress, dst.count, &error, 512) != 0 else {
                throw GpuFrameDevice.glError(error)
            }
        }
        if format == .rgba16Float {
            // GLES guarantees a float transfer for floating point targets.
            var values = [Float](repeating: 0, count: width * height * 4)
            try values.withUnsafeMutableBytes(read)
            for i in values.indices {
                CapturePixels.put16(f32ToF16Bits(values[i]), into: &bytes, at: i * 2)
            }
        } else {
            try bytes.withUnsafeMutableBytes(read)
            if format == .bgra8Unorm || format == .bgra8UnormSrgb {
                for i in stride(from: 0, to: bytes.count, by: 4) { bytes.swapAt(i, i + 2) }
            }
        }
        return bytes
        #else
        throw OffscreenRenderError.unavailable("No GPU recording device")
        #endif
    }

    #if !canImport(Metal) && canImport(CRuneOffscreenGL)
    deinit {
        do {
            try device.renderer.context.makeCurrent()
            rune_gl_readback_close(device.pass, buffer)
        } catch {
            rune_gl_readback_close(nil, buffer)
        }
    }
    #endif
}

/// Bounded FIFO of submitted texture copies. Only the front fence is polled.
/// A slot cannot be reused until its command has completed and its bytes have
/// been copied out. Resize and color-space changes drain the old queue first.
final class GpuReadbackRing<Tag> {
    let device: GpuFrameDevice
    let width: Int
    let height: Int
    let format: GpuTextureFormat
    let premultiplied: Bool
    private var slots: [GpuReadbackSlot]
    private var next = 0
    private var pending: [(Int, GpuFrameCommands, Tag)] = []

    var count: Int { pending.count }
    var depth: Int { slots.count }

    init(_ source: GpuFrameTexture, premultiplied: Bool = true, depth: Int = 3) throws {
        guard source.usage.contains(.copySrc) else {
            throw ToolingError.invalidArgument("The recording texture requires copySrc usage")
        }
        device = source.device
        width = source.width
        height = source.height
        format = source.format
        self.premultiplied = premultiplied
        slots = try (0..<max(1, depth)).map { _ in try GpuReadbackSlot(source) }
        pending.reserveCapacity(slots.count)
    }

    /// Encode the transfer and submit as a single operation. A failed
    /// submission cannot leave an unsubmitted entry in the completion queue.
    func submit(_ commands: GpuFrameCommands, source: GpuFrameTexture? = nil, tag: Tag,
                beforeCommit: () throws -> Void = {}) throws {
        let source = source ?? commands.target
        guard count < depth, !commands.committed, commands.device === device,
              source.device === device, source.usage.contains(.copySrc),
              source.width == width, source.height == height, source.format == format else {
            throw OffscreenRenderError.capture("Incompatible or full recording queue")
        }
        try slots[next].copy(commands, source: source)
        do {
            // Consumers can append work to the same encoder. Readback must
            // always sample the Rune frame before that consumer mutates it.
            try beforeCommit()
            try commands.commit()
        } catch {
            // GL already enqueued the transfer into this buffer. Discard its
            // allocation and pending bit together on an aborted submission.
            if let replacement = try? GpuReadbackSlot(source) { slots[next] = replacement }
            throw error
        }
        pending.append((next, commands, tag))
        next = (next + 1) % slots.count
    }

    func popRaw(wait: Bool) throws -> (Tag, [UInt8])? {
        guard let (index, commands, tag) = pending.first, try commands.complete(wait: wait) else { return nil }
        let bytes = try slots[index].take()
        pending.removeFirst()
        return (tag, bytes)
    }

    func pop(wait: Bool) throws -> (Tag, Frame)? {
        guard let (tag, raw) = try popRaw(wait: wait) else { return nil }
        var rgba = CapturePixels.decodeRGBA8(raw, format: format, premultiplied: premultiplied)
        if premultiplied && !GpuCapturePlan.isHighDepth(format) {
            let linear = format == .rgba8UnormSrgb || format == .bgra8UnormSrgb
            DragImage.toStraightRGBA(&rgba, bgra: false, srgbTarget: linear)
        }
        return (tag, Frame(width: width, height: height, rgba: rgba))
    }

    func makeRoom() throws -> (Tag, Frame)? { count >= depth ? try pop(wait: true) : nil }

    func ready(_ deliver: (Tag, Frame) throws -> Void) throws {
        while let (tag, frame) = try pop(wait: false) { try deliver(tag, frame) }
    }

    func finish(_ deliver: (Tag, Frame) throws -> Void) throws {
        while let (tag, frame) = try pop(wait: true) { try deliver(tag, frame) }
    }
}
