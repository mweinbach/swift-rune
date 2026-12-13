import Foundation

/// An immutable offline index. Checkpoints hold only the captured quantized
/// geometry and their aggregate storage cannot exceed two MiB.
public struct CaptureAnalysis: Sendable {
    public static let defaultCheckpointStride = 64
    public static let maxCheckpointBytes = 2 * 1024 * 1024

    public struct ElementState: Sendable, Equatable {
        public let id: UInt32
        public let staticName: String?
        public let shot: Runecap.Quantized
        public var displayName: String { CaptureAnalysis.label(id, staticName) }
    }

    public struct ElementDelta: Sendable, Equatable {
        public enum Kind: String, Sendable {
            case appeared, disappeared, moved, resized, faded
            case movedAndResized = "moved+resized"
        }

        public let id: UInt32
        public let staticName: String?
        public let before: Runecap.Quantized?
        public let after: Runecap.Quantized?
        public let jump: Bool
        public var displayName: String { CaptureAnalysis.label(id, staticName) }
        public var dRect: SIMD4<Float> {
            guard let before, let after else { return .zero }
            return after.rectPt - before.rectPt
        }
        public var dx: Float { dRect.x }
        public var dy: Float { dRect.y }
        public var dw: Float { dRect.z }
        public var dh: Float { dRect.w }
        public var dOpacity: Float { (after?.alpha ?? 0) - (before?.alpha ?? 0) }
        public var distancePt: Float {
            guard let before, let after else { return 0 }
            return before.distancePt(to: after)
        }
        public var kind: Kind {
            if after == nil { return .disappeared }
            if before == nil { return .appeared }
            let d = dRect
            let moved = abs(d.x) >= 0.005 || abs(d.y) >= 0.005
            let resized = abs(d.z) >= 0.005 || abs(d.w) >= 0.005
            if moved { return resized ? .movedAndResized : .moved }
            return resized ? .resized : .faded
        }

        public var deltaSummary: String {
            if kind == .appeared { return "appears" }
            if kind == .disappeared { return "disappears" }
            var details: [String] = []
            let r = dRect
            for (index, name) in ["dx", "dy", "dw", "dh"].enumerated() where abs(r[index]) >= 0.005 {
                details.append(name + String(format: " %+.1f", r[index]))
            }
            if abs(dOpacity) >= 0.0005 { details.append(String(format: "op %+.2f", dOpacity)) }
            return details.isEmpty ? "unchanged" : details.joined(separator: "  ")
        }
    }

    public struct TrailSample: Sendable, Equatable {
        public let localFrame: Int
        public let observedFrame: UInt64
        public let shot: Runecap.Quantized
        public let jump: Bool
    }

    public struct InitialFocus: Sendable, Equatable {
        public let target: Runecap.Finding?
        public let landingFrame: Int?
        public let geometryGap: Bool
    }

    public let runecap: Runecap
    public let summary: Runecap.Summary
    public let viewportPt: SIMD2<Float>
    public let suspiciousFrames: [Runecap.Finding]
    public let initialFocus: InitialFocus
    public let checkpointBytes: Int
    public let checkpointStride: Int
    public var checkpointCount: Int { checkpoints.count }
    public var retainedFrameCount: Int { runecap.timelineFrames.count }
    public var isRewindDisabled: Bool { runecap.timelineFrames.isEmpty }
    private let names: [UInt32: String]
    private let semantics: [UInt32: Int]
    private let intervals: [UInt64: Float]
    private let activity: [Float]
    private let jumps: [Bool]
    private let checkpoints: [Checkpoint]

    // Store six consecutive 32-bit scalars to keep the same 24-byte budget
    // as Rust. SIMD alignment would add padding to every checkpoint entry.
    private struct Entry: Sendable {
        let id: UInt32
        let x, y, width, height, opacity: Int32
        var q: Runecap.Quantized { .init(x, y, width, height, opacity) }

        init(_ id: UInt32, _ q: Runecap.Quantized) {
            self.id = id
            x = q.rect.x
            y = q.rect.y
            width = q.rect.z
            height = q.rect.w
            opacity = q.opacity
        }
    }
    private struct Checkpoint: Sendable {
        let frame: Int
        let entries: [Entry]
    }

    /// Captures loaded from disk already validate this bound. A viewer may
    /// also be created directly from a capture assembled by a client.
    @discardableResult
    private static func apply(_ delta: Runecap.TimelineDelta, to state: inout [UInt32: Runecap.Quantized])
        -> (before: Runecap.Quantized?, after: Runecap.Quantized?)
    {
        let previous = state[delta.id]
        if previous == nil, state.count >= Runecap.maxElements { return (nil, nil) }
        let next = delta.applying(to: previous)
        state[delta.id] = next
        return (previous, next)
    }

    public init(bytes: [UInt8], maxBytes: Int = Runecap.maxDecodeBytes) throws {
        self.init(try Runecap.decode(bytes, maxBytes: maxBytes))
    }

