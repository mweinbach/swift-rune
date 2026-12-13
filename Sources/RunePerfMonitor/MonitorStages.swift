import Rune
import class RunePerf.ProcessCountingAllocator

public let exportStageCount = 21
public let stageNames = [
    "redraw", "display_link", "acquire", "runtime", "view", "commit",
    "layout", "text", "glyph_atlas", "paint", "apply", "upload", "encode",
    "submit", "present", "text_warm", "system_font_fallback", "input", "motion", "a11y", "other",
]
let monitorStages: [FrameStage] = [
    .redraw, .displayLink, .acquire, .runtime, .view, .commit,
    .layout, .text, .glyphAtlas, .paint, .apply, .upload, .encode,
    .submit, .present, .textWarm, .systemFontFallback, .input, .motion, .a11y,
]

@inline(__always)
func stageIndex(_ stage: FrameStage) -> Int {
    switch stage {
    case .redraw: 0
    case .displayLink: 1
    case .acquire: 2
    case .runtime: 3
    case .view: 4
    case .commit: 5
    case .layout: 6
    case .text: 7
    case .glyphAtlas: 8
    case .paint: 9
    case .apply: 10
    case .upload: 11
    case .encode: 12
    case .submit: 13
    case .present: 14
    case .textWarm: 15
    case .systemFontFallback: 16
    case .input: 17
    case .motion: 18
    case .a11y: 19
    @unknown default: exportStageCount - 1
    }
}

func stageName(_ stage: FrameStage) -> String { stageNames[stageIndex(stage)] }

public enum StageGroup: String, Hashable, Sendable, CaseIterable {
    case host, view, layout, text, paint, encodeSubmit, pacing, other
}

public func defaultStageGroup(_ stage: FrameStage) -> StageGroup {
    switch stage {
    case .redraw, .runtime, .input, .motion, .a11y: .host
    case .view, .commit: .view
    case .layout, .apply: .layout
    case .text, .glyphAtlas, .textWarm, .systemFontFallback: .text
    case .paint: .paint
    case .upload, .encode, .submit: .encodeSubmit
    case .displayLink, .acquire, .present: .pacing
    @unknown default: .other
    }
}

func isNonPacingStage(_ stage: FrameStage) -> Bool {
    stage != .redraw && defaultStageGroup(stage) != .pacing
}

/// Exclusive wall times for one redraw attempt. Child stages have already
/// been subtracted from their parents. Display pacing calls are separate.
public struct StageTimes: Equatable, Sendable {
    private var first = SIMD16<UInt32>.zero
    private var last = SIMD4<UInt32>.zero
    private var fallback: UInt32 = 0

    public init() {}

    subscript(nanos index: Int) -> UInt64 {
        get { UInt64(index < 16 ? first[index] : index < 20 ? last[index - 16] : fallback) }
        set {
            if index < 16 { first[index] = UInt32(clamping: newValue) }
            else if index < 20 { last[index - 16] = UInt32(clamping: newValue) }
            else { fallback = UInt32(clamping: newValue) }
        }
    }

    public func get(_ stage: FrameStage) -> Duration {
        let index = stageIndex(stage)
        return index < monitorStages.count ? .nanoseconds(self[nanos: index]) : .zero
    }

    public var other: Duration { .nanoseconds(fallback) }

    public func iter() -> some Sequence<(FrameStage, Duration)> {
        monitorStages.lazy.compactMap { stage in
            let elapsed = get(stage)
            return elapsed == .zero ? nil : (stage, elapsed)
        }
    }

    public var pacingCalls: Duration {
        self.get(.displayLink) + get(.acquire) + get(.present)
    }

    public var largestNonPacingStage: FrameStage? { largest(where: isNonPacingStage) }

    public func group(_ group: StageGroup) -> Duration {
        if group == .other { return other }
        var result = Duration.zero
        for stage in monitorStages where defaultStageGroup(stage) == group {
            result += get(stage)
        }
        return result
    }

    public func largest(in group: StageGroup) -> FrameStage? {
        largest { defaultStageGroup($0) == group }
    }

    private func largest(where include: (FrameStage) -> Bool) -> FrameStage? {
        var best: FrameStage?
        var count: UInt64 = 0
        for (i, stage) in monitorStages.enumerated() where include(stage) {
            if self[nanos: i] > count {
                best = stage
                count = self[nanos: i]
            }
        }
        return best
    }

