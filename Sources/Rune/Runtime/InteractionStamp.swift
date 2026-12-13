import RuneMotion

/// Inputs shared by the animation tick and the just-painted hover pass.
/// flags == 0 means no previous sample. A separate optional would add padding.
struct InteractionStamp: Equatable {
    var geometry: UInt64 = 0
    var commits: UInt64 = 0
    var nodes: UInt64 = 0
    var captured: UInt64 = 0
    var hoverCaptured: UInt64 = 0
    var tint: UInt64 = 0
    var hover: UInt64 = 0
    var focus: UInt64 = 0
    var x: UInt32 = 0
    var y: UInt32 = 0
    var modal: UInt32 = 0
    var flags: UInt32 = 0

    mutating func mark(_ value: Bool, bit: Int) {
        if value { flags |= 1 << bit }
    }
}

struct InteractionFrame {
    var last = InteractionStamp()
    var passes: UInt64 = 0
    var hitGen: UInt64 = 0
    var dragHitGen: UInt64 = 0
    var textFillGen: UInt64 = 0
    var publishing = false
    fileprivate var scale: UInt32 = 0
    fileprivate var textRows: UInt64 = 0
    fileprivate var textFill: UInt64 = 0
    var tree: UInt64?
    fileprivate var modal: String?
    fileprivate var flying = false

    mutating func bump() {
        hitGen &+= 1
        dragHitGen &+= 1
    }
}

extension Runtime {
    var secondaryCapturedPath: String? {
        if case let .held(path, _, _, _) = inputMachines.secondaryCapture { return path }
        return nil
    }

    var pointerHasLeft: Bool {
        if case let .held(_, _, left, _) = inputMachines.secondaryCapture, left { return true }
        return inputMachines.pressedLeft
    }

    var pressRetainsHoverCapture: Bool {
        guard pressedPath != nil, modifiedPress == nil else { return false }
        return !activatedOnPointerDown || activeDrag != nil || armedDragOut != nil ||
            !appDragState.isIdle || selectionState.isDraggingSelection
    }

    var hoverCapturedPath: String? {
        if pressRetainsHoverCapture { return pressedPath }
        return longPress.active?.path ?? secondaryCapturedPath
    }

    func interactionStamp() -> InteractionStamp {
        func pathHash(_ path: String?) -> UInt64 {
            guard let path else { return 0 }
            // Use the UTF-8 spelling. A precomposed and decomposed authored
            // key can identify two separate elements.
            var hash = Hasher()
            hash.combine(bytesOf: path)
            return UInt64(truncatingIfNeeded: hash.finalize())
        }
        var hash = Hasher()
        hash.combine(hoveredPath)
        hash.combine(hoverWithinPaths)
        if let link = hoveredLink {
            hash.combine(link.path)
            hash.combine(link.linkIndex)
            hash.combine(link.key)
            hash.combine(link.fieldID)
        }
        if let link = sync2921.linkHover {
            hash.combine(link.path)
            hash.combine(link.nodeID.rawValue)
            hash.combine(link.index)
        }
        if case let .held(path, link, left, _) = inputMachines.secondaryCapture {
            hash.combine(path)
            hash.combine(link)
            hash.combine(left)
        }
        let hasPosition = pointerPosition.x > -9000 && pointerPosition.y > -9000
        let captured = pressedPath ?? longPress.active?.path ?? secondaryCapturedPath
        let hoverCaptured = hoverCapturedPath
        let keyboardFocus = focusVisible ? focusedPath : nil
        let index = activeModalPath.flatMap { nodeByPath[$0] }
        var stamp = InteractionStamp(
            geometry: interactionFrame.hitGen, commits: commitCount, nodes: layoutCommitGen,
            captured: pathHash(captured), hoverCaptured: pathHash(hoverCaptured),
            tint: pathHash(pressedTint?.path), hover: UInt64(truncatingIfNeeded: hash.finalize()),
            focus: pathHash(keyboardFocus),
            x: hasPosition ? pointerPosition.x.bitPattern : 0,
            y: hasPosition ? pointerPosition.y.bitPattern : 0,
            modal: index.map { UInt32($0 + 1) } ?? 0, flags: 1 << 31)
        stamp.mark(pointerHasLeft, bit: 0)
        stamp.mark(isTouchInput, bit: 1)
        stamp.mark(primaryPointerHeld || secondaryPointerHeld || buttonHoldsPointer(), bit: 2)
        stamp.mark(pressedPath != nil, bit: 3)
        stamp.mark(pressedPointerInside, bit: 4)
        stamp.mark(inputMachines.secondaryCapture.isHeld, bit: 5)
        stamp.mark(hoverPaused, bit: 6)
        stamp.mark(hoverHold.held, bit: 7)
        stamp.mark(hoverHold.released, bit: 8)
        stamp.mark(focusVisible, bit: 9)
        stamp.mark(reducedMotion, bit: 10)
        stamp.mark(hasPosition, bit: 11)
        stamp.mark(captured != nil, bit: 12)
        stamp.mark(hoverCaptured != nil, bit: 13)
        stamp.mark(pressedTint != nil, bit: 14)
        stamp.mark(keyboardFocus != nil, bit: 15)
        stamp.mark(inputMachines.pressedStillInside, bit: 16)
        stamp.mark(pressVisualActive, bit: 17)
        return stamp
    }

