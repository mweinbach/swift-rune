// crates/rune/src/runtime/paint/cycle/{fast,step}.rs
import RuneMotion

/// Everything needed to advance the frame. Planning never ticks a store,
/// mutates the retained frame or takes a shared publisher's notification.
struct OpacityPlan {
    struct Update {
        let slot: Int
        let raw: Float
        var opacity: Float { raw.clamped(to: 0...1) }
    }
    var updates: [Update] = []
    var scene = false
    var spring = false
    var tween = false
    var live: Bool { spring || tween }
}

extension Runtime {
    func planOpacitySteps(in frame: borrowing RenderFrame, wall: Double,
                          scaled: Double) throws(LoopStepRefusal) -> OpacityPlan {
        var plan = OpacityPlan()
        let track = LoopStepRefusal("motion: a track")
        let live = LoopStepRefusal("a live value")
        let needsScene = scene.store.running || animSources & AnimSource.tracks != 0
        let needsLive = liveStore.isAnimating || animSources & AnimSource.live != 0
        if liveLane.waker.isVisiblePending { throw live }
        guard !scene.store.hasPendingSets else { throw track }
        guard needsScene || needsLive else { return plan }
        guard let commands = paintCommands, commands.serial == cyclePaint.serial,
              !commands.opacity.isEmpty else { throw needsScene ? track : live }
        let slots = commands.opacity
        if needsScene {
            for (id, property) in scene.store.active() {
                guard property == Props.OPACITY.id,
                      let index = slots.firstIndex(where: {
                          if case .scene = $0.source { return $0.node == id }
                          return false
                      }),
                      let sample = scene.store.sampleIfMovingAt(id, Props.OPACITY, scaled)
                else { throw track }
                plan.updates.append(.init(slot: index, raw: sample))
            }
            guard !plan.updates.isEmpty else { throw track }
            plan.scene = true
        }
        if needsLive {
            for (id, property) in liveStore.active() {
                guard property == Props.OPACITY.id,
                      let index = slots.firstIndex(where: {
                          if case .spring(let source) = $0.source { return source == id }
                          return false
                      }),
                      let sample = liveStore.sampleIfMovingAt(id, Props.OPACITY, scaled)
                else { throw live }
                plan.updates.append(.init(slot: index, raw: sample))
                plan.spring = true
            }
            if liveLane.dirty {
                guard canStepLiveOpacity else { throw live }
                for index in layoutObservers.liveSources {
                    let node = flatNodes[index]
                    guard node.el._cold?.liveRangeValueBinding?.live.source.linearSpec == nil,
                          node.el.elementShader == nil else { throw live }
                    for binding in node.el.liveBindings where binding.source.linearSpec != nil {
                        guard binding.target == .opacity, binding.enter == nil, binding.leave == nil,
                              let i = slots.firstIndex(where: {
                                  if case .tween(let id) = $0.source {
                                      return $0.node == node.nodeId && id == binding.source.id
                                  }
                                  return false
                              }),
                              let raw = peekOpacityTween(.init(path: node.path, target: .opacity),
                                                         sourceID: binding.source.id, at: wall)
                        else { throw live }
                        plan.updates.append(.init(slot: i, raw: raw))
                        plan.tween = true
                    }
                }
                guard plan.tween else { throw live }
            }
            guard plan.live else { throw live }
        }

        // Updating an ancestor and a descendant independently would apply
        // one of their old opacities to the other's hit-test reports.
        var reports = Set<Int>()
        for update in plan.updates {
            let slot = slots[update.slot]
            guard update.raw.isFinite, slot.accepts(update.opacity) else {
                if case .scene = slot.source { throw track }
                throw live
            }
            guard slot.holds(frame.instances) else { throw LoopStepRefusal("a slot moved") }
            if slot.keyed, let rewind = rewindRecorder, !rewind.isPaused,
               !rewindExact(slot.reports, inherited: slot.inherited) {
                throw LoopStepRefusal("rewind: keyed opacity")
            }
            for report in slot.reports {
                guard reportedPath(at: report.element) == report.path else {
                    throw LoopStepRefusal("a slot moved")
                }
                if plan.updates.count > 1, !reports.insert(report.element).inserted { throw track }
            }
        }
        return plan
    }

    func applyOpacitySteps(_ plan: OpacityPlan, at scaled: Double,
                           frame: inout RenderFrame, patched: inout [UInt32], predicting: Bool = false) {
        guard !plan.updates.isEmpty, let commands = paintCommands else { return }
        for update in plan.updates {
            let i = update.slot
            let value = update.opacity
            if predicting {
                let slot = commands.opacity[i]
                for index in slot.range {
                    _ = slot.render(&frame.instances[index], at: value)
                }
                continue
            }
            if case .tween = commands.opacity[i].source, let root = commands.opacity[i].reports.first {
                commitOpacityTween(.init(path: root.path, target: .opacity), raw: update.raw)
            }
            commands.opacity[i].apply(value, to: &frame, changed: &patched)
            for report in commands.opacity[i].reports {
                let opacity = report.scale * value
                updateReportedOpacity(opacity, at: report.element)
                hitGeometryByPath[report.path]?.opacity = opacity
                kitHooks.unseenPresence.updateCycleOpacity(report.id, opacity: opacity)
            }
        }
        guard !predicting else { return }
        // Keep the local latch armed for the next sample. A simultaneous
        // external wake remains set and forces the next ordinary frame.
        if plan.live { liveStore.sample(at: scaled) }
        invalidateNativeMotionElements()
    }
}
