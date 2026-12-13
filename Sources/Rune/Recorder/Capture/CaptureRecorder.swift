/// Maps runtime identities to monotonically allocated local IDs. Only local
/// IDs are serialized. Removed IDs are never silently reused after pruning.
public struct CaptureIDTable: Sendable {
    private var nextID: UInt32 = 0
    private var locals: [RewindStableKey: UInt32] = [:]

    public init() {}
    public var count: Int { locals.count }
    public var isEmpty: Bool { locals.isEmpty }
    public var approximateBytes: Int { locals.capacity * (MemoryLayout<(RewindStableKey, UInt32)>.stride + 4) }
    public func get(_ nodeID: UInt64) -> UInt32? { getKey(.raw(nodeID)) }
    func getKey(_ key: RewindStableKey) -> UInt32? { locals[key] }

    public mutating func intern(_ nodeID: UInt64) -> UInt32 {
        internKey(.raw(nodeID))
    }

    mutating func internKey(_ key: RewindStableKey) -> UInt32 {
        if let id = locals[key] { return id }
        if nextID < .max { nextID += 1 }
        if count < Runecap.maxIDTableEntries { locals[key] = nextID }
        return nextID
    }

    public mutating func retainIDs(_ ids: Set<UInt32>) {
        locals = locals.filter { ids.contains($0.value) }
        if locals.capacity > 256 && count * 4 <= locals.capacity {
            locals = Dictionary(uniqueKeysWithValues: locals.map { ($0.key, $0.value) })
        }
    }

    public mutating func clear() {
        nextID = 0
        locals.removeAll(keepingCapacity: locals.capacity <= 256)
    }
}

/// A bounded FIFO. Overwriting entries promptly releases old metadata,
/// including the arrays in potentially large semantic deltas.
private struct CaptureRing<Value: Sendable>: Sendable {
    let capacity: Int
    private var start = 0
    private var items: [Value] = []
    private(set) var observed: UInt64 = 0
    private(set) var dropped: UInt64 = 0

    init(_ capacity: Int) { self.capacity = capacity }

    var ordered: [Value] {
        if start == 0 { return items }
        return Array(items[start...] + items[..<start])
    }

    mutating func append(_ value: Value) {
        observed.addClamped(1)
        if items.count < capacity {
            items.append(value)
        } else {
            dropped.addClamped(1)
            if capacity > 0 {
                items[start] = value
                start = (start + 1) % capacity
            }
        }
    }

    func resized(_ capacity: Int) -> Self {
        var next = Self(capacity)
        next.items = Array(ordered.suffix(capacity))
        next.observed = observed
        next.dropped = dropped
        next.dropped.addClamped(items.count - next.items.count)
        return next
    }
}

/// Optional capture telemetry. Event classification discards input contents
/// before anything enters the ring, even when focus is outside secure fields.
public struct CaptureRecorder: Sendable {
    public enum WindowEvent: Sendable, Equatable {
        case key, ime, modifiersChanged
        case pointerButton(pressed: Bool)
        case pointerMoved, pointerEntered, pointerLeft, wheel, touch
        case pinchGesture, rotationGesture, doubleTapGesture
        case focused(Bool), occluded(Bool)
        case resized(width: UInt32, height: UInt32)
        case scaleFactorChanged(Double)
        case moved, closeRequested
    }

    public let policy: Runecap.PrivacyPolicy
    public internal(set) var idTable = CaptureIDTable()
    public private(set) var omitted = Runecap.OmittedInputs()
    private var nextIntervalFrame: UInt64 = 1
    private var intervals = CaptureRing<Runecap.FrameInterval>(Runecap.maxIntervals)
    private var perf = CaptureRing<Runecap.PerfObservation>(Runecap.maxPerfObservations)
    private var events = CaptureRing<Runecap.ObservedEvent>(Runecap.maxObservedEvents)
    private var deltas = CaptureRing<Runecap.SemanticDelta>(min(64, Runecap.maxSemanticDeltas))
    private var lastSemantic: Runecap.SemanticSnapshot?
    private var secureHistory: Set<UInt32> = []

    public init(policy: Runecap.PrivacyPolicy = .strict) { self.policy = policy }

    public var observedEvents: [Runecap.ObservedEvent] { events.ordered }
    public var frameIntervals: [Runecap.FrameInterval] { intervals.ordered }
    public var perfObservations: [Runecap.PerfObservation] { perf.ordered }
    public var semanticDeltas: [Runecap.SemanticDelta] {
        deltas.ordered.map { $0.sanitized(from: policy, to: policy, secure: secureHistory) }
    }

    public func withMaxIntervals(_ count: Int) -> Self {
        var copy = self
        copy.intervals = intervals.resized(max(0, min(count, Runecap.maxIntervals)))
        return copy
    }

    private static func quantizedMS(_ ms: Float) -> Float? {
        guard ms.isFinite, ms >= 0 else { return nil }
        let scaled = (ms * 100).rounded()
        return scaled.isFinite ? scaled / 100 : ms
    }

