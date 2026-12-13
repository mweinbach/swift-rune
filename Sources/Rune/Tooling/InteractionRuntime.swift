/// Measurements of one handler. Input arrival stays associated with the
/// originating event, even if an action queued another action in its turn.
struct InteractionHandlerTiming {
    let note: InteractionNote
    let startedNs: UInt64
    let arrivedNs: UInt64?
}

extension Runtime {
    /// Label the nearest keyed ancestor covering at least half the viewport.
    internal func interactionPage(at path: String?) -> String? {
        let area = max(1, viewport.x * viewport.y * 0.5)
        var index = path.flatMap { nodeByPath[$0] }
        while let i = index, flatNodes.indices.contains(i) {
            let node = flatNodes[i]
            if node.key != nil && node.targetRect.width * node.targetRect.height >= area {
                return node.path
            }
            index = node.ancestorIndex
        }
        return nil
    }

    /// Count rebuilt descendants once, propagating through anonymous wrappers.
    /// A named parent that mostly repeats one large named child loses its slot
    /// in the three most expensive subtrees.
    internal func interactionRebuilt() -> [(String, Int)] {
        let tracker = perfWatch.interaction
        var count = [Int](repeating: 1, count: flatNodes.count)
        for span in tracker.reused {
            for i in span.clamped(to: count.indices) { count[i] = 0 }
        }
        var largest = [Int](repeating: 0, count: count.count)
        var top: [Int] = []
        for i in flatNodes.indices.reversed() {
            let keyed = flatNodes[i].key != nil
            if keyed && count[i] > 0 && Double(largest[i]) < Double(count[i]) * 0.9 {
                // Equal costs prefer the earliest node in tree order.
                let rank = top.firstIndex { count[i] >= count[$0] } ?? top.count
                if rank < 3 {
                    top.insert(i, at: rank)
                    if top.count > 3 { top.removeLast() }
                }
            }
            if let parent = flatNodes[i].ancestorIndex {
                count[parent] += count[i]
                largest[parent] = max(largest[parent], keyed ? count[i] : largest[i])
            }
        }
        return top.map { (tracker.names.control(path: flatNodes[$0].path).text, count[$0]) }
    }

    @inline(__always)
    internal func beginInteraction(_ action: String, _ rank: UInt8, _ path: String?) -> InteractionHandlerTiming? {
        guard InteractionGate.isOn else { return nil }
        return makeInteractionTiming(action, rank, path)
    }

    @inline(never)
    private func makeInteractionTiming(_ action: String, _ rank: UInt8, _ path: String?) -> InteractionHandlerTiming {
        let tracker = perfWatch.interaction
        let control = path.map { tracker.names.control(path: $0) } ?? tracker.names.fixed("window")
        let route = tracker.names.route(page: interactionPage(at: path), modal: activeModalPath)
        let note = InteractionNote(route: route, control: control, action: action, rank: rank)
        if tracker.isBreached(note) { InteractionSampler.hurry() }
        let arrival = InputTime.arrival().flatMap { UInt64(exactly: ($0 * 1_000_000_000).rounded()) }
        return InteractionHandlerTiming(note: note, startedNs: RuneExecutionContext.uptimeNanoseconds,
                                        arrivedNs: arrival)
    }

    @inline(__always)
    internal func endInteraction(_ timing: InteractionHandlerTiming?) {
        guard let timing else { return }
        let elapsed = max(timing.startedNs, RuneExecutionContext.uptimeNanoseconds) - timing.startedNs
        perfWatch.interaction.noted(note: timing.note, arrivedNs: timing.arrivedNs,
                                    startedNs: timing.startedNs, handlerMs: Double(elapsed) / 1_000_000)
    }

    /// Finish an unsubmitted frame and publish any incomplete rollup before
    /// returning from an explicitly instrumented headless run.
    internal func interactionFlush(wait: Bool = true) {
        guard InteractionGate.isOn else { return }
        let tracker = perfWatch.interaction
        if case .built(let built) = tracker.currentFrameState {
            interactionPresented(submittedNs: built.atNs, slowMs: InteractionGate.slowMilliseconds)
        }
        tracker.publishRollup(at: RuneExecutionContext.uptimeNanoseconds, force: true)
        if wait { InteractionOutbox.flush() }
    }
}
