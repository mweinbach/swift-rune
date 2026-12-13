import Foundation
import RuneMotion

// MARK: - keep_on_screen against a pinned stick_bottom end (a1c125853, 7f30e7619)

extension Runtime {
    /// Consume the final descent even if the growth track cleared its
    /// give-way share before this frame's follow pass.
    func lowerFoldHold(headerPath: String, delta: Float, finished: Bool) {
        for i in scrollRequestsState.keeps.indices where scrollRequestsState.keeps[i].hold?.path == headerPath {
            scrollRequestsState.keeps[i].was += delta
            if finished { scrollRequestsState.keeps[i].hold?.justFinishedGive = true }
        }
    }

    /// A pending `Tx.keepOnScreen` (or fold anchor) owns vertical viewport `path`
    /// (`scroll_requests.keeps().any(|k| k.viewport == path)`): measurement leaves its offset to
    /// the keep rather than following a pinned `stickBottom` end (`commit/measure/virtuals.rs`).
    internal func viewportKept(_ path: String) -> Bool {
        scrollRequestsState.keeps.contains { $0.viewport == path }
    }

    /// Whether any growth stack inside vertical scroll viewport `path` (without crossing a nested
    /// vertical viewport) has rows growing toward taller targets (`scroll/bottom.rs::viewport_growing`):
    /// a stack directly under the viewport, wrapped in a column, or nested in a virtual row.
    internal func viewportGrowing(_ path: String) -> Bool {
        guard !slice2State.growthScrollByKey.isEmpty else { return false }
        let prefix = path + "/"
        return slice2State.growthScrollByKey.contains { gKey, vp in
            guard vp == path,
                  let track = growthRows[gKey]?.track, track.target > track.h + (1.0 / 128.0) else { return false }
            return slice2State.growthRowPathByKey[gKey]?.hasPrefix(prefix) ?? false
        }
    }

    /// `scroll/sticky.rs::step_keeps` pre-step (a1c125853): a mounted keep's growing viewport, or
    /// a pinned one whose end grew past its offset, unpins before the keep steps, so a pinned
    /// `stickBottom` viewport doesn't jump to the new end before letting the keep hold its row.
    internal func unpinGrowingKeptViewport(_ path: String, offset: Float, max limit: Float) {
        guard wasPinnedToBottom.contains(path) else { return }
        if viewportGrowing(path) || limit > offset + 0.5 {
            wasPinnedToBottom.remove(path)
        }
    }

    /// A reader overtaken by a shrinking end stays detached. A subsequent
    /// hand movement to the end, scrollToBottom, or giving fold can re-arm it.
    internal func detachAtShrinkingEnd(_ path: String) {
        scrollCommands.released.insert(path)
        wasPinnedToBottom.remove(path)
        updateScrollMode(forPath: path, event: .rest)
    }

    internal func armAtScrollEnd(_ path: String) {
        scrollCommands.released.remove(path)
        wasPinnedToBottom.insert(path)
        updateScrollMode(forPath: path, event: .pin)
    }

    /// A sticky fold can exhaust all space below a kept header. An explicit
    /// keep then follows the end even when it landed at offset zero moving up.
    /// A wheel ease owns the viewport until it has settled.
    internal func keepLanded(path: String, stick: Bool, delta: Float, want: Double, toY: Double,
                             max limit: Double, explicitGive: Bool = false) {
        guard wheelCurvesY[path] == nil else { return }
        let endClamped = stick && want > limit + 0.5
        if stick && (delta >= 0 || explicitGive) && (!viewportGrowing(path) || endClamped)
            && toY >= limit - 0.5 {
            armAtScrollEnd(path)
        } else if toY < limit - 0.5 {
            wasPinnedToBottom.remove(path)
            updateScrollMode(forPath: path, event: .unpin)
        }
    }

    /// Mounted rows of virtual list `listPath` still drawn inside viewport `viewport` while a growth
    /// stack in it moves (`motion_gate/loop_tests.rs::rows_under_a_fold_gliding_open_stay_mounted_while_they_show`):
    /// once a keep unpins a fold opening at a pinned end (a1c125853), the window measured from
    /// natural heights would drop rows below the fold that its glide still shows; they stay
    /// mounted until they leave the drawn viewport.
    internal func virtualRowsStillShowing(listPath: String, viewport: String, keys: [String], mounted: Range<Int>) -> [Int] {
        guard !mounted.isEmpty, !growthRows.isEmpty,
              let vp = presentedRectByPath[viewport] else { return [] }
        let prefix = viewport + "/"
        let moving = slice2State.growthScrollByKey.contains { gKey, vpPath in
            vpPath == viewport && growthRows[gKey]?.track.moving == true
                && (slice2State.growthRowPathByKey[gKey]?.hasPrefix(prefix) ?? false)
        }
        guard moving else { return [] }
        var out: [Int] = []
        for i in mounted where i < keys.count {
            guard let r = presentedRectByPath["\(listPath)/@\(keys[i])"] else { continue }
            if r.bottom > vp.top + 0.5 && r.top < vp.bottom - 0.5 { out.append(i) }
        }
        return out
    }
}
