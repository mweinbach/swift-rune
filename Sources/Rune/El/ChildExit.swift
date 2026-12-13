import Foundation
import RuneMotion

/// Overrides the exit transition used when direct children are removed while this container stays
/// mounted (`crates/rune/src/el/child_exit.rs`).
public extension El {
    /// Sets the exit transition applied to direct children when removed in a later commit, unless
    /// the commit is instant (`tx.settle()`), the node isn't exiting, or the parent itself unmounts.
    ///
    /// - Hook for `Runtime.commitTree`: before removing an exiting child `oldId` whose parent stays
    ///   mounted with `parentEl`, call `ChildExitHook.apply(parentEl: parentEl, childId: oldId, to: &scene)`.
    func childExit(_ transition: Transition) -> Self {
        var copy = self
        copy.runtimeExtras[Self.childExitExtraKey] = transition
        return copy
    }

    /// Hold a removed element before starting its exit. Settled commits still remove it immediately.
    var exitDelay: Float { _cold?.exitDelay ?? 0 }

    func exitDelay(_ seconds: Float) -> Self {
        var copy = self
        let delay = seconds.isFinite && seconds > 0 ? seconds : 0
        if delay != exitDelay { copy.ensureCold().exitDelay = delay }
        return copy
    }

    func exitDelay(_ stagger: Stagger, index: Int, count: Int) -> Self {
        exitDelay(stagger.delay(index: index, count: count))
    }

    /// Choose independent nonspatial timing (opacity and blur) for this element.
    func transitionOpacityMotion(_ enter: Anim<Float>, _ exit: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().transitionOpacityMotionAnims = (enter, exit)
        return copy
    }

    func transitionOpacityMotion(_ enter: some AnimConvertible, _ exit: some AnimConvertible) -> Self {
        transitionOpacityMotion(enter.intoAnim(Float.self), exit.intoAnim(Float.self))
    }

    /// Override the timing of direct children removed by this commit.
    func childExitMotion(_ exit: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().childExitMotionAnim = exit
        return copy
    }

    func childExitMotion(_ exit: some AnimConvertible) -> Self {
        childExitMotion(exit.intoAnim(Float.self))
    }

    /// Override only the opacity and blur timing of departing children.
    func childExitOpacityMotion(_ exit: Anim<Float>) -> Self {
        var copy = self
        copy.ensureCold().childExitOpacityMotionAnim = exit
        return copy
    }

    func childExitOpacityMotion(_ exit: some AnimConvertible) -> Self {
        childExitOpacityMotion(exit.intoAnim(Float.self))
    }
}

internal extension El {
    var hasChildExitOverride: Bool {
        _cold?.childExitMotionAnim != nil || _cold?.childExitOpacityMotionAnim != nil ||
            (runtimeExtraCount != 0 && childExitTransition != nil)
    }

    static var childExitExtraKey: String { "rune.childExit" }

    var childExitTransition: Transition? {
        runtimeExtras[Self.childExitExtraKey] as? Transition
    }
}

internal enum ChildExitHook {
    /// Applies the parent's `childExit` transition override to an exiting direct child before
    /// `scene.remove(childId)` (`commit/apply.rs:755-757`).
    static func apply<State>(parentEl: El<State>?, childId: NodeId, to scene: inout Scene) {
        if let t = parentEl?.childExitTransition {
            scene.setTransition(childId, t)
        }
        // The child is already mounted. If a later commit remounts it, the authored
        // entrance curves will be rebound before Scene.commit.
        if let exit = parentEl?._cold?.childExitMotionAnim {
            scene.setTransitionMotion(childId, enter: Anim<Float>.instant, exit: exit)
        }
        if let exit = parentEl?._cold?.childExitOpacityMotionAnim {
            scene.setTransitionOpacityMotion(childId, enter: .instant, exit: exit)
        }
    }
}
