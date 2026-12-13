import Foundation

/// A validation failure that precedes command encoding. Callers can surface
/// the message through the device's validation error scope.
public struct GpuValidationError: LocalizedError, Sendable, Equatable, CustomStringConvertible {
    public let message: String
    public var description: String { message }
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }

    // Keep interpolation and string construction outside successful command encoding.
    @inline(never) init(reporting message: @autoclosure () -> String) { self.message = message() }
}

public enum GpuQueryKind: String, Sendable, Hashable {
    case occlusion = "Occlusion"
    case timestamp = "Timestamp"
}

public enum GpuQueryCheck {
    public static let maxQueries: UInt32 = 4096
    public static let queryBytes = MetalWriteCheck.querySize
    public static let resolveAlignment = MetalWriteCheck.queryResolveBufferAlignment

    public static func validateCount(_ count: UInt32, label: String = "create_query_set") throws -> UInt64 {
        guard count > 0 else { throw GpuValidationError(reporting: "\(label): query set count must be greater than 0") }
        guard count <= maxQueries else {
            throw GpuValidationError(reporting: "\(label): query set count \(count) exceeds maximum \(maxQueries)")
        }
        return UInt64(count) * queryBytes
    }

    public static func validateIndex(actual: GpuQueryKind, expected: GpuQueryKind, count: UInt32,
                                     index: UInt32, call: String) throws -> UInt64 {
        guard actual == expected else {
            throw GpuValidationError(reporting: "\(call): query set has type \(actual.rawValue), expected \(expected.rawValue)")
        }
        guard index < count else {
            throw GpuValidationError(reporting: "\(call): query index \(index) is out of bounds for query set of size \(count)")
        }
        return UInt64(index) * queryBytes
    }

    public static func validateTimestampWrites(actual: GpuQueryKind, count: UInt32,
                                               beginning: UInt32?, end: UInt32?, call: String) throws -> Bool {
        guard actual == .timestamp else {
            throw GpuValidationError(reporting: "\(call): timestamp_writes requires a Timestamp query set, got \(actual.rawValue)")
        }
        if let beginning, beginning >= count {
            throw GpuValidationError(reporting: "\(call): beginning_of_pass_write_index \(beginning) is out of bounds for query set of size \(count)")
        }
        if let end, end >= count {
            throw GpuValidationError(reporting: "\(call): end_of_pass_write_index \(end) is out of bounds for query set of size \(count)")
        }
        if let beginning, beginning == end {
            throw GpuValidationError(reporting: "\(call): beginning_of_pass_write_index and end_of_pass_write_index must differ (both are \(beginning))")
        }
        return beginning != nil || end != nil
    }

    public static func occlusionCopySpan(first: UInt32, count: UInt32) -> (offset: Int, size: Int)? {
        let start = UInt64(first) * queryBytes
        let bytes = UInt64(count) * queryBytes
        guard let offset = Int(exactly: start), let size = Int(exactly: bytes),
              !offset.addingReportingOverflow(size).overflow else { return nil }
        return (offset, size)
    }

    /// Full-width Mach time conversion, also usable on Apple OS versions
    /// that predate the standard library's UInt128 availability.
    public static func scaleMachTicksToNS(_ ticks: UInt64, numer: UInt32, denom: UInt32)
        -> (high: UInt64, low: UInt64) {
        guard numer != 0, denom != 0 else { return (0, ticks) }
        let product = ticks.multipliedFullWidth(by: UInt64(numer))
        let divisor = UInt64(denom)
        let high = product.high.quotientAndRemainder(dividingBy: divisor)
        let low = divisor.dividingFullWidth((high: high.remainder, low: product.low))
        return (high.quotient, low.quotient)
    }

    public static func timestampPeriod(forDevice name: String) -> Float {
        name.hasPrefix("Intel") ? 83.333 : 1
    }
}

/// One pass owns its own active slot and single-use bitset. An invalid
/// transition leaves both unchanged so error-scoped recording can continue.
public struct GpuOcclusionTracker: Sendable {
    public let queryCount: UInt32
    public private(set) var active: UInt32?
    private var used: [UInt64]

    public init(queryCount: UInt32) throws {
        _ = try GpuQueryCheck.validateCount(queryCount, label: "Occlusion")
        self.queryCount = queryCount
        used = [UInt64](repeating: 0, count: (Int(queryCount) + 63) / 64)
    }

    public mutating func begin(_ index: UInt32) throws -> Int {
        let call = "RenderPass::begin_occlusion_query"
        let offset = try GpuQueryCheck.validateIndex(actual: .occlusion, expected: .occlusion, count: queryCount,
                                                     index: index, call: call)
        if let active {
            throw GpuValidationError(reporting: "\(call): query \(index) started while query \(active) is still active")
        }
        let word = Int(index >> 6)
        let bit = UInt64(1) << (index & 63)
        guard used[word] & bit == 0 else {
            throw GpuValidationError(reporting: "\(call): query \(index) was already used in this render pass")
        }
        used[word] |= bit
        active = index
        return Int(offset)
    }

    public mutating func end() throws -> Int {
        guard let pending = finish() else {
            throw GpuValidationError("RenderPass::end_occlusion_query: no occlusion query is currently active")
        }
        return pending.offset
    }

    /// Retires an unclosed query exactly once while ending a pass.
    public mutating func finish() -> (index: UInt32, offset: Int)? {
        guard let index = active else { return nil }
        active = nil
        return (index, Int(UInt64(index) * GpuQueryCheck.queryBytes))
    }
}

public struct MetalCounterCapabilities: Sendable, Equatable {
    public let timestampStage: Bool
    public let blitBoundary: Bool
    public let drawBoundary: Bool
    public let dispatchBoundary: Bool
    public let statisticSet: Bool

    public init(counterSets: [String], stage: Bool, blit: Bool, draw: Bool, dispatch: Bool) {
        timestampStage = MetalTimestampSupport.isSupported(stageBoundary: stage, counterSetNames: counterSets)
        blitBoundary = timestampStage && blit
        drawBoundary = timestampStage && draw
        dispatchBoundary = timestampStage && dispatch
        statisticSet = counterSets.contains("statistic")
    }
}

#if canImport(Darwin)
import Darwin

public extension GpuQueryCheck {
    private static let presentationTimebase: (numer: UInt32, denom: UInt32) = {
        var info = mach_timebase_info_data_t()
        guard mach_timebase_info(&info) == KERN_SUCCESS, info.numer != 0, info.denom != 0 else {
            return (1, 1)
        }
        return (info.numer, info.denom)
    }()

    /// Host presentation clock in nanoseconds, using the same clock as
    /// Metal's presentation timestamps. The GPU counter period is separate.
    static func presentationTimestamp() -> UInt64 {
        let scale = presentationTimebase
        let value = scaleMachTicksToNS(mach_absolute_time(), numer: scale.numer, denom: scale.denom)
        return value.high == 0 ? value.low : UInt64.max
    }
}
#endif
