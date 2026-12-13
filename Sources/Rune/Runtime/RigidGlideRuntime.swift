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

    static func enabled(scale: Float, android: Bool, override: Bool?) -> Bool {
        override ?? (android && scale.isFinite && scale >= 2)
    }

    private static let forced = parse(ProcessInfo.processInfo.environment["RUNE_SCROLL_PIXEL_SNAP"])
    static func enabled(scale: Float) -> Bool {
        #if os(Android)
        enabled(scale: scale, android: true, override: forced)
        #else
        enabled(scale: scale, android: false, override: forced)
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

    func viewportGivingWay(_ path: String) -> Bool {
        scrollRequestsState.keeps.contains { keep in
            guard keep.viewport == path, let hold = keep.hold else { return false }
            return hold.justFinishedGive || foldHeaders.contains { row, header in
                header == hold.path && growthRows[row]?.track.give != nil
            }
        }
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
        let giving = scrollY && stackMoving && !user && viewportGivingWay(path)
        let hold = scrollY && !scrollDriven && !user && stackMoving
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
        if scroll && (slice2State.scrollPixelSnapOverride ?? ScrollPixelSnap.enabled(scale: scale)) {
            pixelSnapGlides.restRigid(id, raw: raw)
            for axis in 0..<2 where !snap.rigidGliding[axis] { snap.rigidCorr[axis] = 0 }
        } else if scroll {
            let vertical = scrollRigidMotionY(node)
            let path = node.path
            var target: Float?
            if vertical.targetEnd, let drawnY {
                let end = slice2State.scrollModes[path]?.hand.laid ?? preciseScrollMax(path: path).y
                // Preserve the scroll residual when the viewport is rebased
                // above 2^24. Only the final device position is quantized.
                let y = Double(snap.rigid.y) + snap.scrollRigidError + (drawnY - end)
                if y.isFinite {
                    let y32 = Float(y)
                    let error = y - Double(y32)
                    if error == 0 && snap.phaseError == 0 {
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
