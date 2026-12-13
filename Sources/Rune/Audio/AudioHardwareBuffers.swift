import Foundation

/// Native APIs describe byte strides and variable-length channel lists separately from the raw
/// pointer. Validate the count against the allocation before reading even the first descriptor.
internal enum AudioHardwareBuffers {
    static func byteCount(frames: Int, stride: Int, capacity: Int) -> Int? {
        guard frames >= 0, stride > 0, capacity >= 0 else { return nil }
        let (size, overflow) = frames.multipliedReportingOverflow(by: stride)
        return overflow || size > capacity ? nil : size
    }

    static func channelCount(_ bytes: UnsafeRawBufferPointer, offset: Int, stride: Int) -> UInt16? {
        guard offset >= 4, stride >= 4, offset <= bytes.count, let base = bytes.baseAddress,
              Int(bitPattern: base).isMultiple(of: MemoryLayout<UnsafeRawPointer>.alignment) else { return nil }
        let n = bytes.loadUnaligned(as: UInt32.self)
        guard UInt64(n) <= UInt64((bytes.count - offset) / stride) else { return nil }
        var channels: UInt64 = 0
        for i in 0..<Int(n) {
            let count = bytes.loadUnaligned(fromByteOffset: offset + i * stride, as: UInt32.self)
            channels += UInt64(count)
        }
        return UInt16(clamping: channels)
    }
}

/// Fixed output queue pool. The callback returns a slot once, with the number of frames it
/// actually owned. A slot can also return after a failed enqueue or a queue reset.
internal final class AudioQueuePool<Buffer: Equatable>: @unchecked Sendable {
    private struct Slot {
        let buffer: Buffer
        var frames: Int?
    }
    private let ready = NSCondition()
    private var slots: [Slot] = []
    private var changed = false
    private var inFlight: UInt64 = 0
    private let capacity: Int

    init(capacity: Int) {
        self.capacity = max(0, capacity)
        slots.reserveCapacity(self.capacity)
    }

    @discardableResult
    func register(_ buffer: Buffer) -> Bool {
        ready.withLock {
            guard slots.count < capacity, !slots.contains(where: { $0.buffer == buffer }) else { return false }
            slots.append(Slot(buffer: buffer, frames: nil))
            return true
        }
    }

    var isFull: Bool { ready.withLock { !slots.contains { $0.frames == nil } } }
    var latency: UInt64 { ready.withLock { inFlight } }
    var defaultChanged: Bool { ready.withLock { changed } }

    func invalidate() {
        ready.withLock {
            changed = true
            ready.broadcast()
        }
    }

    func next(reserving frames: Int? = nil) -> Buffer? {
        ready.withLock {
            if !changed && !slots.contains(where: { $0.frames == nil }) {
                _ = ready.wait(until: Date(timeIntervalSinceNow: 0.005))
            }
            guard !changed, let index = slots.firstIndex(where: { $0.frames == nil }) else { return nil }
            if let frames {
                guard frames > 0, UInt64(frames) <= UInt64.max - inFlight else { return nil }
                slots[index].frames = frames
                inFlight += UInt64(frames)
            }
            return slots[index].buffer
        }
    }

    func release(_ buffer: Buffer) {
        ready.withLock {
            guard let index = slots.firstIndex(where: { $0.buffer == buffer }),
                  let count = slots[index].frames else { return }
            inFlight -= min(inFlight, UInt64(count))
            slots[index].frames = nil
            ready.signal()
        }
    }

    func didReset() {
        ready.withLock {
            inFlight = 0
            for i in slots.indices { slots[i].frames = nil }
            ready.broadcast()
        }
    }
}
