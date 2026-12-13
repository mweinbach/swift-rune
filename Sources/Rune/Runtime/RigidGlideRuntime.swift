import Foundation
import RuneMotion

enum ScrollPixelSnap {
    static func parse(_ raw: String?) -> Bool? {
        switch raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "1", "true", "on", "yes": return true
        case "0", "false", "off", "no": return false
        default: return nil
        }
    }

    static func enabled(scale: Float, android: Bool, override: Bool?, outlineGliding: Bool = true) -> Bool {
        override ?? (!outlineGliding || (android && scale.isFinite && scale >= 2))
    }

    private static let forced = parse(ProcessInfo.processInfo.environment["RUNE_SCROLL_PIXEL_SNAP"])
    static func enabled(scale: Float, outlineGliding: Bool = true) -> Bool {
        #if os(Android)
        enabled(scale: scale, android: true, override: forced, outlineGliding: outlineGliding)
        #else
        enabled(scale: scale, android: false, override: forced, outlineGliding: outlineGliding)
        #endif
    }
}

extension Runtime {
    /// Establish this pass's policy before evaluating any viewport. A CPU
    /// painter can then copy integer rows even while a wheel ease is active.
    @inline(__always)
    func startRigidPaint() {
        pixelSnapGlides.settled = settled
        pixelSnapGlides.reducedMotion = reducedMotion
        pixelSnapGlides.cpuIntegerRigid = rendererKind() == .cpu
    }

    func retryRigidPaint<T>(_ body: () -> T) -> T {
        let previous = pixelSnapGlides.retrying
        pixelSnapGlides.retrying = true
        defer { pixelSnapGlides.retrying = previous }
        return body()
    }

    func growthStackMoving(_ path: String) -> Bool {
        guard let stack = growthStacks[path] else { return false }
        if !stack.runs.isEmpty || !stack.pendingHeights.isEmpty || !stack.closing.isEmpty { return true }
        if stack.order.contains(where: { growthRows[$0]?.track.moving == true }) { return true }
        return slice2State.liveContentSlides.slides.contains { slide in
            guard let row = mountedNode(slide.row), let parent = row.parentIndex else { return false }
            return flatNodes[parent].path == path
        }
    }

    /// Use the stack’s nearest vertical ancestor. A stack inside another
    /// vertical viewport cannot drive this viewport, even in a virtual row.
    func viewportGrowthMoving(_ viewport: Int) -> Bool {
        guard !growthStacks.isEmpty else { return false }
        for index in layoutObservers.growthStacks where flatNodes.indices.contains(index) {
            let stack = flatNodes[index]
            if stack.enclosingVScrollIndex == viewport && growthStackMoving(stack.path) { return true }
        }
        return false
    }

    func foldHeaderShutting(_ path: String) -> Bool {
        foldHeaders.contains { key, header in
            guard header == path, let row = growthRows[key] else { return false }
            return row.track.isShut && row.track.moving
        }
    }

