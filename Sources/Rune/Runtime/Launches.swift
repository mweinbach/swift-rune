import RuneMotion

extension Tx {
    /// Launch an element from a field and hold a shared visibility gate at zero
    /// until the last launch using it has landed or missed its destination.
    public mutating func launchGated(_ source: String, to destination: String, gate: Live<Float>) {
        var gates = launchGates
        gates[launches.count] = gate
        runtimeActions["launchGates"] = gates
        launch(source, to: destination)
    }

    // Keep the public Swift array of launch pairs source compatible.
    var launchGates: [Int: Live<Float>] {
        runtimeActions["launchGates"] as? [Int: Live<Float>] ?? [:]
    }

    mutating func mergeLaunchGates(_ addition: Tx) {
        guard let source = addition.runtimeActions["launchGates"] as? [Int: Live<Float>] else { return }
        var gates = launchGates
        for (i, gate) in source { gates[launches.count + i] = gate }
        runtimeActions["launchGates"] = gates
    }
}

/// Information retained from the last drawn field while its destination is
/// being measured. Coordinates are screen points throughout the handoff.
struct LaunchSlot {
    var source: NodeId
    var visible: MotionRect
    var clip: MotionRect?
    var hiddenTop: Float = 0

    /// A deeply scrolled field can put the entire new bubble above the
    /// viewport. Feed it from the top edge in that case. Otherwise unroll the
    /// hidden lines progressively as the flight rises.
    mutating func adjustTakeoff(origin: inout Vec2, inset: Float, height: Float, zoom: Float) {
        guard let clip else { return }
        let top = origin.y - inset * zoom
        if top + height * zoom <= clip.top + 24 {
            origin.y = clip.top + inset * zoom
        } else {
            hiddenTop = max(0, clip.top - top)
        }
    }

    func paint(
        currentTop: Float, destinationTop: Float, height: Float, travel: Vec2,
        pixels: Float, zoom: Float, destination: SIMD4<Float>,
        topWidth: Float, topOrigin: Float
    ) -> (clip: SIMD4<Float>, width: SIMD4<Float>, origin: SIMD4<Float>) {
        var edges = NO_CLIP
        var widths = SIMD4<Float>.zero
        var origins = NO_CLIP
        let progress = min(travel.x, travel.y)
        let remaining = progress.isFinite ? 1 - min(1, max(0, progress)) : 0
        let hidden = clip == nil ? 0 : hiddenTop * remaining * pixels
        let feather = min(65_504, max(0, 16 * pixels * zoom))
        if hidden > 0.5 { edges.y = currentTop * pixels + hidden }
        let slotTop = edges.y
        let upward = visible.top * pixels >= destination.y - 1
        if upward {
            edges.y = max(slotTop, destination.y)
            widths.y = topWidth
            origins.y = topOrigin
        }
        let unroll = min(feather, hidden)
        let ramp = abs(topWidth > STOP_FADE_BIAS ? topWidth - STOP_FADE_BIAS : topWidth)
        if hidden > 0.5 && (!upward || (slotTop + unroll > edges.y &&
            (topWidth == 0 || slotTop + unroll > topOrigin + ramp))) {
            widths.y = -unroll
            origins.y = slotTop
        }
        if let clip, destinationTop < clip.bottom {
            edges.w = clip.bottom * pixels
            let below = (currentTop + height * zoom) * pixels - edges.w
            if below > 0.5 {
                widths.w = -min(feather, below)
                origins.w = edges.w
            }
        }
        return (edges, widths, origins)
    }
}

/// Per-window wait, takeoff and landing ownership. A gate can be shared by
/// multiple destinations, including ones still waiting for a view commit.
final class FlightLaunches {
    private struct Launch {
        var slot: LaunchSlot
        var target: String
        var gate: Live<Float>?
        // A label can supply takeoff geometry without owning a placeholder.
        var receiver: NodeId?
        var drawnClip: MotionRect?
        var drew = false
    }

    private struct Clearance {
        var source: NodeId
        var receiver: NodeId
        var began: Double
        var cleared: Double?
    }