    mutating func addStage(_ stage: FrameStage, duration: Duration) {
        addStage(stage, nanos: duration.monitorNanoseconds)
    }

    mutating func addStage(_ stage: FrameStage, nanos: UInt64) {
        let index = stageIndex(stage)
        self[nanos: index] = self[nanos: index].addingClamped(nanos)
    }

    var totalExclusiveNanos: UInt64 {
        var sum: UInt64 = 0
        for i in 0..<exportStageCount { sum = sum.addingClamped(self[nanos: i]) }
        return sum
    }

    var workExclusiveNanos: UInt64 {
        totalExclusiveNanos.subtractingClamped(pacingCalls.monitorNanoseconds)
    }
}

/// An attribution error invalidates only the stage sample for its attempt.
/// A later Redraw begin always starts a clean stack.
struct AttemptReducer {
    static let maxDepth = 64

    private enum Phase { case idle, collecting, closed, invalid }
    private var phase: Phase = .idle
    private var sequence: UInt64 = 0
    private var stages = SIMD64<UInt8>.zero
    private var starts = SIMD64<Double>.zero
    private var children = SIMD64<UInt64>.zero
    private var depth = 0
    private var times = StageTimes()
    private var postA11yStart: (at: Double, seq: UInt64?)?
    private var traffic: ThreadTraffic?
    private let counter: ProcessCountingAllocator

    init(counter: ProcessCountingAllocator = .shared) {
        self.counter = counter
    }

    mutating func reset() {
        phase = .idle
        postA11yStart = nil
    }

    mutating func onInterrupted() {
        postA11yStart = nil
        if phase == .collecting || phase == .closed { phase = .invalid }
    }

    /// A desktop accessibility turn may run after the attempt has been
    /// encoded. Its optional sequence addresses an already retained sample.
    @discardableResult
    mutating func onStage(_ event: FrameStageEvent) -> (seq: UInt64?, duration: Duration)? {
        if event.stage == .a11y && phase != .collecting {
            if event.boundary == .begin {
                postA11yStart = event.at.isFinite ? (event.at, event.seq) : nil
                return nil
            }
            defer { postA11yStart = nil }
            guard let start = postA11yStart, start.seq == event.seq,
                  event.at.isFinite, event.at >= start.at else { return nil }
            let nanos = elapsedNanos(start.at, event.at)
            if phase == .closed && (event.seq == nil || event.seq == sequence) {
                times.addStage(.a11y, nanos: nanos)
                return nil
            }
            return (event.seq, .nanoseconds(nanos))
        }
        collect(event)
        return nil
    }

    private mutating func collect(_ event: FrameStageEvent) {
        guard let seq = event.seq else { return }
        let at = event.at
        if event.stage == .redraw && event.boundary == .begin {
            postA11yStart = nil
            phase = at.isFinite ? .collecting : .invalid
            sequence = seq
            depth = 1
            stages[0] = UInt8(stageIndex(.redraw))
            starts[0] = at
            children[0] = 0
            times = StageTimes()
            traffic = counter.threadTraffic()
            return
        }
        guard phase == .collecting else { return }
        guard seq == sequence, depth > 0, at.isFinite, at >= starts[depth - 1] else {
            phase = .invalid
            return
        }

        switch event.boundary {
        case .begin:
            guard depth < Self.maxDepth else {
                phase = .invalid
                return
            }
            stages[depth] = UInt8(stageIndex(event.stage))
            starts[depth] = at
            children[depth] = 0
            depth += 1
        case .end:
            depth -= 1
            let total = elapsedNanos(starts[depth], at)
            guard stages[depth] == stageIndex(event.stage), children[depth] <= total else {
                phase = .invalid
                return
            }
            times.addStage(event.stage, nanos: total - children[depth])
            if depth > 0 {
                let elapsed = children[depth - 1]
                children[depth - 1] = elapsed.addingClamped(total)
            } else {
                if let start = traffic, let end = counter.threadTraffic() {
                    traffic = ThreadTraffic(requests: end.requests &- start.requests,
                                            bytes: end.bytes &- start.bytes)
                } else {
                    traffic = nil
                }
                phase = .closed
            }
        }
    }

    mutating func takeForEncoded(_ seq: UInt64) -> (StageTimes?, ThreadTraffic?) {
        guard phase != .idle, sequence == seq else { return (nil, nil) }
        defer { reset() }
        return phase == .closed ? (times, traffic) : (nil, nil)
    }
}