    /// A descending header can leave its sticky position before the scrollport
    /// reaches the end. Lock motion to the header's resting grid in that case.
    func viewportFoldHoldTargetY(_ viewport: borrowing FlatNode) -> Double? {
        guard scrollRequestsState.hasKeeps else { return nil }
        let path = viewport.path
        for keep in scrollRequestsState.keeps where keep.viewport == path {
            guard let hold = keep.hold else { continue }
            let row = foldHeaders.first { $0.value == hold.path }?.key
            let end = max(0, slice2State.scrollModes[path]?.hand.laid ?? preciseScrollMax(path: path).y)
            if hold.justFinishedGive || row.flatMap({ growthRows[$0]?.track.give }) != nil { return end }
            guard hold.justFinishedShut || foldHeaderShutting(hold.path),
                  let h = nodeByPath[hold.path] else { continue }
            var fold = row.flatMap { nodeByPath[Self.growthRowPath(forKey: $0)] }
            if fold == nil {
                var parent = flatNodes[h].parentIndex
                while let i = parent, i != viewport.index {
                    let node = flatNodes[i]
                    if node.el.growthSpec == nil && growthRows["fold:" + node.path] != nil {
                        fold = i
                        break
                    }
                    parent = node.parentIndex
                }
            }
            guard let fold, let track = growthRows["fold:" + flatNodes[fold].path]?.track else { continue }
            let origin = wideScrollLayouts[path]?.origin ?? 0
            let offset = preciseScrollOffset(path: path).y
            let inset = Double(hold.inset)
            let base = viewport.committedLayoutTarget.top
            let headerY = Double(flatNodes[h].committedLayoutTarget.top - base) + origin
            guard headerY - offset <= inset - 1.0 / 64.0 else { continue }
            let foldY = Double(flatNodes[fold].committedLayoutTarget.top - base) + origin
            if foldY + Double(track.h) <= offset + inset + Double(flatNodes[h].localRect.height) + 1e-3 {
                return min(end, max(0, headerY - inset))
            }
        }
        return nil
    }

    func scrollRigidMotionY(_ node: borrowing FlatNode)
        -> (driven: Bool, reflowOnly: Bool, holdCorrection: Bool, targetEnd: Bool) {
        let path = node.path
        let mode = slice2State.scrollModes[path]
        let touch = slice2State.touchScroll
        let touchY = touch?.id == node.nodeId && touch?.horizontal == false
        let stackMoving = viewportGrowthMoving(node.index)
        let active: Bool
        switch mode {
        case .momentum, .glide: active = true
        default: active = wheelCurvesY[path] != nil || scrollGlidingPaths.contains(path)
        }
        let pinned = mode?.pinned() == true || wasPinnedToBottom.contains(path)
        let scrollY = node.el.layout.scrollAxes.contains(.vertical)
        let scrollDriven = scrollY && (active || touchY || (slice2State.scrollSlacks[path]?.height ?? 0) != 0)
        let hand = mode?.hand
        let manual = hand?.scrolling == true || hand?.direct == true
        // Following a changing stack keeps the pinned tail's resting pixel phase.
        // Releasing it here shifts otherwise stationary rows for the whole fold.
        let user = slice2State.userHandMoving(path)
        let giving = scrollY && stackMoving && !user && viewportFoldHoldTargetY(node) != nil
        let following = pinned || giving || viewportKept(path)
        let hold = scrollY && !scrollDriven && !user && stackMoving && following
        let driven = scrollDriven || (scrollY && (pinned || giving) && stackMoving)
        let reflow = !driven && !manual && !user && !stackMoving && scene.store.activeLen == 0
        return (driven, reflow, hold, hold && giving && !pinned)
    }

    /// Keep compensations are reported as moves to observers. At rest an
    /// exact counter-shift only changes content coordinates, so it must not
    /// start a fractional drag on the retry (or change the glyph mask).
    func snapStationaryKeep(_ node: borrowing FlatNode) {
        guard !pixelSnapGlides.hasActiveOrSnappedRigid(node.nodeId),
              scene.store.activeLen == 0, !viewportGrowing(node.path),
              !scrollRigidMotionY(node).driven else { return }
        pixelSnapGlides.snapRigidY(node.nodeId)
    }

    private func enclosingScrollSnappedY(_ node: borrowing FlatNode) -> Bool {
        guard pixelSnapGlides.anySnappedYThisFrame() else { return false }
        var parent = node.parentIndex
        while let i = parent, flatNodes.indices.contains(i) {
            if flatNodes[i].el.layout.scrollAxes.contains(.vertical),
               pixelSnapGlides.snappedYThisFrame(flatNodes[i].nodeId) { return true }
            parent = flatNodes[i].parentIndex
        }
        return false
    }