    enum Visibility {
        case missing
        case clippedOut
        case visible(MotionRect)

        func overlaps(_ other: Visibility) -> Bool {
            switch (self, other) {
            case (.missing, _), (_, .missing):
                return true
            case (.clippedOut, _), (_, .clippedOut):
                return false
            case let (.visible(bubble), .visible(editor)):
                guard bubble.width > 0, bubble.height > 0, editor.width > 0, editor.height > 0 else { return true }
                // The full bubble must leave a four-point margin around the editor.
                return bubble.left < editor.right + 4 && bubble.right > editor.left - 4
                    && bubble.top < editor.bottom + 4 && bubble.bottom > editor.top - 4
            }
        }
    }

    private var next: UInt64 = 0
    private var waiting: [UInt64: Launch] = [:]
    private var flying: [NodeId: Launch] = [:]
    private var placeholders: [Clearance] = []

    var interactionBytes: Int {
        InteractionHeap.table(waiting) + InteractionHeap.table(flying) + placeholders.capacity * MemoryLayout<Clearance>.stride
    }

    private(set) var events: [String] = []
    var tracing = false
    weak var traceLandings: TraceLandings?

    var isEmpty: Bool { waiting.isEmpty && flying.isEmpty && placeholders.isEmpty && events.isEmpty }

    func drainEvents() -> [String] {
        defer { events.removeAll(keepingCapacity: true) }
        return events
    }

    deinit { cancelAll() }

    private func trace(_ event: String, _ target: String, slot: LaunchSlot? = nil,
                       start: MotionRect? = nil, to: MotionRect? = nil, reason: String? = nil) {
        traceLandings?.launches.append(LaunchTraceRecord(event: event, target: target,
            from: slot?.visible, clip: slot?.clip, start: start, to: to, reason: reason))
        guard tracing else { return }
        events.append("launch \(event) \(target)" + (reason.map { " \($0)" } ?? ""))
    }

    @discardableResult
    private func release(_ gate: Live<Float>?) -> Bool {
        guard let gate else { return false }
        if waiting.values.contains(where: { $0.gate?.source === gate.source }) ||
            flying.values.contains(where: { $0.gate?.source === gate.source }) { return false }
        return gate.set(1)
    }

    func wait(slot: LaunchSlot, target: String, gate: Live<Float>?, sourceIsEditor: Bool = true) -> UInt64 {
        next &+= 1
        waiting[next] = Launch(slot: slot, target: target, gate: gate,
                               receiver: sourceIsEditor ? slot.source : nil)
        gate?.set(0)
        trace("ask", target, slot: slot)
        return next
    }

    func reject(_ gate: Live<Float>?, target: String, reason: String) {
        trace("miss", target, reason: reason)
        release(gate)
    }

    func miss(_ ticket: UInt64, reason: String) {
        guard let request = waiting.removeValue(forKey: ticket) else { return }
        reject(request.gate, target: request.target, reason: reason)
    }

    func takeOff(_ ticket: UInt64, id: NodeId, slot: LaunchSlot, now: Double,
                 start: MotionRect? = nil, to: MotionRect? = nil) {
        guard var request = waiting.removeValue(forKey: ticket) else { return }
        request.slot = slot
        let prior = flying.updateValue(request, forKey: id)
        release(prior?.gate)
        placeholders.removeAll {
            $0.source == slot.source || $0.receiver == request.receiver || Self.expired($0, at: now)
        }
        if let receiver = request.receiver {
            placeholders.append(Clearance(source: slot.source, receiver: receiver, began: now))
        }
        trace("takeoff", request.target, slot: slot, start: start, to: to)
    }

    func slot(for id: NodeId) -> LaunchSlot? { flying[id]?.slot }

    func noteDrawnClip(_ clip: MotionRect, for id: NodeId) {
        flying[id]?.drawnClip = clip
    }

    func clip(for id: NodeId) -> MotionRect? { flying[id]?.drawnClip }

    var holdsPlaceholder: Bool { !placeholders.isEmpty }

    func placeholderBound(to receiver: NodeId) -> NodeId? {
        placeholders.last { $0.receiver == receiver }?.source
    }

