import RuneMotion

extension ScrollMode {
    /// Keep a reader at a shrinking stack’s final layout end while the last
    /// fraction of a point above it closes. An opening stack can cross the
    /// same interval from below and must keep following the presented end.
    internal static func collapseTailEnd(
        laid: Double?, offset: Double, maximum: Double, stackGrowing: @autoclosure () -> Bool
    ) -> Double? {
        guard let laid, abs(offset - laid) <= 1e-6,
              maximum <= laid + 0.5, !stackGrowing() else { return nil }
        return laid
    }
}

extension Runtime {
    internal func growthStackGrowing(_ stack: RuntimeGrowthStackState) -> Bool {
        stack.order.contains { key in
            guard let track = growthRows[key]?.track else { return false }
            return stack.rowGrowing(key, track)
        }
    }

    /// Read the exact offset, including its rebased virtual component. Most
    /// scroll frames have no pending layout end and do no growth row walk.
    internal func collapsedScrollTail(path: String, stackPath: String?) -> Double? {
        guard let laid = slice2State.scrollModes[path]?.hand.laid,
              let stackPath, let stack = growthStacks[stackPath] else { return nil }
        let current = preciseScrollOffset(path: path).y
        let maximum = preciseScrollMax(path: path).y
        return ScrollMode.collapseTailEnd(laid: laid, offset: current, maximum: maximum,
                                          stackGrowing: growthStackGrowing(stack))
    }


    /// The hold is stationary. Only a visible viewport whose growth stack
    /// can resume its closing animation needs a wake at the end of the hold.
    internal func slackHoldWakeAt() -> Double? {
        guard liveVisible, !reducedMotion, timeScale > 0, !slice2State.scrollSlacks.isEmpty else { return nil }
        var earliest: Double?
        for index in layoutObservers.bottomViewports {
            let node = flatNodes[index]
            guard let slack = slice2State.scrollSlacks[node.path], !slack.moving,
                  let at = slack.holdWakeAt, at > t, at < (earliest ?? .infinity),
                  wasPinnedToBottom.contains(node.path), !node.isHidden, !subtreeExiting(index),
                  node.el.layout.stickBottom, node.el.layout.scrollAxes.contains(.vertical),
                  !node.el.hasInstantChanges, !isTouchOwning(path: node.path, horizontal: false),
                  let content = layoutObservers.bottomChildren[index]?.first(where: { flatNodes[$0].el.growthSpec != nil }),
                  !flatNodes[content].el.hasInstantChanges, growthStacks[flatNodes[content].path] != nil,
                  scene.presented(node.nodeId) != nil else { continue }
            earliest = at
        }
        return earliest
    }

    internal var slackHoldWakeDeadline: Double? {
        guard !isAnimating, let due = slackHoldWakeAt() else { return nil }
        return max(currentTime.nextUp, currentTime + (due - t) / Double(timeScale))
    }

    /// A scroll to a row above the tail leaves the pinned viewport behind.
    internal func dropSlackAwayFromEnd(_ target: Double, path: String) {
        guard let slack = slice2State.scrollSlacks[path],
              target < preciseScrollMax(path: path).y - 1e-6 else { return }
        slice2State.scrollSlacks[path] = .landed(window: slack.window)
        slice2State.scrollExtraYByPath[path] = 0
    }

    /// Beginning a manual scroll should move from the drawn offset. Keep
    /// any unabsorbed room beyond the end until the viewport pins again.
    internal func foldScrollSlack(path: String) {
        guard var slack = slice2State.scrollSlacks[path], slack.height != 0 else { return }
        let current = preciseScrollOffset(path: path).y
        let to = slack.fold(into: current, maximum: preciseScrollMax(path: path).y)
        guard to != current else { return }
        var offset = scrollOffsets[path] ?? .zero
        offset.y = setPreciseScrollY(to, path: path)
        scrollOffsets[path] = offset
        slice2State.scrollSlacks[path] = slack
        slice2State.scrollExtraYByPath[path] = slack.height
    }
}
