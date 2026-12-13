import Foundation
#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Byte alignment required for 2D texture-to-buffer row copies (`256` bytes, matching
/// `wgpu::COPY_BYTES_PER_ROW_ALIGNMENT` and `Staging.rowAlign`).
public let copyBytesPerRowAlignment: UInt32 = UInt32(Staging.rowAlign)

/// Row stride in bytes for a texture copy of `width` pixels at `bytesPerPixel` bytes each,
/// rounded up to `copyBytesPerRowAlignment` (`256` bytes). A stride past `UInt32.max` saturates
/// to the largest aligned `UInt32`, which no texture copy fits in.
@inline(__always)
public func paddedRowBytes(width: UInt32, bytesPerPixel: UInt32) -> UInt32 {
    let align = UInt64(copyBytesPerRowAlignment)
    let raw = UInt64(width) * UInt64(bytesPerPixel)
    let (q, r) = raw.quotientAndRemainder(dividingBy: align)
    let padded = (q + (r == 0 ? 0 : 1)) * align
    let maxAligned = (UInt64(UInt32.max) / align) * align
    return padded > maxAligned ? UInt32(maxAligned) : UInt32(padded)
}

/// Copies `height` tightly packed rows of `rowBytes` bytes each out of `data`, whose rows are
/// `paddedRow` bytes apart. Stops at the first row `data` doesn't hold whole.
public func unpadRows(_ data: UnsafeRawBufferPointer, rowBytes: Int, height: UInt32, paddedRow: UInt32) -> [UInt8] {
    guard height > 0, rowBytes > 0, let srcBase = data.baseAddress else {
        return []
    }
    let rowBytesU64 = UInt64(rowBytes)
    let strideU64 = UInt64(paddedRow)
    let dataCountU64 = UInt64(data.count)
    let (totalNeeded, totalOverflow) = rowBytesU64.multipliedReportingOverflow(by: UInt64(height))
    let reserveCount = totalOverflow ? data.count : Int(min(totalNeeded, dataCountU64))
    var out: [UInt8] = []
    out.reserveCapacity(reserveCount)
    for y in UInt64(0)..<UInt64(height) {
        let (start, mulOverflow) = y.multipliedReportingOverflow(by: strideU64)
        if mulOverflow { break }
        let (end, addOverflow) = start.addingReportingOverflow(rowBytesU64)
        if addOverflow || end > dataCountU64 { break }
        let slice = UnsafeRawBufferPointer(start: srcBase.advanced(by: Int(start)), count: rowBytes)
        out.append(contentsOf: slice)
    }
    return out
}

/// Copies `height` tightly packed rows of `rowBytes` bytes each out of `data`, whose rows are
/// `paddedRow` bytes apart. Stops at the first row `data` doesn't hold whole.
public func unpadRows(_ data: [UInt8], rowBytes: Int, height: UInt32, paddedRow: UInt32) -> [UInt8] {
    data.withUnsafeBytes { raw in
        unpadRows(raw, rowBytes: rowBytes, height: height, paddedRow: paddedRow)
    }
}

@inline(__always)
internal func nextPowerOfTwoCount(_ value: Int) -> Int {
    if value <= 1 { return 1 }
    let maxPow2 = 1 << (Int.bitWidth - 2)
    if value > maxPow2 {
        return value
    }
    var v = UInt(value - 1)
    v |= v >> 1
    v |= v >> 2
    v |= v >> 4
    v |= v >> 8
    v |= v >> 16
    if MemoryLayout<UInt>.size == 8 {
        v |= v >> 32
    }
    return Int(v + 1)
}

/// Keep small buffers in power-of-two buckets. Large allocations use a 1.5×
/// step, aligned to a multiple of 256 items and at least 32 KiB per step.
package func grownBufferCapacity(current: Int, count: Int, stride: Int) -> Int {
    guard stride > 0, count > 0, count < Int.max / stride,
          count <= 1 << (Int.bitWidth - 2) else { return count }
    let power = nextPowerOfTwoCount(count)
    let ceiling = min(power, Int.max / stride)
    let large = current > ((512 << 10) - 1) / stride
    if !large && power <= (1 << 20) / stride { return ceiling }

    let quantum = (((32 << 10) - 1) / stride / 256 + 1) * 256
    func aligned(_ capacity: Int) -> Int {
        let addition = (quantum - capacity % quantum) % quantum
        return capacity > ceiling - addition ? ceiling : capacity + addition
    }
    if !large {
        let mid = aligned(power / 2 + power / 4)
        return count <= mid ? mid : ceiling
    }
    var capacity = current
    while capacity < count {
        let step = max(capacity / 2, 1)
        guard capacity <= ceiling - step else { return ceiling }
        capacity = aligned(capacity + step)
    }
    return min(capacity, ceiling)
}

