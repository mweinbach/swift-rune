import RuneMotion

extension Runtime {
    /// Offset and scale trajectories were sampled around the old transform
    /// origin. Land them before committing new style targets so an animation
    /// authored in the same commit still starts normally.
    internal func cancelOriginSprings(_ id: NodeId, path: String) {
        func cancel<T: Animatable>(_ prop: Prop<T>) {
            if scene.store.isAnimating(id, prop), let target = scene.store.target(id, prop) {
                scene.snap(id, prop, target)
            }
        }
        cancel(Props.OFFSET)
        cancel(Props.SCALE)
        cancel(Props.UNIFORM_SCALE)

        // Swift keeps bindings on a second store so multiple runtimes can
        // subscribe to the same source without changing its authored value.
        func cancelLive<T: Animatable>(_ binding: BoundLiveProperty.Target, _ prop: Prop<T>) {
            let key = LiveKey(path: path, target: binding).id
            if liveStore.isAnimating(key, prop), let target = liveStore.target(key, prop) {
                liveStore.snap(key, prop, to: target)
            }
        }
        if liveStore.activeLen != 0 {
            cancelLive(.offset, Props.OFFSET)
            cancelLive(.scale, Props.SCALE)
        }
    }

    /// The binding has disappeared while the element is still mounted. Reveal
    /// its current authored value even when an ordinary, now exposed track was
    /// already heading there. The caller also removes the separate live slot.
    internal func restoreUnboundLive(_ key: LiveKey) {
        guard let i = nodeByPath[key.path], flatNodes.indices.contains(i),
              lastCommittedSpecs.indices.contains(i) else { return }
        let id = flatNodes[i].nodeId
        let spec = lastCommittedSpecs[i]
        guard spec.id == id else { return }
        switch key.target {
        case .offset: scene.snap(id, Props.OFFSET, spec.offset)
        case .scale: scene.snap(id, Props.UNIFORM_SCALE, 1)
        case .opacity: scene.snap(id, Props.OPACITY, spec.opacity)
        case .rotation: scene.snap(id, Props.ROTATE, spec.rotate)
        case .rotateY: scene.snap(id, Props.ROTATE_Y, spec.rotateY)
        case .rotateX: scene.snap(id, Props.ROTATE_X, spec.rotateX)
        case .blur: scene.snap(id, Props.BLUR, Blur(spec.blur))
        case .fill, .textColor, .borderColor, .shadowColor, .gradientTop, .gradientBottom,
             .trim, .rect, .motionBlur, .motionBlurAffine, .conicAngle, .dashPhase, .iconProgress, .width, .height, .widthFrac, .heightFrac:
            // These channels have no shared trajectory with the authored spec.
            break
        }
    }

    internal func presentedRotation(_ el: borrowing El<State>, path: String, base: Float) -> Float {
        guard let binding = el._cold?.liveRotationBinding else { return base }
        let id = LiveKey(path: path, target: .rotation).id
        let sampled = liveStore.get(id, Props.ROTATE) ?? binding.peekF32() ?? base
        return sampled.isFinite ? sampled : 0
    }
}