    public mutating func recordFrameIntervalMS(_ ms: Float) {
        let index = nextIntervalFrame
        nextIntervalFrame.addClamped(1)
        recordFrameInterval(at: index, ms: ms)
    }

    public mutating func recordFrameInterval(at frameIndex: UInt64, ms: Float) {
        guard let dt = Self.quantizedMS(ms) else { return }
        var next = frameIndex
        next.addClamped(1)
        nextIntervalFrame = max(nextIntervalFrame, next)
        intervals.append(.init(frameIndex: frameIndex, dtMS: dt))
    }

    public mutating func recordPerfObservation(
        frameIndex: UInt32, kind: String, valueMS: Float? = nil, detailCode: String = ""
    ) {
        perf.append(.init(frameIndex: frameIndex, kind: kind, valueMS: valueMS.flatMap(Self.quantizedMS),
                          detailCode: detailCode))
    }

    public mutating func recordWindowEvent(
        _ event: WindowEvent, frameIndex: UInt32, secureFocus: Bool
    ) {
        let kind: Runecap.EventKind
        switch event {
        case .ime:
            omitted.imeTextEvents.addClamped(1)
            return
        case .key, .modifiersChanged:
            omitted.keyEvents.addClamped(1)
            if event == .key && secureFocus { omitted.secureEvents.addClamped(1) }
            return
        case .pointerButton(let pressed): kind = .pointerButton(pressed: pressed)
        case .pointerMoved, .pointerEntered, .pointerLeft: kind = .pointerMove
        case .wheel: kind = .wheel
        case .touch: kind = .touch
        case .pinchGesture, .rotationGesture, .doubleTapGesture: kind = .gesture
        case .focused(let value): kind = .focused(value)
        case .occluded(let value): kind = .occluded(value)
        case .resized(let width, let height): kind = .resized(width: width, height: height)
        case .scaleFactorChanged(let scale):
            let q = scale.isFinite && scale > 0 ? min(Double(UInt32.max), max(1, (scale * 1_000).rounded())) : 1_000
            kind = .scaleFactorChanged(scaleQ: UInt32(q))
        case .closeRequested: kind = .closeRequested
        case .moved: return
        }
        if secureFocus {
            switch kind {
            case .pointerMove, .pointerButton, .touch:
                omitted.secureEvents.addClamped(1)
                return
            default: break
            }
        }
        events.append(.init(frameIndex: frameIndex, kind: kind))
    }

    public mutating func noteExternalPayloadOmitted() { omitted.externalPayloads.addClamped(1) }

    mutating func observeSemantic(_ snapshot: Runecap.SemanticSnapshot, unmarked: UInt64, secure: UInt64) {
        omitted.unmarkedKeys = max(omitted.unmarkedKeys, unmarked)
        omitted.secureNodes = max(omitted.secureNodes, secure)
        for node in snapshot.nodes where node.flags.secure { secureHistory.insert(node.id) }
        if let previous = lastSemantic {
            if previous.revision == snapshot.revision {
                lastSemantic = snapshot
                return
            }
            let delta = previous.diff(to: snapshot)
            if !delta.added.isEmpty || !delta.updated.isEmpty || !delta.removed.isEmpty {
                deltas.append(delta)
            }
        }
        lastSemantic = snapshot
        var keep = Set(snapshot.nodes.map(\.id))
        for delta in deltas.ordered {
            keep.formUnion(delta.added.map(\.id))
            keep.formUnion(delta.updated.map(\.node.id))
            keep.formUnion(delta.removed)
        }
        idTable.retainIDs(keep)
        secureHistory.formIntersection(keep)
    }

    func apply(to cap: inout Runecap, target: Runecap.PrivacyPolicy, secure: Set<UInt32>) {
        if !intervals.ordered.isEmpty {
            cap.frameIntervals = intervals.ordered
            cap.coverage.observedIntervals = intervals.observed
            cap.coverage.droppedIntervals = intervals.dropped
        }
        cap.perfObservations = perf.ordered
        cap.coverage.observedPerfObservations = perf.observed
        cap.coverage.droppedPerfObservations = perf.dropped
        cap.observedEvents = events.ordered
        cap.coverage.observedEvents = events.observed
        cap.coverage.droppedEvents = events.dropped
        let hidden = secureHistory.union(secure)
        cap.semanticDeltas = deltas.ordered.map { $0.sanitized(from: policy, to: target, secure: hidden) }
        cap.coverage.observedSemanticDeltas = deltas.observed
        cap.coverage.droppedSemanticDeltas = deltas.dropped
    }
}

extension Runecap.SemanticDelta {
    func sanitized(
        from recorded: Runecap.PrivacyPolicy, to target: Runecap.PrivacyPolicy, secure: Set<UInt32>
    ) -> Self {
        func clean(_ node: inout Runecap.SemanticNode) {
            guard let name = node.staticName else { return }
            if node.flags.secure || secure.contains(node.id) ||
                (recorded.allowsKey(name) && !target.allowsKey(name)) {
                node.staticName = nil
            }
        }
        var result = self
        for i in result.added.indices { clean(&result.added[i]) }
        for i in result.updated.indices { clean(&result.updated[i].node) }
        return result
    }
}