    public init(_ cap: Runecap) {
        runecap = cap
        summary = cap.summarize()
        viewportPt = Self.resolveViewport(cap)
        var names: [UInt32: String] = [:]
        for e in cap.timelineElements { names[e.id] = e.staticName }
        self.names = names
        var semantics: [UInt32: Int] = [:]
        for (i, n) in cap.semantic.nodes.enumerated() { semantics[n.id] = i }
        self.semantics = semantics
        var intervals: [UInt64: Float] = [:]
        for sample in cap.frameIntervals where sample.dtMS.isFinite && sample.dtMS >= 0 {
            intervals[sample.frameIndex] = sample.dtMS
        }
        self.intervals = intervals

        var state = cap.initialState()
        let n = cap.timelineFrames.count
        let entrySize = MemoryLayout<Entry>.stride
        let capacity = max(1, Self.maxCheckpointBytes / (max(1, state.count) * entrySize))
        var stride = max(Self.defaultCheckpointStride, (n + capacity - 1) / capacity)
        var checkpoints: [Checkpoint] = []
        var used = 0
        var activity: [Float] = []
        var jumps: [Bool] = []
        var findings = cap.telemetryFindings()
        activity.reserveCapacity(n)
        jumps.reserveCapacity(n)
        func checkpoint(_ i: Int) {
            guard state.count * entrySize <= Self.maxCheckpointBytes - used else {
                stride = min(n + 1, stride * 2)
                return
            }
            checkpoints.append(.init(frame: i, entries: state.map { Entry($0.key, $0.value) }))
            used += state.count * entrySize
        }
        checkpoint(0)
        var jumpSeen: Set<UInt32> = []
        for (index, frame) in cap.timelineFrames.enumerated() {
            if index > 0 && index.isMultiple(of: stride) { checkpoint(index) }
            var maxDistance: Float = 0, maxJump: Float = 0
            var faded = false, topology = false
            var jumpIDs: [UInt32] = []
            jumpSeen.removeAll(keepingCapacity: true)
            for delta in frame.deltas {
                let (previous, next) = Self.apply(delta, to: &state)
                if (previous == nil) != (next == nil) { topology = true }
                if let previous, let next {
                    let d = previous.distancePt(to: next)
                    maxDistance = max(maxDistance, d)
                    if previous.opacity != next.opacity { faded = true }
                    if delta.jump { maxJump = max(maxJump, d) }
                }
                if delta.jump && delta.mask != 0 && jumpSeen.insert(delta.id).inserted { jumpIDs.append(delta.id) }
            }
            jumps.append(!jumpIDs.isEmpty)
            activity.append(maxDistance > 0 ? maxDistance : (topology ? 0.35 : faded ? 0.25 : 0))
            if !jumpIDs.isEmpty {
                findings.append(.init(observedFrame: cap.observedFrameIndex(index), retainedFrame: index,
                    relMS: frame.relMS, reason: .geometryJump(maxJumpPt: maxJump, elementIDs: jumpIDs)))
            }
        }
        self.checkpoints = checkpoints
        checkpointBytes = used
        checkpointStride = stride
        self.activity = activity
        self.jumps = jumps
        findings.sort {
            if $0.observedFrame != $1.observedFrame { return $0.observedFrame < $1.observedFrame }
            return $0.reason.priority < $1.reason.priority
        }
        suspiciousFrames = findings
        if let target = findings.first {
            initialFocus = .init(target: target, landingFrame: target.retainedFrame ?? (n > 0 ? 0 : nil),
                                 geometryGap: target.retainedFrame == nil)
        } else {
            initialFocus = .init(target: nil, landingFrame: activity.lastIndex(where: { $0 > 0 }) ??
                cap.timelineFrames.indices.last, geometryGap: false)
        }
    }

    private static func label(_ id: UInt32, _ name: String?) -> String {
        "#\(id) " + (name.flatMap { $0.isEmpty ? nil : $0 } ?? "<anonymous>")
    }

    private static func resolveViewport(_ cap: Runecap) -> SIMD2<Float> {
        let size = cap.identity.viewportPt
        if size.x.isFinite && size.y.isFinite && size.x > 0 && size.y > 0 { return size }
        var extent = SIMD2<Float>.zero
        func include(_ rect: SIMD4<Float>) {
            extent.x = max(extent.x, rect.x + rect.z)
            extent.y = max(extent.y, rect.y + rect.w)
        }
        for el in cap.timelineElements { if let q = el.initialQ { include(q.rectPt) } }
        for node in cap.semantic.nodes { include(node.geometry.rectPt) }
        return SIMD2(extent.x > 1 ? extent.x : 800, extent.y > 1 ? extent.y : 600)
    }