    func needsFrameInteraction() -> Bool {
        if hoverHold.hoverDirty || interactionFrame.last.flags == 0 { return true }
        var previous = interactionFrame.last
        let stamp = interactionStamp()
        if previous == stamp {
            return hoverHold.held && !layoutMoving()
        }
        if stamp.flags & (1 << 11) == 0 && !focusVisible && !buttonHoldsPointer() && hoverHold.activeTracksEmpty {
            previous.geometry = stamp.geometry
            return stamp != previous
        }
        return true
    }

    func needsBuildInteraction() -> Bool {
        if hoverHold.hoverDirty || hoverDelays.waiting || interactionFrame.last.flags == 0 { return true }
        if interactionFrame.last != interactionStamp() { return true }
        return (hoverHold.held || hoverHold.released) && !layoutMoving()
    }

    /// Publish once after composing retained and freshly painted hit regions.
    /// Ignore ink-only changes and unkeyed decorative animations. Windows drag
    /// masks also ignore link glyph changes within an unchanged field box.
    func publishInteractionGeometry(_ next: FrameGeometry<HitGeometry>) {
        var rows: UInt64 = 0
        for (field, band) in textRows {
            let bounds = UInt64(band.0.bitPattern) << 32 | UInt64(band.1.bitPattern)
            rows ^= ((UInt64(field.rawValue) &* 0x9e3779b97f4a7c15) ^ bounds) &* 0x94d049bb133111eb
        }
        let flying = !activeFlightIds.isEmpty || !activeTextFlights.isEmpty
        let baseChanged = interactionFrame.scale != pixelScale.bitPattern ||
            interactionFrame.tree != layoutCommitGen || interactionFrame.modal != activeModalPath ||
            interactionFrame.flying || flying
        var dragChanged = baseChanged
        var changed = baseChanged || interactionFrame.textRows != rows ||
            interactionFrame.textFill != interactionFrame.textFillGen
        if !baseChanged {
            let old = hitGeometryByPath.indexedValues(at: layoutCommitGen)
            let new = next.indexedValues(at: layoutCommitGen)
            func differs(_ i: Int) -> Bool {
                guard flatNodes.indices.contains(i) else { return true }
                let a = old.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? hitGeometryByPath[flatNodes[i].path]
                let b = new.flatMap { $0.indices.contains(i) ? $0[i] : nil } ?? next[flatNodes[i].path]
                guard let lhs = a, let rhs = b else { return a != nil || b != nil }
                return lhs.rect != rhs.rect || lhs.clipRect != rhs.clipRect || lhs.outerClip != rhs.outerClip
                    || lhs.turn != rhs.turn || lhs.paintOrder != rhs.paintOrder || lhs.slant != rhs.slant
                    || lhs.textOutset != rhs.textOutset || lhs.parentScreenClip != rhs.parentScreenClip
                    || (lhs.opacity <= 0.001) != (rhs.opacity <= 0.001) || lhs.isExiting != rhs.isExiting
                    || lhs.hasVisualBlocker != rhs.hasVisualBlocker || lhs.isInteractiveBlocker != rhs.isInteractiveBlocker
            }
            // The host can keep its titlebar mask while a document scrolls
            // below it. Include both the old and the new drag extents so a
            // blocker moving out of the titlebar invalidates it as well.
            var dragBounds: MotionRect?
            for i in layoutObservers.windowDragNodes where flatNodes.indices.contains(i) {
                let path = flatNodes[i].path
                for case let box? in [hitGeometryByPath[path], next[path]] where box.opacity > 0.001 && !box.isExiting {
                    if box.turn != nil {
                        dragChanged = true
                        break
                    }
                    let l = max(box.rect.left, box.clipRect.left)
                    let t = max(box.rect.top, box.clipRect.top)
                    let r = min(box.rect.right, box.clipRect.right)
                    let b = min(box.rect.bottom, box.clipRect.bottom)
                    guard l < r && t < b else { continue }
                    dragBounds = MotionRect(left: min(l, dragBounds?.left ?? l), top: min(t, dragBounds?.top ?? t),
                                            right: max(r, dragBounds?.right ?? r), bottom: max(b, dragBounds?.bottom ?? b))
                }
            }
            func overlapsDrag(_ box: HitGeometry?) -> Bool {
                guard let bounds = dragBounds, let box, box.opacity > 0.001, !box.isExiting else { return false }
                if box.turn != nil { return true }
                return max(box.rect.left, box.clipRect.left) < bounds.right &&
                    max(box.rect.top, box.clipRect.top) < bounds.bottom &&
                    min(box.rect.right, box.clipRect.right) > bounds.left &&
                    min(box.rect.bottom, box.clipRect.bottom) > bounds.top
            }
            for index in layoutObservers.interactionNodes {
                let drag = !layoutObservers.authored.indices.contains(index) || layoutObservers.authored[index].contains(.dragHit)
                if changed && (dragChanged || dragBounds == nil) { break }
                if (!changed || drag), differs(index) {
                    changed = true
                    if drag, flatNodes.indices.contains(index) {
                        let path = flatNodes[index].path
                        dragChanged = dragChanged || overlapsDrag(hitGeometryByPath[path]) || overlapsDrag(next[path])
                    }
                }
            }
            if !changed, let path = pressedPath ?? longPress.active?.path {
                var current = nodeByPath[path]
                while let i = current, flatNodes.indices.contains(i) {
                    if differs(i) {
                        changed = true
                        break
                    }
                    current = flatNodes[i].parentIndex
                }
            }
        }
        interactionFrame.scale = pixelScale.bitPattern
        interactionFrame.tree = layoutCommitGen
        interactionFrame.modal = activeModalPath
        interactionFrame.flying = flying
        interactionFrame.textRows = rows
        interactionFrame.textFill = interactionFrame.textFillGen
        if changed { interactionFrame.hitGen &+= 1 }
        if dragChanged { interactionFrame.dragHitGen &+= 1 }
        interactionFrame.publishing = true
        hitGeometryByPath = next
        interactionFrame.publishing = false
    }
}

private extension Hasher {
    mutating func combine(bytesOf path: String) {
        let contiguous: Bool? = path.utf8.withContiguousStorageIfAvailable { bytes in
            combine(bytes: UnsafeRawBufferPointer(bytes))
            return true
        }
        if contiguous == nil {
            for byte in path.utf8 { combine(byte) }
        }
    }
}
