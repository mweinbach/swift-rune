import Foundation

/// Upload receipts are scoped to the current device and error generation.
/// A failed submission cannot validate a newer command using the same slot.
struct LayerDescriptorContext: Sendable, Equatable {
    var lostGeneration: UInt64 = 0
    var errorGeneration: UInt64 = 0
    var deviceLost = false
}

/// The owner thread stages values while command completions can arrive on
/// any thread. Identical concurrent uploads may confirm one another. A
/// conflicting late writer invalidates confirmation until a fresh submit.
private final class LayerDescriptorSync: @unchecked Sendable {
    private let lock = NSLock()
    private var outstanding = 0
    private var matching = 0
    private var current: UInt32 = 0
    private var sequence: UInt32 = 0
    private var submittedEpoch: UInt32 = 0
    private var requiredSequence: UInt32 = 0
    private var completedSequence: UInt32 = 0

    func ready(_ epoch: UInt32, requireCompletion: Bool) -> Bool {
        lock.withLock {
            epoch != 0 && epoch == current && epoch == submittedEpoch &&
            outstanding == matching && requiredSequence != 0 &&
            (!requireCompletion || completedSequence >= requiredSequence)
        }
    }

    func stage(_ epoch: UInt32) {
        lock.withLock {
            outstanding += 1
            matching = current == epoch ? matching + 1 : 1
            current = epoch
        }
    }

    func invalidate() {
        lock.withLock {
            requiredSequence = 0
            submittedEpoch = 0
        }
    }

    func submit(_ epoch: UInt32) -> UInt32 {
        lock.withLock {
            guard sequence < .max else {
                submittedEpoch = 0
                requiredSequence = 0
                return 0
            }
            sequence += 1
            if submittedEpoch != epoch || requiredSequence == 0 {
                requiredSequence = sequence
                submittedEpoch = epoch
            }
            return sequence
        }
    }

    func finish(_ epoch: UInt32, completed: UInt32) {
        lock.withLock {
            if completed != 0 {
                if submittedEpoch == epoch {
                    completedSequence = max(completedSequence, completed)
                } else {
                    requiredSequence = 0
                    submittedEpoch = 0
                }
            }
            if current == epoch { matching -= 1 }
            outstanding -= 1
        }
    }
}

private struct LayerDescriptorWrite: Sendable {
    var sync: LayerDescriptorSync
    var epoch: UInt32
    var sequence: UInt32 = 0
}

/// Held by the concrete command, so completion of an unrelated command
/// on the same queue cannot vouch for these uploads.
final class LayerDescriptorBatch: @unchecked Sendable {
    private let lock = NSLock()
    private var writes: [LayerDescriptorWrite]

    fileprivate init(taking entries: inout [LayerDescriptorWrite]) {
        self.writes = []
        swap(&self.writes, &entries)
        for i in self.writes.indices {
            let item = self.writes[i]
            self.writes[i].sequence = item.sync.submit(item.epoch)
        }
    }

    func complete() {
        let done = lock.withLock {
            let batch = writes
            writes = []
            return batch
        }
        for write in done { write.sync.finish(write.epoch, completed: write.sequence) }
    }

    deinit {
        for write in writes { write.sync.finish(write.epoch, completed: 0) }
    }
}

/// Serial staging side. The renderer detaches a batch only after the
/// contiguous descriptor writes have reached their destination buffers.
final class LayerDescriptorCommit {
    private var pending: [LayerDescriptorWrite] = []
    private(set) var writes: UInt64 = 0
    private(set) var skips: UInt64 = 0
    var hasPending: Bool { !pending.isEmpty }

    func note(wrote: Bool) {
        if wrote { writes &+= 1 } else { skips &+= 1 }
    }

    fileprivate func append(_ sync: LayerDescriptorSync, epoch: UInt32) {
        sync.stage(epoch)
        pending.append(LayerDescriptorWrite(sync: sync, epoch: epoch))
    }

    func takePending() -> LayerDescriptorBatch? {
        guard !pending.isEmpty else { return nil }
        return LayerDescriptorBatch(taking: &pending)
    }

    deinit {
        for write in pending { write.sync.finish(write.epoch, completed: 0) }
    }
}

struct LayerDescriptorMeta {
    private enum State: UInt8 { case empty, valid, invalid }
    private var lostGeneration: UInt64 = 0
    private var errorGeneration: UInt64 = 0
    private var epoch: UInt32 = 0
    private var state = State.empty
    private var sync: LayerDescriptorSync?

    var hasBytes: Bool { state != .empty }

    func valid(for context: LayerDescriptorContext) -> Bool {
        !context.deviceLost && state == .valid && lostGeneration == context.lostGeneration
            && errorGeneration == context.errorGeneration
    }

    func confirmed(for context: LayerDescriptorContext) -> Bool {
        valid(for: context) && sync?.ready(epoch, requireCompletion: true) == true
    }

    func submitted(for context: LayerDescriptorContext) -> Bool {
        valid(for: context) && sync?.ready(epoch, requireCompletion: false) == true
    }

    mutating func reset() {
        state = .empty
        sync?.invalidate()
    }

    mutating func invalidate() {
        if hasBytes { state = .invalid }
        sync?.invalidate()
    }

    mutating func replacedBuffer() { sync = nil }

    mutating func stage(_ context: LayerDescriptorContext) {
        lostGeneration = context.lostGeneration
        errorGeneration = context.errorGeneration
        state = context.deviceLost ? .invalid : .valid
        if context.deviceLost { sync?.invalidate() }
        else { advance() }
    }

    private mutating func advance() {
        epoch &+= 1
        if epoch == 0 { epoch = 1 }
    }

    mutating func record(_ context: LayerDescriptorContext, into commit: LayerDescriptorCommit) {
        // A coalesced upload writes every gap between its endpoints too.
        // Account for that write even if the gap's slot is currently free.
        if !valid(for: context) { advance() }
        let receipt = sync ?? LayerDescriptorSync()
        sync = receipt
        commit.append(receipt, epoch: epoch)
    }
}

/// Byte equality preserves packed bit patterns, including signed zero and
/// NaN payloads in marker IDs. Floats are never numerically compared here.
@inline(__always)
func equalDescriptor<Value: BitwiseCopyable>(_ lhs: Value, _ rhs: Value) -> Bool {
    withUnsafeBytes(of: lhs) { a in
        withUnsafeBytes(of: rhs) { b in
            guard let x = a.baseAddress, let y = b.baseAddress else { return true }
            return memcmp(x, y, a.count) == 0
        }
    }
}

/// Single-descriptor form used by filters and direct uniform bindings.
struct LayerDescriptorSlot<Value: BitwiseCopyable> {
    private var bytes: Value
    private(set) var meta = LayerDescriptorMeta()

    init(empty: Value) { bytes = empty }

    mutating func invalidate() { meta.invalidate() }

    mutating func needsUpload(_ next: Value, context: LayerDescriptorContext,
                              commit: LayerDescriptorCommit) -> Bool {
        guard !context.deviceLost else {
            meta.invalidate()
            return true
        }
        if !meta.valid(for: context) || !equalDescriptor(bytes, next) {
            bytes = next
            meta.stage(context)
        } else if meta.confirmed(for: context) {
            return false
        }
        meta.record(context, into: commit)
        return true
    }
}