    public func observedFrameIndex(_ local: Int) -> UInt64 { runecap.observedFrameIndex(local) }
    public func localFrameIndex(_ observed: UInt64) -> Int? { runecap.localFrameIndex(observed) }
    public func frameIntervalMS(_ local: Int) -> Float? { intervals[observedFrameIndex(local)] }
    public func observedIntervalMS(_ observed: UInt64) -> Float? { intervals[observed] }
    public func frameActivity(_ local: Int) -> Float { activity.indices.contains(local) ? activity[local] : 0 }
    public func frameHasJump(_ local: Int) -> Bool { jumps.indices.contains(local) && jumps[local] }
    public func suspicious(at local: Int) -> [Runecap.Finding] { suspiciousFrames.filter { $0.retainedFrame == local } }

    public func nextSuspiciousRetained(from local: Int, direction: Int) -> Int? {
        let frames = suspiciousFrames.lazy.compactMap(\.retainedFrame)
        if direction >= 0 { return frames.first(where: { $0 > local }) ?? frames.first }
        return frames.last(where: { $0 < local }) ?? frames.last
    }

    public func semanticNode(_ id: UInt32) -> Runecap.SemanticNode? {
        semantics[id].map { runecap.semantic.nodes[$0] }
    }

    public func elementName(_ id: UInt32) -> String? { names[id] ?? semanticNode(id)?.staticName }

    private func reconstruct(before local: Int) -> [UInt32: Runecap.Quantized] {
        let seed = checkpoints.last(where: { $0.frame <= local })
        var state: [UInt32: Runecap.Quantized] = [:]
        if let seed {
            state.reserveCapacity(seed.entries.count)
            for entry in seed.entries { state[entry.id] = entry.q }
        } else {
            state = runecap.initialState()
        }
        for i in (seed?.frame ?? 0)..<local {
            for delta in runecap.timelineFrames[i].deltas { Self.apply(delta, to: &state) }
        }
        return state
    }

    private func elements(_ state: [UInt32: Runecap.Quantized]) -> [ElementState] {
        state.map { ElementState(id: $0.key, staticName: elementName($0.key), shot: $0.value) }
            .sorted { $0.id < $1.id }
    }

    public func frameElements(_ local: Int) -> [ElementState] {
        guard retainedFrameCount > 0 else { return [] }
        return elements(reconstruct(before: min(retainedFrameCount - 1, max(0, local)) + 1))
    }

    public func frameDeltas(_ local: Int) -> [ElementDelta] { frameSnapshot(local).deltas }

    public func frameSnapshot(_ local: Int) -> (elements: [ElementState], deltas: [ElementDelta]) {
        guard runecap.timelineFrames.indices.contains(local) else { return ([], []) }
        var state = reconstruct(before: local)
        var touched: [UInt32: (previous: Runecap.Quantized?, jump: Bool)] = [:]
        for delta in runecap.timelineFrames[local].deltas {
            let id = delta.id
            if touched[id] == nil { touched[id] = (state[id], delta.jump) }
            else if delta.jump { touched[id]?.jump = true }
            Self.apply(delta, to: &state)
        }
        var changes = touched.map { id, entry in
            ElementDelta(id: id, staticName: elementName(id), before: entry.previous, after: state[id], jump: entry.jump)
        }
        changes.sort {
            if $0.jump != $1.jump { return $0.jump }
            if $0.distancePt != $1.distancePt { return $0.distancePt > $1.distancePt }
            return $0.id < $1.id
        }
        return (elements(state), changes)
    }

    public func elementTrail(id: UInt32, centerFrame: Int, halfWindow: Int) -> [TrailSample] {
        guard retainedFrameCount > 0 else { return [] }
        let center = min(retainedFrameCount - 1, max(0, centerFrame))
        let radius = min(retainedFrameCount, max(0, halfWindow))
        let start = max(0, center - radius), end = min(retainedFrameCount, center + radius + 1)
        let seed = checkpoints.last(where: { $0.frame <= start })
        var q: Runecap.Quantized?
        if let seed { q = seed.entries.first(where: { $0.id == id })?.q }
        else { q = runecap.initialState()[id] }
        var samples: [TrailSample] = []
        for i in (seed?.frame ?? 0)..<end {
            var jump = false
            for delta in runecap.timelineFrames[i].deltas where delta.id == id {
                q = delta.applying(to: q)
                jump = jump || delta.jump
            }
            if let q, i >= start {
                samples.append(.init(localFrame: i, observedFrame: observedFrameIndex(i), shot: q, jump: jump))
            }
        }
        return samples
    }

    public func freezeTimeBoxes() -> [ElementState] {
        runecap.semantic.nodes.map { ElementState(id: $0.id, staticName: $0.staticName, shot: $0.geometry) }
    }
}

extension Runecap.Quantized {
    func distancePt(to other: Self) -> Float {
        let a = rectPt, b = other.rectPt
        return max(abs(a.x - b.x), abs(a.y - b.y), abs((a.x + a.z) - (b.x + b.z)),
                   abs((a.y + a.w) - (b.y + b.w)))
    }
}