    func stepNodeRigidGlide(_ node: borrowing FlatNode, scale: Float, snap: inout PixelSnap.Inherit,
                            drawnY: Double? = nil) {
        let axes = node.el.layout.scrollAxes
        let scroll = !axes.isEmpty
        let growth = node.el.growthSpec != nil
        guard scroll || growth else { return }
        let id = node.nodeId
        let physical = snap.rigidPixels(scale: scale)
        let raw = SIMD2(PixelSnap.quantizePx(physical.x), PixelSnap.quantizePx(physical.y))
        if pixelSnapGlides.cpuIntegerRigid {
            pixelSnapGlides.restRigid(id, raw: raw)
            snap.rigidCorr = .zero
            snap.rigidGliding = .init()
            return
        }
        if scroll && (slice2State.scrollPixelSnapOverride ?? ScrollPixelSnap.enabled(scale: scale, outlineGliding: outlineGliding())) {
            pixelSnapGlides.restRigid(id, raw: raw)
            for axis in 0..<2 where !snap.rigidGliding[axis] { snap.rigidCorr[axis] = 0 }
        } else if scroll {
            let vertical = scrollRigidMotionY(node)
            let path = node.path
            var target: Float?
            if vertical.targetEnd, let drawnY {
                let end = viewportFoldHoldTargetY(node) ?? slice2State.scrollModes[path]?.hand.laid ?? preciseScrollMax(path: path).y
                // Preserve the scroll residual when the viewport is rebased
                // above 2^24. Only the final device position is quantized.
                let y = Double(snap.rigid.y) + snap.scrollRigidError + (drawnY - end)
                if y.isFinite {
                    let y32 = Float(y)
                    let error = y - Double(y32)
                    if error == 0 && snap.snapPhasePx == 0 && snap.phaseError == 0 {
                        target = PixelSnap.quantizePx(y32 * scale + snap.snapPhasePx)
                    } else {
                        target = PixelSnap.quantizeWide(y * Double(scale) + Double(snap.snapPhasePx) + snap.phaseError)
                    }
                }
            }
            let touch = slice2State.touchScroll
            let horizontal = axes.contains(.horizontal)
                && (wheelCurvesX[path] != nil || scrollGlidingPaths.contains(path)
                    || (slice2State.scrollHorizontalVelocities[path] ?? 0) != 0
                    || (touch?.id == id && touch?.horizontal == true))
            let held: Bool
            switch slice2State.trackpad {
            case .armed, .panning: held = true
            case .idle: held = inputMachines.wheelLock.activePhased(at: nowClock())
            }
            let (correction, active) = pixelSnapGlides.rigidGlide(
                id, raw: raw, movingHint: .init(horizontal, vertical.driven),
                directHint: .init(false, axes.contains(.vertical) && slice2State.userHandMoving(path)),
                reflowOnly: .init(false, vertical.reflowOnly), holdCorrection: .init(false, vertical.holdCorrection),
                targetRaw: (nil, target), wakeDirect: !held)
            for axis in 0..<2 {
                if active[axis] {
                    snap.rigidGliding[axis] = true
                    snap.rigidCorr[axis] = correction[axis]
                } else if !snap.rigidGliding[axis] {
                    snap.rigidCorr[axis] = 0
                }
            }
        }
        if growth {
            if snap.rigidGliding.y {
                pixelSnapGlides.advanceRigidRaw(id, raw: raw)
            } else {
                let moving = growthStackMoving(node.path)
                // A virtual growth stack must follow the viewport's wheel
                // snap instead of starting a second glide from the old raw Y.
                if !moving && ((scroll && pixelSnapGlides.snappedYThisFrame(id)) || enclosingScrollSnappedY(node)) {
                    pixelSnapGlides.snapRigidY(id)
                }
                let (correction, active) = pixelSnapGlides.rigidGlide(
                    id, raw: raw, movingHint: .init(false, moving),
                    reflowOnly: .init(true, !moving), holdCorrection: .init(false, moving), wakeDirect: moving)
                if active.y {
                    snap.rigidCorr.y = correction.y
                    snap.rigidGliding.y = true
                }
            }
        }
    }
}
