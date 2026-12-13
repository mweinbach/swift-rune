import RuneMotion

extension El {
    /// The bound value replaces width in layout points. Siblings, wrapping
    /// text, hit boxes and scroll extents follow every sampled size.
    public func liveWidth(_ binding: Binding<Float>) -> Self { bindLive(.width, binding) }
    public func liveWidth(_ value: Live<Float>) -> Self { liveWidth(Binding(live: value)) }
    public func liveWidth(_ tween: Tween<Float>) -> Self { liveWidth(tween.binding) }

    /// The bound value replaces height in layout points.
    public func liveHeight(_ binding: Binding<Float>) -> Self { bindLive(.height, binding) }
    public func liveHeight(_ value: Live<Float>) -> Self { liveHeight(Binding(live: value)) }
    public func liveHeight(_ tween: Tween<Float>) -> Self { liveHeight(tween.binding) }

    var hasLiveSize: Bool { _cold?.liveBindings?.contains { $0.target.isSize } == true }
}

extension Props {
    static let LIVE_W = Prop<Float>(id: PropId(103), propClass: .shape, name: "live-width")
    static let LIVE_H = Prop<Float>(id: PropId(104), propClass: .shape, name: "live-height")
}

extension BoundLiveProperty.Target {
    var isSize: Bool { self == .width || self == .height }
    var sizeProp: Prop<Float> { self == .width ? Props.LIVE_W : Props.LIVE_H }
}

@inline(__always)
func sanitizedLiveSize(_ value: Float) -> Float? {
    guard value.isFinite else { return nil }
    return value <= 0 ? 0 : min(value, 1_000_000)
}

struct LiveSizeSlot: Hashable {
    let node: NodeId
    let target: BoundLiveProperty.Target
}

struct LiveSizeSample {
    let source: UInt64
    var points: Float
}

extension RetainedLayoutCoordinator {
    /// Preserve the sampled animation pose through an ordinary view rebuild.
    /// Replacing a binding at the same key starts from the new source.
    func applyLiveSize<State>(
        of el: borrowing El<State>, to style: inout LayoutStyle,
        id: NodeId, sampleLiveScalar: ((LiveSource) -> Float)? = nil
    ) {
        guard let bindings = el._cold?.liveBindings else { return }
        for binding in bindings where binding.target.isSize {
            let key = LiveSizeSlot(node: id, target: binding.target)
            let sampled = liveSizes[key]
            let points: Float
            if let sampled, sampled.source == binding.source.id, binding.enter != nil && binding.source.linearSpec == nil {
                points = sampled.points
            } else if let raw = sampleLiveScalar?(binding.source) ?? binding.source.linearSpec?.from.l0 ?? binding.peekF32(),
                      let v = sanitizedLiveSize(raw) {
                points = v
                liveSizes[key] = LiveSizeSample(source: binding.source.id, points: v)
            } else if let sampled, sampled.source == binding.source.id {
                points = sampled.points
            } else { continue }
            if binding.target == .width { style.width = .points(points) }
            else { style.height = .points(points) }
        }
    }

    func retainMountedSizes<State>(in runtime: Runtime<State>) {
        armLiveIndex(in: runtime)
        if !liveTextModes.isEmpty {
            liveTextModes = liveTextModes.filter { id, sample in
                guard let i = runtime.nodeIndexById[id],
                      runtime.flatNodes[i].el._cold?.liveTextLayout?.reflow == true,
                      let source = runtime.flatNodes[i].el.liveText else { return false }
                return sample.source == ObjectIdentifier(source)
            }
        }
        if liveSizes.isEmpty { return }
        liveSizes = liveSizes.filter { key, sample in
            guard let index = runtime.nodeIndexById[key.node] else { return false }
            return runtime.flatNodes[index].el.liveBindings.contains {
                $0.target == key.target && $0.source.id == sample.source
            }
        }
    }
}

extension Runtime {
    /// Named bindings can be springing between two view commits even if
    /// the host has not yet updated its aggregate animation flag.
    var hasLiveSizeSprings: Bool {
        guard liveStore.isAnimating else { return false }
        for key in retainedLayout.liveSizes.keys {
            guard let index = nodeIndexById[key.node] else { continue }
            let id = LiveKey(path: flatNodes[index].path, target: key.target).id
            if liveStore.isAnimating(id, key.target.sizeProp) { return true }
        }
        return false
    }

    /// Follow only the mounted size bindings. Other live publications, or a
    /// held spring that did not advance, cost no Taffy pass.
    func updateLiveSizes() -> Bool {
        if retainedLayout.liveSizes.isEmpty { return false }
        var changed = false
        for (key, current) in retainedLayout.liveSizes {
            guard let i = nodeIndexById[key.node] else { continue }
            let node = flatNodes[i]
            let id = LiveKey(path: node.path, target: key.target).id
            guard let raw = liveStore.get(id, key.target.sizeProp), let v = sanitizedLiveSize(raw),
                  current.points != v else { continue }
            retainedLayout.liveSizes[key] = LiveSizeSample(source: current.source, points: v)
            changed = true
        }
        return changed
    }
}
