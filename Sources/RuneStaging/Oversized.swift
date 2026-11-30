import Foundation

/// Explicit state machine for the bounded oversized (`> Staging.keepChunkMax`) staging chunk pool.
///
/// Mirrors upstream `crates/rune-staging/src/oversized.rs`:
/// one-shot large uploads (such as decoding a single big image) are unmapped and dropped on
/// encode without remapping, retaining 0 bytes. Only recurring oversized uploads (within
/// `idleFlushes` flushes and up to `keepBytes`) enter the pool, which is bounded to
/// `keepChunks` entries / `keepBytes` total bytes and evicted after `idleFlushes` consecutive
/// flushes without an oversized write or on trim.
internal enum OversizedStaging: Sendable {
    /// Allocation granularity for oversized staging chunks (64 KiB, avoiding power-of-two bloat).
    static let align: Int = 64 << 10
    /// Maximum retained oversized chunks (covers `IN_FLIGHT = 2` pipelining).
    static let keepChunks: Int = 2
    /// Maximum total bytes retained across oversized free chunks (32 MiB).
    static let keepBytes: Int = 32 << 20
    /// Consecutive flushes without an oversized write before evicting the oversized pool.
    static let idleFlushes: UInt32 = 60

    /// Lifecycle state of the oversized staging pool.
    enum State: Sendable, Equatable {
        /// No oversized write seen recently; the pool holds nothing.
        case cold
        /// One poolable oversized write was seen (sent as one-shot); counting non-oversized flushes.
        case seenOnce(idleFlushes: UInt32)
        /// Recurring oversized writes are active and chunks are recycled into `oversizedFree`.
        case pooled
        /// Pool is armed/populated, counting consecutive flushes without an oversized write.
        case idleCounting(idleFlushes: UInt32)

        /// Whether the pool is tracking idle flushes or holding oversized chunks.
        var isActive: Bool {
            if case .cold = self { return false }
            return true
        }

        /// Whether returning oversized chunks may enter `oversizedFree`.
        var acceptsReturns: Bool {
            switch self {
            case .pooled, .idleCounting:
                return true
            case .cold, .seenOnce:
                return false
            }
        }
    }

    enum Event: Sendable, Equatable {
        /// An oversized write (`size > Staging.keepChunkMax`) is being staged.
        /// `poolable` is true iff its aligned allocation fits within `keepBytes`.
        case oversizedWrite(poolable: Bool)
        /// A flush/submit completed; `hadOversized` is true iff it encoded an oversized chunk.
        case flush(hadOversized: Bool)
        /// Explicit trim (`Staging.trim()` or `Staging.trimOversized()`, e.g. at window rest).
        case trim
    }

    enum Disposition: Sendable, Equatable {
        /// Unmap and drop on encode without remapping (zero retention).
        case oneShot
        /// Remap on submit and return to `oversizedFree` within bounds.
        case recycle
    }

    enum Effect: Sendable, Equatable {
        /// How to handle this oversized chunk in `stage`/`encode`.
        case chunk(Disposition)
        /// Drop all retained oversized chunks.
        case evict
    }

    /// Exact 64 KiB-aligned allocation size for an oversized write.
    @inline(__always)
    static func allocSize(_ size: Int) -> Int {
        guard size > 0 else { return 0 }
        let rem = size % align
        return rem == 0 ? size : size + (align - rem)
    }

    /// Whether an oversized free chunk of `chunkSize` bytes can be reused for a write of
    /// `writeSize` bytes without pinning more than 2x slack.
    @inline(__always)
    static func fitsReusable(chunkSize: Int, writeSize: Int) -> Bool {
        guard writeSize >= 0 else { return false }
        let (doubled, overflow) = writeSize.multipliedReportingOverflow(by: 2)
        let upperBound = overflow ? Int.max : doubled
        return chunkSize >= writeSize && chunkSize <= upperBound
    }

    /// Pure transition function for the oversized staging pool.
    @discardableResult
    static func step(_ state: inout State, event: Event) -> Effect? {
        switch (state, event) {
        case (_, .oversizedWrite(poolable: false)):
            return .chunk(.oneShot)
        case (.cold, .oversizedWrite(poolable: true)):
            state = .seenOnce(idleFlushes: 0)
            return .chunk(.oneShot)
        case (.seenOnce, .oversizedWrite(poolable: true)),
             (.pooled, .oversizedWrite(poolable: true)),
             (.idleCounting, .oversizedWrite(poolable: true)):
            state = .pooled
            return .chunk(.recycle)
        case (.cold, .flush):
            return nil
        case (.seenOnce, .flush(hadOversized: true)):
            state = .seenOnce(idleFlushes: 0)
            return nil
        case (.pooled, .flush(hadOversized: true)),
             (.idleCounting, .flush(hadOversized: true)):
            state = .pooled
            return nil
        case (.seenOnce(let count), .flush(hadOversized: false)):
            let next = count + 1
            if next >= idleFlushes {
                state = .cold
            } else {
                state = .seenOnce(idleFlushes: next)
            }
            return nil
        case (.pooled, .flush(hadOversized: false)):
            state = .idleCounting(idleFlushes: 1)
            return nil
        case (.idleCounting(let count), .flush(hadOversized: false)):
            let next = count + 1
            if next >= idleFlushes {
                state = .cold
                return .evict
            } else {
                state = .idleCounting(idleFlushes: next)
                return nil
            }
        case (.cold, .trim):
            return nil
        case (.seenOnce, .trim), (.pooled, .trim), (.idleCounting, .trim):
            state = .cold
            return .evict
        }
    }
}
