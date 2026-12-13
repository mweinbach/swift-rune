import Foundation
import RuneMotion

// MARK: - Smooth streaming growth, runtime side (upstream 0fe180b4b)
//
// `runtime/motion/tracks.rs` (`El::on_growth_settled` edge detection),
// `runtime/input/action.rs` + `frame/drain.rs` (`Action::GrowthSettled`, an observer action),
// `runtime/commit/apply/growth.rs` (`rides_from_end`, the row-ending text's line lag) and
// `runtime/motion/fold_hold.rs` (`max_end_sweep`).

extension GrowTrack {
    /// Whether a row growing at a pinned end rides up from its bottom (`ride_from_end`): a fold
    /// opening from rest or again while lifted. A streaming row, or one still climbing off its
    /// stream, follows its fill from the top instead; riding it would fight the pace
    /// (`apply/growth.rs::rides_from_end`).
    internal var ridesFromEnd: Bool {
        !streaming && !isPaced && (currentLift() > 0 || (glide != nil && target > 1e-4))
    }
}

/// The farthest a fold's own spring carries it across its viewport: at most this share of the
/// window, and never more than 320 pt. The rest lands at once out of view (`Stage.stopAt`), so
/// opening a 1,150-7,000 pt tool group or diff at a pinned end never sweeps thousands of points
/// of it past the reader in a fifth of a second (`fold_hold.rs::max_end_sweep`).
internal func growthMaxEndSweep(viewportH: Float) -> Float {
    min(viewportH * 0.55, 320.0)
}

extension Runtime {
    /// The text whose unfilled last line a streaming row may hold back (`apply/growth.rs`): only
    /// the row's last visible in-flow layout element, when it ends within 8 pt of the row's
    /// bottom and is a word-wrapped revealing text. An earlier paragraph's lag never shortens a
    /// row that ends in an image, rule, diagram, table or code card.
    internal func findRowEndingWrappedText(
        in rowEl: El<State>,
        res rowRes: LayoutEngine.ResultNode
    ) -> (el: El<State>, res: LayoutEngine.ResultNode)? {
        // Pre-order walk (the order of upstream's flattened `nodes[j..end]`), keeping the last
        // visible in-flow node and its bottom in the row's own coordinates.
        var last: (el: El<State>, res: LayoutEngine.ResultNode, bottom: Float)? = nil
        var stack: [(el: El<State>, res: LayoutEngine.ResultNode, top: Float, inFlow: Bool)] = [(rowEl, rowRes, 0, true)]
        while let cur = stack.popLast() {
            let inFlow = cur.inFlow && !cur.el.layout.isAbsolute && !cur.el.layout.displayNone
            let h = cur.res.layout.localRect.height
            if inFlow && h > 0.25 {
                last = (cur.el, cur.res, cur.top + h)
            }
            let count = min(cur.el.children.count, cur.res.children.count)
            for i in (0..<count).reversed() {
                let child = cur.res.children[i]
                stack.append((cur.el.children[i], child, cur.top + child.layout.localRect.y, inFlow))
            }
        }
        guard let last, abs(rowRes.layout.localRect.height - last.bottom) <= 8.0 else { return nil }
        let el = last.el
        let wordFade = el.runtimeExtras["shell.revealWordFade"] as? Float
        guard el.textReveal >= 0 || (wordFade ?? -1) >= 0,
              el.plainText != nil || el.richSpans != nil || el.liveText != nil,
              el.textStyle.wrap == .wrap else { return nil }
        return (last.el, last.res)
    }

    /// `tracks.rs`: a row whose track was moving on the previous frame and has now stopped
    /// (its `GrowTrack` landed and its feather cleared) queues `Action::GrowthSettled` when it
    /// has an `El.onGrowthSettled` handler; every track then remembers whether it moves.
    /// Returns the settled rows' paths in a stable order.
    internal func markGrowthSettled(_ working: inout [String: RuntimeGrowthEntry]) -> [String] {
        var settled: [String] = []
        for key in working.keys.sorted() {
            guard var entry = working[key] else { continue }
            let nowMoving = entry.track.moving
            if entry.track.wasMoving && !nowMoving {
                if entry.track.isShut, let header = foldHeaders[key] {
                    for i in scrollRequestsState.keeps.indices where scrollRequestsState.keeps[i].hold?.path == header {
                        scrollRequestsState.keeps[i].hold?.justFinishedShut = true
                    }
                }
                let path = Self.growthRowPath(forKey: key)
                if let idx = nodeByPath[path], flatNodes.indices.contains(idx),
                   flatNodes[idx].el.onGrowthSettledHandler != nil {
                    settled.append(path)
                }
            }
            if entry.track.wasMoving != nowMoving {
                entry.track.wasMoving = nowMoving
                working[key] = entry
            }
        }
        return settled
    }

    /// `Action::GrowthSettled(path)`: runs the row's `El.onGrowthSettled` as an observer (it is
    /// not input: `ActionQueue::push`, `drain.rs`'s observer set) and applies its `Tx`.
    internal func deliverGrowthSettled(_ paths: [String], at now: Double) {
        for path in paths {
            guard let idx = nodeByPath[path], flatNodes.indices.contains(idx),
                  let handler = flatNodes[idx].el.onGrowthSettledHandler else { continue }
            _ = asInputObserver {
                var tx = makeTx(at: now, source: idx)
                invokeInputHandler(&tx, handler)
                applyTx(tx, at: now, markDirtyIfNotLiveOnly: !tx.liveOnlyRequested, why: CommitWhy.dirty)
                return true
            }
        }
    }

    /// The row path of a growth key (`growth:<path>` / `fold:<path>`).
    internal static func growthRowPath(forKey key: String) -> String {
        if key.hasPrefix("fold:") { return String(key.dropFirst(5)) }
        if key.hasPrefix("growth:") { return String(key.dropFirst(7)) }
        return key
    }
}
