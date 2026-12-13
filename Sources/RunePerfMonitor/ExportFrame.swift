import Rune

public let exportFlagSaturated: UInt16 = 1 << 5
public let exportFlagHasGpuStats: UInt16 = 1 << 6

private struct PackedMicroseconds: Equatable, Sendable {
    static let limit: UInt32 = 0x00ff_ffff
    var low: UInt8
    var middle: UInt8
    var high: UInt8

    init(_ raw: UInt32 = 0) {
        low = UInt8(truncatingIfNeeded: raw)
        middle = UInt8(truncatingIfNeeded: raw >> 8)
        high = UInt8(truncatingIfNeeded: raw >> 16)
    }

    var value: UInt32 { UInt32(low) | UInt32(middle) << 8 | UInt32(high) << 16 }
}

// Keep byte planes aligned to eight bytes alongside the scalar slots.
private struct StageBytePlane: Equatable, Sendable {
    private var a = SIMD8<UInt8>.zero
    private var b = SIMD8<UInt8>.zero

    subscript(_ i: Int) -> UInt8 {
        get { i < 8 ? a[i] : b[i - 8] }
        set {
            if i < 8 { a[i] = newValue }
            else { b[i - 8] = newValue }
        }
    }
}

/// A frame is stored inline, without strings, heap references or padding
/// between the packed durations. Optional times reserve their largest code
/// for an absent value. A clamped sample retains the saturation flag.
public struct ExportFrame: Equatable, Sendable {
    public var seq: UInt64
    public var atUs: UInt64
    private var workUsRaw = UInt32.max
    private var inputToFrameUsRaw = UInt32.max
    private var uiAllocBytesRaw: UInt32 = 0
    public var uiAllocCount: UInt32 = 0
    private var span01 = SIMD2<UInt32>.zero
    private var span23 = SIMD2<UInt32>.zero
    private var span45 = SIMD2<UInt32>.zero
    private var span67 = SIMD2<UInt32>.zero
    // Three byte planes cover the first sixteen stage indices. The final
    // five use the same three-byte format as the scalar duration fields.
    private var low = StageBytePlane()
    private var middle = StageBytePlane()
    private var high = StageBytePlane()
    public var pollCount: UInt16 = 0
    public var flags: UInt16 = 0
    private var drawCallsRaw: UInt16 = 0
    public var outcome: FrameOutcome
    public private(set) var hostSpanLen: UInt8 = 0
    public private(set) var topSystemIdx: UInt8 = 0
    private var renderPassesRaw: UInt8 = 0
    private var damagePctRaw = UInt8.max
    private var gpuUsRaw = PackedMicroseconds(PackedMicroseconds.limit)
    private var pacingUsRaw = PackedMicroseconds()
    private var omittedHostUsRaw = PackedMicroseconds()
    private var runtimeUninstrumentedUsRaw = PackedMicroseconds()
    private var topSystemUsRaw = PackedMicroseconds()
    private var lastKnown = PackedMicroseconds()
    private var input = PackedMicroseconds()
    private var motion = PackedMicroseconds()
    private var a11y = PackedMicroseconds()
    private var other = PackedMicroseconds()

    public init(seq: UInt64, atUs: UInt64, outcome: FrameOutcome) {
        self.seq = seq
        self.atUs = atUs
        self.outcome = outcome
    }

    public var stageValid: Bool { flags & exportFlagStageValid != 0 }
    public var hostValid: Bool { flags & exportFlagHostValid != 0 }
    public var isBreach: Bool { flags & exportFlagBreach != 0 }
    public var triggerHit: Bool { flags & exportFlagTriggerHit != 0 }
    public var hasAlloc: Bool { flags & exportFlagHasAlloc != 0 }
    public var isSaturated: Bool { flags & exportFlagSaturated != 0 }
    public var hasGpuStats: Bool { flags & exportFlagHasGpuStats != 0 }
    public var drawCalls: UInt16? { hasGpuStats ? drawCallsRaw : nil }
    public var renderPasses: UInt8? { hasGpuStats ? renderPassesRaw : nil }
    public var damagePct: UInt8? { damagePctRaw == .max ? nil : damagePctRaw }
    public var gpuUs: UInt32? { gpuUsRaw.value == PackedMicroseconds.limit ? nil : gpuUsRaw.value }

    mutating func setGpuUs(_ us: UInt32) {
        gpuUsRaw = pack(us, max: PackedMicroseconds.limit - 1)
    }

    mutating func setGpuStats(_ stats: FrameGpuStats) {
        flags |= exportFlagHasGpuStats
        drawCallsRaw = stats.drawCalls
        renderPassesRaw = stats.renderPasses
        damagePctRaw = min(100, stats.damagePct)
        if let us = stats.gpuUs { setGpuUs(us) }
    }

    private mutating func pack(_ value: UInt32, max: UInt32 = PackedMicroseconds.limit) -> PackedMicroseconds {
        if value > max { flags |= exportFlagSaturated }
        return PackedMicroseconds(min(value, max))
    }