#if canImport(Metal)
/// A non-generic growable Metal buffer holding fixed-stride items.
///
/// Mirrors `rune_staging::GrowBuffer`: on the steady path `ensure` is a single comparison and
/// allocates nothing. When it returns `true`, the underlying `MTLBuffer` was replaced and
/// callers must rebind or rewrite.
public struct GrowBuffer: @unchecked Sendable {
    public private(set) var buffer: MTLBuffer
    public let label: String
    public let options: MTLResourceOptions
    public let stride: Int
    public let minBytes: Int
    public private(set) var capacity: Int
    /// `true` when the most recent growth requested a byte size the Metal device refused.
    public private(set) var allocationFailed: Bool = false
    private var cooldown = BufferCooldown()
    internal var cooldownState: BufferCooldown.State { cooldown.state }

    /// Allocates a buffer for `initialCapacity` items of `stride` bytes, floored to `minBytes`.
    public init(
        device: MTLDevice,
        label: String,
        options: MTLResourceOptions = .storageModeShared,
        stride: Int,
        initialCapacity: Int,
        minBytes: Int = 0
    ) {
        let cap = max(initialCapacity, 0)
        self.label = label
        self.options = options
        self.stride = max(stride, 1)
        self.minBytes = max(minBytes, 0)
        self.capacity = cap
        guard let buf = Self.tryAlloc(
            device: device,
            label: label,
            options: options,
            stride: self.stride,
            capacity: cap,
            minBytes: self.minBytes
        ) else {
            let length = Self.saturatedByteLength(capacity: cap, stride: self.stride, minBytes: self.minBytes)
            fatalError("GrowBuffer failed to allocate \(length)-byte Metal buffer '\(label)'")
        }
        self.buffer = buf
    }

    /// Ensures room for at least `count` items. Returns `true` if growth was triggered
    /// using size-aware growth. If the saturated byte size exceeds what the device can
    /// allocate, `allocationFailed` becomes `true` and the previous backing buffer stays intact.
    @inline(__always)
    public mutating func ensure(device: MTLDevice, count: Int) -> Bool {
        if count > capacity {
            return reallocate(device: device, capacity: grownBufferCapacity(
                current: capacity, count: count, stride: stride))
        }
        if let target = cooldown.demand(
            count: count, currentBytes: byteLength, stride: stride, allocationFloor: minBytes
        ) {
            return reallocate(device: device, capacity: target)
        }
        return false
    }

    /// Reclaim excessive capacity at a trim point. A replacement invalidates
    /// the binding and its contents. A live buffer at roughly double demand
    /// is instead shrunk on the next ensure after four quiet trim ticks.
    @discardableResult
    public mutating func shrinkIfOversized(device: MTLDevice, usedBytes: Int, minBytes: Int) -> Bool {
        guard let target = cooldown.trim(currentBytes: byteLength, usedBytes: usedBytes, minBytes: minBytes,
                                         allocationFloor: self.minBytes, stride: stride) else { return false }
        return reallocate(device: device, capacity: target)
    }

    private mutating func reallocate(device: MTLDevice, capacity target: Int) -> Bool {
        guard let buf = Self.tryAlloc(
            device: device, label: label, options: options, stride: stride, capacity: target, minBytes: minBytes
        ) else {
            allocationFailed = true
            return false
        }
        capacity = target
        buffer = buf
        allocationFailed = false
        cooldown.reallocated()
        return true
    }

    internal static func saturatedByteLength(capacity: Int, stride: Int, minBytes: Int) -> Int {
        let (prod, overflow) = capacity.multipliedReportingOverflow(by: stride)
        let bytes = overflow ? Int.max : prod
        return max(max(bytes, minBytes), 1)
    }

    private static func tryAlloc(
        device: MTLDevice,
        label: String,
        options: MTLResourceOptions,
        stride: Int,
        capacity: Int,
        minBytes: Int
    ) -> MTLBuffer? {
        let length = saturatedByteLength(capacity: capacity, stride: stride, minBytes: minBytes)
        guard let buf = device.makeBuffer(length: length, options: options) else {
            return nil
        }
        buf.label = label
        return buf
    }

