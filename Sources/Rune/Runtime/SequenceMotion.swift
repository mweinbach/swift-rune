// crates/rune/src/runtime/{commit/apply,motion/tracks/loops}.rs
import RuneMotion

extension Runtime {
    /// A waiting one-shot and a playing sequence drive the transform directly.
    /// Once finished, the final beat becomes part of the ordinary style target
    /// so later changes can spring to it without replaying the sequence.
    func prepareSequenceTargets(
        _ spec: inout NodeSpec, element: borrowing El<State>, animate: Bool
    ) {
        let id = spec.id
        let prior = loopRuntime.tracks[id]
        let rest: Beat?
        if case .sequence(let sequence) = element.loopingSpec?.kind, sequence.moves {
            rest = sequence.rest()
        } else {
            // Dropping the sequence lets the element animate home from the
            // current pose. A loop that has already let go owns no channels.
            guard let prior, case .sequence = prior.spec.kind,
                  prior.motion(at: scene.store.nodeTime(id), reduced: reducedMotion) != nil else { return }
            rest = nil
        }
        // A rebuild during playback must not start a competing spring to the
        // final beat. Keep the last sample until stepSequenceMotion runs.
        let playing = rest != nil && prior?.runs(at: scene.store.nodeTime(id), reducedMotion: reducedMotion) == true
        if !element.liveBindings.contains(where: { $0.target == .offset }) {
            if playing, let current = scene.get(id, Props.OFFSET) {
                spec.offset = current
            } else if let rest {
                spec.offset.x += rest.translate.x
                spec.offset.y += rest.translate.y
            }
            if animate && !playing && spec.offsetAnim == nil {
                spec.offsetAnim = .spring(spec.styleSpring ?? MotionTokens.DEFAULT)
            }
        }
        if element._cold?.liveRotationBinding == nil {
            if playing, let current = scene.get(id, Props.ROTATE) {
                spec.rotate = current
            } else if let rest {
                spec.rotate += rest.rotate
            }
            if animate && !playing && spec.rotateAnim == nil {
                spec.rotateAnim = .spring(spec.styleSpring ?? MotionTokens.DEFAULT)
            }
        }
    }

    /// Install the pose before the scene publishes geometry. Drawing, picking,
    /// accessibility and presented-pose queries all read the same transform.
    func stepSequenceMotion(_ track: LoopTrack, node: borrowing FlatNode, at now: Double) {
        guard let pose = track.motion(at: now, reduced: reducedMotion) else { return }
        let playing = track.runs(at: now, reducedMotion: reducedMotion)
        let id = node.nodeId
        func place<T: Animatable & Equatable>(_ prop: Prop<T>, _ value: T) {
            if playing {
                if scene.store.isAnimating(id, prop) || scene.get(id, prop) != value {
                    scene.snap(id, prop, value)
                }
            } else if scene.store.target(id, prop) != value {
                scene.set(id, prop, value)
            }
        }
        if !node.el.liveBindings.contains(where: { $0.target == .offset }) {
            place(Props.OFFSET, Vec2(node.el.offset.x + pose.translate.x, node.el.offset.y + pose.translate.y))
        }
        if node.el._cold?.liveRotationBinding == nil {
            place(Props.ROTATE, node.el.rotate + pose.rotate)
        }
    }
}