    private mutating func optionalUs(_ value: UInt32?) -> UInt32 {
        guard let value else { return .max }
        if value == .max { flags |= exportFlagSaturated }
        return min(.max - 1, value)
    }

    public var workUs: UInt32? {
        get { workUsRaw == .max ? nil : workUsRaw }
        set { workUsRaw = optionalUs(newValue) }
    }

    public var inputToFrameUs: UInt32? {
        get { inputToFrameUsRaw == .max ? nil : inputToFrameUsRaw }
        set { inputToFrameUsRaw = optionalUs(newValue) }
    }

    public var uiAllocBytes: UInt64 {
        get { UInt64(uiAllocBytesRaw) }
        set {
            if newValue > UInt32.max { flags |= exportFlagSaturated }
            uiAllocBytesRaw = UInt32(clamping: newValue)
        }
    }

    public var pacingUs: UInt32 {
        get { pacingUsRaw.value }
        set { pacingUsRaw = pack(newValue) }
    }

    public var omittedHostUs: UInt32 {
        get { omittedHostUsRaw.value }
        set { omittedHostUsRaw = pack(newValue) }
    }

    public var runtimeUninstrumentedUs: UInt32 {
        get { runtimeUninstrumentedUsRaw.value }
        set { runtimeUninstrumentedUsRaw = pack(newValue) }
    }

    public var topSystemUs: UInt32 {
        get { topSystemUsRaw.value }
        set { topSystemUsRaw = pack(newValue) }
    }

    public func topSystem(from names: [String]) -> String? {
        let index = Int(topSystemIdx) - 1
        return names.indices.contains(index) ? names[index] : nil
    }

    mutating func setTopSystem(_ name: String?, in names: inout [String]) {
        if let name {
            if let index = names.firstIndex(where: { $0.utf8.elementsEqual(name.utf8) }) {
                topSystemIdx = UInt8(index + 1)
                return
            }
            if names.count < 255 {
                names.append(name)
                topSystemIdx = UInt8(names.count)
                return
            }
            flags |= exportFlagSaturated
        }
        topSystemIdx = 0
        topSystemUsRaw = PackedMicroseconds()
    }

    public func stageUs(_ index: Int) -> UInt32 {
        switch index {
        case 0..<16:
            return UInt32(low[index]) | UInt32(middle[index]) << 8 | UInt32(high[index]) << 16
        case 16: return lastKnown.value
        case 17: return input.value
        case 18: return motion.value
        case 19: return a11y.value
        case 20: return other.value
        default: return 0
        }
    }

    mutating func setStageUs(_ value: UInt32, at index: Int) {
        let bytes = pack(value)
        switch index {
        case 0..<16:
            low[index] = bytes.low
            middle[index] = bytes.middle
            high[index] = bytes.high
        case 16: lastKnown = bytes
        case 17: input = bytes
        case 18: motion = bytes
        case 19: a11y = bytes
        case 20: other = bytes
        default: break
        }
    }

    mutating func addStage(_ stage: FrameStage, duration: Duration, work: Duration?,
                           breached: Bool, triggerHit: Bool) {
        let index = stageIndex(stage)
        let extra = nanosToUsRound(duration.monitorNanoseconds)
        setStageUs(stageUs(index).addingClamped(extra), at: index)
        flags |= exportFlagStageValid
        if let work {
            workUs = nanosToUsRound(work.monitorNanoseconds)
            if breached { flags |= exportFlagBreach }
            if triggerHit { flags |= exportFlagTriggerHit }
        }
    }

    public var stagesUs: StageMicroseconds {
        get {
            var result = StageMicroseconds()
            for i in 0..<exportStageCount { result[i] = stageUs(i) }
            return result
        }
        set {
            for i in 0..<exportStageCount { setStageUs(i < newValue.count ? newValue[i] : 0, at: i) }
        }
    }

    public var hostSpans: HostSpanEntries {
        get {
            let first = SIMD4<UInt32>(lowHalf: span01, highHalf: span23)
            let last = SIMD4<UInt32>(lowHalf: span45, highHalf: span67)
            return HostSpanEntries(packed: SIMD8(lowHalf: first, highHalf: last), count: Int(hostSpanLen))
        }
        set {
            hostSpanLen = UInt8(newValue.count)
            var packedSpans = SIMD8<UInt32>.zero
            for i in 0..<Int(hostSpanLen) {
                let span = newValue[i]
                if span.us > 0x7f_ffff { flags |= exportFlagSaturated }
                packedSpans[i] = UInt32(span.stageIdx & 31) << 27
                    | UInt32(span.spanId & 15) << 23 | min(span.us, 0x7f_ffff)
            }
            span01 = packedSpans.lowHalf.lowHalf
            span23 = packedSpans.lowHalf.highHalf
            span45 = packedSpans.highHalf.lowHalf
            span67 = packedSpans.highHalf.highHalf
        }
    }

    public var hostSpanSlice: HostSpanEntries { hostSpans }
}
