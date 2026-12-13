import RuneMotion

extension InCanvasManager {
    func hitTest(_ point: Vec2) -> (id: Int, region: InCanvas.HitRegion)? {
        for id in zOrder.reversed() {
            guard let slot = slots[id], slot.visible, !slot.clickThrough,
                  let hit = slot.metrics.hitTest(point, in: slot.outer) else { continue }
            if slot.isOverlay, slot.child?.accepts(local(point, slot: slot)) != true { continue }
            return (id, hit)
        }
        return nil
    }

    func local(_ point: Vec2, slot: InCanvas.Slot) -> Vec2 {
        Vec2(point.x - slot.content.x, point.y - slot.content.y)
    }

    func collectClickThrough(into rects: inout [Float]) -> Bool {
        for id in zOrder {
            guard let slot = slots[id], slot.visible, !slot.clickThrough else { continue }
            let bounds = slot.outer
            if let regions = slot.child?.hitRegions() {
                for r in regions {
                    rects += [bounds.x + r.x, bounds.y + r.y, bounds.x + r.right, bounds.y + r.bottom]
                }
            } else { rects += [bounds.x, bounds.y, bounds.right, bounds.bottom] }
        }
        return interaction.slot != nil || captured != nil || !touchTargets.isEmpty
    }

    private func applyEffects(_ effects: [InCanvas.InteractionEffect]) {
        for effect in effects {
            switch effect {
            case .focus(let id): setFocus(id)
            case .setFrame(let id, let rect): setFrame(rect, for: id)
            case .requestClose(let id): close(id, requested: true)
            case .setCursor(let cursor): chromeCursor = cursor
            case .repaint: dirty = true
            }
        }
    }

    func beginInteraction(_ id: Int, region: InCanvas.HitRegion) {
        guard let point = lastPointer, let slot = slots[id], slot.visible else { return }
        if let captured {
            slots[captured]?.child?.cancel()
            self.captured = nil
        }
        applyEffects(interaction.step(.pointerDown(slot: id, hit: region, position: point, frame: slot.outer)))
    }

    func pointerLeave() {
        if let hovered { slots[hovered]?.child?.leave() }
        if closeHovered != nil { dirty = true }
        hovered = nil
        closeHovered = nil
        chromeCursor = nil
    }

    func cancelPointer() {
        applyEffects(interaction.step(.cancel))
        if let captured { slots[captured]?.child?.cancel() }
        for id in Set(touchTargets.values) { slots[id]?.child?.cancel() }
        touchTargets.removeAll()
        captured = nil
        pointerLeave()
    }

    private func hover(_ hit: (id: Int, region: InCanvas.HitRegion)?) {
        if hovered != hit?.id { pointerLeave() }
        let nextClose = hit?.region == .closeButton ? hit?.id : nil
        if closeHovered != nextClose { closeHovered = nextClose; dirty = true }
        hovered = hit?.id
        chromeCursor = hit?.region.cursor
        if chromeCursor != nil, let hit { slots[hit.id]?.child?.leave() }
    }

    /// A true result routes the event to chrome or a child, even when no
    /// callback dirtied that child. Primary input must never see it again.
    @discardableResult
    func pointer(_ phase: TouchPhase, point: Vec2, button: PointerButton = .primary,
                 pointerType: String = "mouse", mods: Mods = .none,
                 telemetry: PointerTelemetry? = nil, at now: Double = 0, isMac: Bool = false) -> Bool {
        lastPointer = point
        let touch = pointerType == "touch"
        let pointerID = telemetry?.id ?? (touch ? 1 : 0)
        let previous = touch ? touchTargets[pointerID] : captured
        if phase == .cancelled {
            guard previous != nil || interaction.slot != nil else { return false }
            cancelPointer()
            return true
        }

        if let id = interaction.slot, let slot = slots[id] {
            let close = slot.metrics.closeButton(in: slot.outer)
            if phase == .ended {
                applyEffects(interaction.step(.pointerUp(position: point, closeRect: close)))
                hover(hitTest(point))
            } else if phase == .moved {
                let constraints = InCanvas.MoveConstraints(canvas: size, minimum: slot.minimum, maximum: slot.maximum,
                    aspect: slot.aspect, titled: slot.metrics.titled, closeRect: close)
                applyEffects(interaction.step(.pointerMove(position: point, constraints: constraints)))
            }
            return true
        }

        if let id = previous, phase != .started, let slot = slots[id] {
            slot.child?.pointer(phase, point: local(point, slot: slot), button: button, pointerType: pointerType,
                                mods: mods, telemetry: telemetry, at: now, isMac: isMac)
            if phase == .ended {
                if touch { touchTargets.removeValue(forKey: pointerID) }
                else { captured = nil; hover(hitTest(point)) }
            }
            dirty = true
            return true
        }

        if phase == .ended || (touch && phase != .started) { return false }
        let hit = hitTest(point)
        if !touch { hover(hit) }
        if phase == .started {
            for id in zOrder where hit?.id != id {
                if let slot = slots[id], slot.isOverlay, !InCanvas.contains(slot.outer, point),
                   slot.child?.outsidePress(button) == true { dirty = true }
            }
        }
        guard let hit, let slot = slots[hit.id] else {
            if phase == .started { setFocus(nil) }
            return false
        }
        if phase == .started {
            raise(hit.id)
            if slot.acceptsFocus { setFocus(hit.id) }
            if hit.region != .content {
                if button == .primary { beginInteraction(hit.id, region: hit.region) }
                return true
            }
            if touch { touchTargets[pointerID] = hit.id }
            else { captured = hit.id }
        }
        if hit.region == .content {
            slot.child?.pointer(phase, point: local(point, slot: slot), button: button, pointerType: pointerType,
                                mods: mods, telemetry: telemetry, at: now, isMac: isMac)
            dirty = true
        }
        return true
    }

    func wheel(_ event: WheelEvent, point: Vec2, at now: Double) -> Bool {
        lastPointer = point
        guard let hit = hitTest(point), let slot = slots[hit.id] else { return false }
        if hit.region == .content {
            slot.child?.wheel(event, point: local(point, slot: slot), at: now)
            dirty = true
        }
        return true
    }

    func key(code: String, key: String, mods: Mods = .none, at now: Double) -> Bool? {
        guard let focusedClient else { return nil }
        let handled = focusedClient.key(code: code, key: key, mods: mods, at: now)
        if handled { dirty = true }
        return handled
    }
}