    func clearPlaceholders() {
        placeholders.removeAll()
    }

    /// Resolve pending sources before takeoff. An airborne launch can also
    /// follow a card rematched while its destination remains mounted.
    func rebindReceivers(isMounted: (NodeId) -> Bool, receiver: (NodeId) -> NodeId) {
        for (ticket, launch) in waiting where launch.receiver != nil {
            waiting[ticket]?.receiver = receiver(launch.slot.source)
        }
        for index in placeholders.indices {
            let entry = placeholders[index]
            if flying.contains(where: { $0.value.slot.source == entry.source && isMounted($0.key) }) {
                placeholders[index].receiver = receiver(entry.receiver)
            }
        }
        // A newer takeoff replaces any earlier binding to the same editor.
        var index = 0
        while index < placeholders.count {
            let id = placeholders[index].receiver
            if placeholders[(index + 1)...].contains(where: { $0.receiver == id }) {
                placeholders.remove(at: index)
            } else {
                index += 1
            }
        }
    }

    func cancelAll() {
        let gates = waiting.values.compactMap(\.gate) + flying.values.compactMap(\.gate)
        waiting.removeAll()
        flying.removeAll()
        placeholders.removeAll()
        for gate in gates { gate.set(1) }
    }

    /// Release before paint, including on a frame that skips past the spring
    /// tail. The caller samples any changed Live bindings on this same frame.
    func releaseLanded(
        _ active: Set<NodeId>, reduced: Bool,
        settled: (NodeId) -> Bool
    ) -> Bool {
        if reduced { clearPlaceholders() }
        var released: [Live<Float>] = []
        for (id, launch) in flying {
            if reduced || !active.contains(id) {
                flying.removeValue(forKey: id)
                trace("land", launch.target)
            } else if launch.gate != nil, launch.drew, settled(id) {
                flying[id]?.gate = nil
            } else {
                continue
            }
            if let gate = launch.gate { released.append(gate) }
        }
        var flipped = false
        for gate in released { if release(gate) { flipped = true } }
        return flipped
    }

    private static func expired(_ entry: Clearance, at now: Double) -> Bool {
        guard let cleared = entry.cleared else { return false }
        return now - cleared >= 0.12
    }

    /// Missing geometry keeps the placeholder hidden. A painted bubble
    /// clipped entirely behind a seam is disjoint. A true retarget across
    /// the editor interrupts the fade until the last bubble clears it again.
    func painted(at now: Double, visible: (NodeId) -> Visibility, mounted: (NodeId) -> Bool) {
        for (id, launch) in flying where !launch.drew {
            if case .missing = visible(id) { continue }
            flying[id]?.drew = true
        }
        for index in placeholders.indices {
            let entry = placeholders[index]
            let occupied = waiting.values.contains { $0.slot.source == entry.source }
                || flying.contains { id, launch in
                    launch.slot.source == entry.source && visible(id).overlaps(visible(entry.receiver))
                }
            if occupied {
                placeholders[index].cleared = nil
            } else if entry.cleared == nil {
                placeholders[index].cleared = max(now, entry.began + 0.08)
            }
        }
        placeholders.removeAll { entry in
            if Self.expired(entry, at: now) { return true }
            return !mounted(entry.receiver)
                && !waiting.values.contains { $0.slot.source == entry.source }
                && !flying.values.contains { $0.slot.source == entry.source }
        }
        for id in flying.keys where flying[id]?.drawnClip != nil {
            flying[id]?.drawnClip = nil
        }
    }

    func placeholderAlpha(_ id: NodeId, now: Double, reduced: Bool) -> Float {
        guard !reduced, let state = placeholders.last(where: { $0.receiver == id }) else { return 1 }
        guard let start = state.cleared else { return 0 }
        let u = max(0, min(1, Float((now - start) / 0.12)))
        return u * u * (3 - 2 * u)
    }

    func placeholderFading(now: Double, reduced: Bool) -> Bool {
        !reduced && placeholders.contains { !Self.expired($0, at: now) }
    }
}
