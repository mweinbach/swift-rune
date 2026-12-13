import RuneMotion

// A short visual delay lets a pan win without flashing or scaling the row.
// Capture, press observers and the click recognizer remain immediate.
internal enum TouchPressDelay {
    static let duration = 0.12

    static func deadline(now: Double, eventTime: Double, policy: TouchHoldPolicy) -> Double {
        let lag = now - eventTime
        if policy != .directTimer && lag > 0 && lag < duration {
            return now + (duration - lag)
        }
        return now + duration
    }
}

extension Runtime {
    var pressVisualActive: Bool {
        pressedPath != nil && pressedPointerInside && touchPressVisualDue == nil
    }

    var touchPressDelayDeadline: Double? {
        pressedPath != nil && pressedPointerInside ? touchPressVisualDue : nil
    }

    func armTouchPressDelay(node index: Int, now: Double, eventTime: Double) {
        guard pressedByTouch, cxSettings.primaryPointer == .touch,
              pressedPointerInside, modifiedPress == nil, !pressDragsElement(),
              hoverAllowed(index), !isNodeDisabled(index), !subtreeExiting(index),
              nodeHasPressVisuals(flatNodes[index]) else { return }
        var parent = flatNodes[index].parentIndex
        while let i = parent {
            let node = flatNodes[i]
            let axes = node.el.layout.scrollAxes
            if !axes.isEmpty {
                let extent = preciseScrollMax(path: node.path)
                if (axes.contains(.vertical) && extent.y > 0) || (axes.contains(.horizontal) && extent.x > 0) {
                    touchPressVisualDue = TouchPressDelay.deadline(
                        now: now, eventTime: eventTime, policy: longPress.timer.policy)
                    return
                }
            }
            parent = node.parentIndex
        }
    }

    func fireTouchPressDelay(at now: Double) {
        guard let due = touchPressVisualDue, now >= due else { return }
        touchPressVisualDue = nil
        if pressVisualActive {
            redrawPressFeedback()
            // The input phase precedes the motion step. Start on the previous
            // scene sample so this wake already advances the pressed tracks.
            syncPressScale(at: scene.now, cut: false)
        }
    }

    /// A tap completed before promotion. Start the existing release animation
    /// from its down values, including the separate Swift tint track.
    func flashDelayedTouchPress(at point: Vec2) {
        guard touchPressVisualDue != nil else { return }
        touchPressVisualDue = nil
        guard let path = pressedPath, pressedPointerInside, modifiedPress == nil, activeDrag == nil,
              let i = nodeByPath[path], hoverAllowed(i), !isNodeDisabled(i),
              !subtreeExiting(i), pressRestingContains(path: path, at: point) else { return }
        let node = flatNodes[i]
        let id = node.nodeId
        var changed = false
        if node.el.tracksPressTint {
            liveStore.snap(Self.pressTrackId(id), Self.pressProp, to: 1)
            lastPressTargetById[id] = 1
            changed = true
        }
        if !reducedMotion && !cxSettings.hostReducedMotion {
            if let factor = node.el.pressScaleFactor {
                scene.set(id, Props.PRESS_SCALE, factor)
                pressScaleTrackOwners.insert(id)
                changed = true
            }
            if let delta = node.el._cold?.pressOffset {
                scene.set(id, Props.PRESS_OX, delta.x)
                scene.set(id, Props.PRESS_OY, delta.y)
                changed = true
            }
        }
        if changed {
            hoverHold.trackActive(id)
            redrawPressFeedback()
        }
    }

    /// Scroll cancellation has no release animation, even when the contact
    /// also lifts before the next frame can synchronize interaction tracks.
    func snapTouchPressToRest(_ id: NodeId) {
        let tint = Self.pressTrackId(id)
        if liveStore.has(tint, Self.pressProp) {
            liveStore.snap(tint, Self.pressProp, to: 0)
            lastPressTargetById[id] = 0
        }
        for (prop, value) in [(Props.PRESS_SCALE, Float(1)), (Props.PRESS_OX, 0), (Props.PRESS_OY, 0)]
            where scene.store.has(id, prop) {
            scene.set(id, prop, value)
        }
        hoverHold.hoverDirty = true
    }
}
