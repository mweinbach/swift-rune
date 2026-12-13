import RuneMotion

extension Runtime {
    /// Both renderers use the same order. A binding replaces the authored
    /// scalar, then a loop adds a sweep. A completed turn lands on the
    /// exact base to avoid a discontinuity when the finite track is removed.
    private func livePaintBase(_ base: Float, node: borrowing FlatNode,
                               target: BoundLiveProperty.Target, prop: Prop<Float>) -> Float {
        guard let binding = node.el._cold?.liveBindings?.first(where: { $0.target == target }) else {
            return base
        }
        let key = LiveKey(path: node.path, target: target).id
        let sampled = liveStore.get(key, prop) ?? binding.peekF32() ?? base
        return sampled.isFinite ? sampled : 0
    }

    func paintConicAngle(_ base: Float, node: borrowing FlatNode, sample: LoopSampleResult?) -> Float {
        let tau = 2 * Float.pi
        let looped = node.el.loopingSpec == nil ? 0 : sample?.conicAngle ?? 0
        let angle = livePaintBase(base, node: node, target: .conicAngle, prop: Props.CONIC_ANGLE)
            + (looped >= tau ? 0 : looped)
        guard angle.isFinite else { return 0 }
        let wrapped = angle.truncatingRemainder(dividingBy: tau)
        let positive = wrapped < 0 ? wrapped + tau : wrapped
        return positive < tau ? positive : 0
    }

    func paintDashPhase(_ base: Float, length: Float, node: borrowing FlatNode, sample: LoopSampleResult?) -> Float {
        let phase = livePaintBase(base, node: node, target: .dashPhase, prop: Props.DASH_PHASE)
        let fraction = node.el.loopingSpec == nil ? 0 : sample?.dashPhase ?? 0
        return phase + (fraction >= 1 ? 0 : fraction * length)
    }

    func paintLoop(for node: borrowing FlatNode) -> LoopSampleResult? {
        guard node.el.loopingSpec != nil else { return nil }
        return sampleLoopPresentation(id: node.nodeId, nodeSize: node.targetRect.size, wallNow: currentTime)
    }
}