    /// Byte length of the currently allocated backing `MTLBuffer`.
    @inline(__always)
    public var byteLength: Int {
        buffer.length
    }
}

/// A reusable CPU-readable shared Metal buffer sized to read back a 2D texture (`rune_staging::Readback`).
public struct Readback: @unchecked Sendable {
    public let buffer: MTLBuffer
    public let width: UInt32
    public let height: UInt32
    public let bytesPerPixel: UInt32
    public let paddedRow: UInt32

    public init(
        device: MTLDevice,
        label: String = "readback",
        width: UInt32,
        height: UInt32,
        bytesPerPixel: UInt32
    ) {
        let padded = paddedRowBytes(width: width, bytesPerPixel: bytesPerPixel)
        let totalBytes = max(Int(padded) * Int(height), 1)
        guard let buf = device.makeBuffer(length: totalBytes, options: .storageModeShared) else {
            fatalError("Readback failed to allocate \(totalBytes)-byte Metal buffer '\(label)'")
        }
        buf.label = label
        self.buffer = buf
        self.width = width
        self.height = height
        self.bytesPerPixel = bytesPerPixel
        self.paddedRow = padded
    }

    /// Unpadded row width in bytes (`width * bytesPerPixel`).
    @inline(__always)
    public var rowBytes: Int {
        Int(clamping: UInt64(width) * UInt64(bytesPerPixel))
    }

    /// Records a blit copy of `texture`'s mip 0 from `(0, 0, 0)` into this readback buffer.
    public func copyFrom(commandBuffer: MTLCommandBuffer, texture: MTLTexture) {
        copyFrom(commandBuffer: commandBuffer, texture: texture, origin: MTLOrigin(x: 0, y: 0, z: 0))
    }

    /// Records a blit copy of `texture`'s mip 0 starting at `origin` into this readback buffer.
    public func copyFrom(commandBuffer: MTLCommandBuffer, texture: MTLTexture, origin: MTLOrigin) {
        guard width > 0, height > 0, let blit = commandBuffer.makeRuneBlitCommandEncoder() else { return }
        copyFrom(blitEncoder: blit, texture: texture, origin: origin)
        blit.endEncoding()
    }

    /// Records a blit copy of `texture`'s mip 0 starting at `origin` into an active blit encoder.
    public func copyFrom(
        blitEncoder: MTLBlitCommandEncoder,
        texture: MTLTexture,
        origin: MTLOrigin = MTLOrigin(x: 0, y: 0, z: 0)
    ) {
        guard width > 0, height > 0 else { return }
        let stride = Int(paddedRow)
        blitEncoder.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: origin,
            sourceSize: MTLSize(width: Int(width), height: Int(height), depth: 1),
            to: buffer,
            destinationOffset: 0,
            destinationBytesPerRow: stride,
            destinationBytesPerImage: stride * Int(height)
        )
    }

    /// Unpads pixels out of the shared readback buffer, returning `nil` if the buffer is too small.
    public func tryTakeMapped() -> [UInt8]? {
        let needed = Int(paddedRow) * Int(height)
        guard needed <= buffer.length else { return nil }
        let span = UnsafeRawBufferPointer(start: buffer.contents(), count: needed)
        return unpadRows(span, rowBytes: rowBytes, height: height, paddedRow: paddedRow)
    }

    /// Unpads pixels out of the shared readback buffer.
    public func takeMapped() -> [UInt8] {
        guard let pixels = tryTakeMapped() else {
            fatalError("Readback buffer length \(buffer.length) smaller than \(Int(paddedRow) * Int(height))")
        }
        return pixels
    }

    /// Waits for `commandBuffer` to finish executing via `Health.poll` and returns unpadded pixels,
    /// or `nil` if the device is lost or polling/mapping fails.
    public func tryRead(commandBuffer: MTLCommandBuffer) -> [UInt8]? {
        guard waitReadback(commandBuffer) else { return nil }
        return tryTakeMapped()
    }

    /// Waits for `commandBuffer` to finish executing via `Health.poll` and returns unpadded pixels.
    public func read(commandBuffer: MTLCommandBuffer) -> [UInt8] {
        precondition(waitReadback(commandBuffer), "poll: the GPU device is lost")
        return takeMapped()
    }
}

/// Waits for the command buffer's work; `false` on a lost or removed device (`Health.poll`).
private func waitReadback(_ commandBuffer: MTLCommandBuffer) -> Bool {
    if case .success = Health.poll(commandBuffer: commandBuffer, mode: .waitIndefinitely) {
        return true
    }
    return false
}
#endif
