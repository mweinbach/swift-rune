public enum ClockMode: Sendable, Hashable {
    case realtime, stepped
}

public enum ClockError: Error, Equatable, CustomStringConvertible {
    case wrongMode(expected: ClockMode, actual: ClockMode)
    case zeroSampleRate
    case timeOverflow

    public var description: String {
        switch self {
        case .wrongMode(let expected, let actual):
            "frame clock is in \(actual) mode, but operation requires \(expected) mode"
        case .zeroSampleRate: "audio sample rate must be non-zero"
        case .timeOverflow: "rational time arithmetic overflowed"
        }
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct RealtimeStep: Sendable, Equatable {
    public let frame: FrameIndex
    public let presentationTime: RationalTime
    public let audioTime: RationalTime
    public let avOffset: RationalTime
    public let droppedFrames: UInt64
    public let totalDroppedFrames: UInt64
    public let frameChanged: Bool
}

/// An audio-driven or explicitly stepped video timeline. The shell's display-link
/// `FrameClock` remains independent of media playback and seeks.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct MediaFrameClock: Sendable {
    public private(set) var rate: FrameRate
    public private(set) var currentFrame: FrameIndex
    public private(set) var barrier: FrameBarrier?
    public private(set) var totalDroppedFrames: UInt64 = 0

    private var generation: UInt64 = 0
    private var originFrame: FrameIndex
    private var originAudio: RationalTime
    private var lastAudio: RationalTime?

    public var mode: ClockMode { barrier == nil ? .realtime : .stepped }
    public var presentationTime: RationalTime { rate.frameTime(currentFrame) }
    public var receipt: SeekReceipt? { barrier?.receipt }
    public var barrierStatus: BarrierStatus? { barrier?.status }
    public var isSteppedFrameReady: Bool { barrierStatus == .ready }

    public static func realtime(
        _ rate: FrameRate, originFrame: FrameIndex = .zero, originAudio: RationalTime = .zero
    ) -> Self {
        Self(rate: rate, currentFrame: originFrame, originFrame: originFrame, originAudio: originAudio)
    }

    public static func stepped(_ rate: FrameRate, at frame: FrameIndex = .zero) -> Self {
        var clock = realtime(rate)
        clock.enterStepped(frame)
        return clock
    }

    public mutating func enterRealtime(originFrame: FrameIndex, originAudio: RationalTime) {
        barrier = nil
        currentFrame = originFrame
        self.originFrame = originFrame
        self.originAudio = originAudio
        lastAudio = nil
        totalDroppedFrames = 0
    }

    public mutating func enterRealtimeFromCurrent(originAudio: RationalTime) {
        enterRealtime(originFrame: currentFrame, originAudio: originAudio)
    }

    @discardableResult
    public mutating func enterStepped(_ frame: FrameIndex) -> SeekReceipt {
        if generation < .max { generation += 1 }
        currentFrame = frame
        totalDroppedFrames = 0
        let next = FrameBarrier(frame: frame, presentationTime: presentationTime, generation: generation)
        barrier = next
        return next.receipt
    }

    @discardableResult
    public mutating func enterSteppedAtCurrent() -> SeekReceipt {
        enterStepped(currentFrame)
    }

    public mutating func setRate(_ rate: FrameRate) {
        self.rate = rate
        if mode == .stepped {
            enterStepped(currentFrame)
        } else {
            originFrame = currentFrame
            originAudio = lastAudio ?? originAudio
            lastAudio = nil
        }
    }

    /// Select from the absolute audio reading each time so fractional frame rates never accumulate drift.
    public mutating func syncAudio(_ time: RationalTime) throws -> RealtimeStep {
        guard mode == .realtime else { throw ClockError.wrongMode(expected: .realtime, actual: mode) }
        guard let delta = time.checkedSub(originAudio) else { throw ClockError.timeOverflow }
        let offset = rate.frameAtTime(delta)
        guard let phase = delta.checkedSub(rate.frameTime(offset)) else { throw ClockError.timeOverflow }
        let frame = originFrame.saturatingAdd(offset.rawValue)
        let changed = lastAudio == nil || currentFrame != frame
        let dropped = lastAudio != nil && frame > currentFrame
            ? UInt64(frame.diff(currentFrame) - 1) : 0
        let (total, overflow) = totalDroppedFrames.addingReportingOverflow(dropped)
        totalDroppedFrames = overflow ? .max : total
        lastAudio = time
        currentFrame = frame
        return RealtimeStep(frame: frame, presentationTime: presentationTime, audioTime: time,
                            avOffset: phase, droppedFrames: dropped, totalDroppedFrames: totalDroppedFrames,
                            frameChanged: changed)
    }

    public mutating func syncAudioDuration(_ duration: Duration) throws -> RealtimeStep {
        try syncAudio(RationalTime(duration))
    }

    public mutating func syncAudioSamples(_ samples: UInt64, sampleRate: UInt32) throws -> RealtimeStep {
        guard let time = RationalTime(audioSamples: samples, sampleRate: sampleRate) else {
            throw ClockError.zeroSampleRate
        }
        return try syncAudio(time)
    }

    public mutating func syncAudioPosition(_ position: AudioPosition) throws -> RealtimeStep {
        try syncAudio(RationalTime(audioPosition: position))
    }

    @discardableResult
    public mutating func seekFrame(_ target: FrameIndex) throws -> SeekReceipt {
        guard mode == .stepped else { throw ClockError.wrongMode(expected: .stepped, actual: mode) }
        return enterStepped(target)
    }

    @discardableResult
    public mutating func stepBy(_ delta: Int64) throws -> SeekReceipt {
        try seekFrame(currentFrame.saturatingAdd(delta))
    }

    @discardableResult
    public mutating func stepNext() throws -> SeekReceipt { try stepBy(1) }

    @discardableResult
    public mutating func stepPrev() throws -> SeekReceipt { try stepBy(-1) }

    public mutating func registerReadiness(_ kind: ReadinessKind) throws -> ReadinessToken {
        try withBarrier { $0.register(kind) }
    }

    public mutating func registerReadinessMany(_ kinds: [ReadinessKind]) throws -> [ReadinessToken] {
        try withBarrier { $0.registerMany(kinds) }
    }

    @discardableResult
    public mutating func markReady(_ token: ReadinessToken) throws -> TokenResolution {
        try withBarrier { $0.markReady(token) }
    }

    @discardableResult
    public mutating func markFailed(_ token: ReadinessToken, reason: String) throws -> TokenResolution {
        try withBarrier { $0.markFailed(token, reason: reason) }
    }

    private mutating func withBarrier<T>(_ body: (inout FrameBarrier) -> T) throws -> T {
        guard barrier != nil else { throw ClockError.wrongMode(expected: .stepped, actual: mode) }
        return body(&barrier!)
    }
}
