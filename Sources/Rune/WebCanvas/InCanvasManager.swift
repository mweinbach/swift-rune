import RuneMotion

/// The primary client owns the actual canvas. Siblings and overlays are
/// independently retained, with stable IDs even as the visible order changes.
@MainActor final class InCanvasManager {
    struct DrainResult {
        var changed = false
        var shouldQuit = false
        var focusChanged = false
        var primaryFocused = false
        var removed: [Int] = []
    }

    let primaryKey: String
    let waker: Waker
    let inbox: InCanvas.Inbox
    let acceptsDynamicWindows: Bool
    private(set) var size: Vec2
    private(set) var scale: Float
    private(set) var dark: Bool
    private(set) var reducedMotion: Bool
    private(set) var hostFocused = true
    private(set) var slots: [Int: InCanvas.Slot] = [:]
    private(set) var zOrder: [Int] = []
    private var nextID = 0
    private var cascade = 0
    private(set) var focused: Int?
    var hovered: Int?
    var captured: Int?
    var touchTargets: [UInt64: Int] = [:]
    var closeHovered: Int?
    var interaction: InCanvas.Interaction = .idle
    var lastPointer: Vec2?
    var chromeCursor: Cursor?
    private var autoscrollEnabled: Bool?
    func setAutoscrollEnabled(_ enabled: Bool) {
        guard autoscrollEnabled != enabled else { return }
        autoscrollEnabled = enabled
        for slot in slots.values { slot.child?.setAutoscrollEnabled(enabled) }
    }
    var dirty = false
    private var hadVisible = false
    private var reflowOverlays = false
    private(set) var isClosed = false

    init(primaryKey: String = "main", size: Vec2, scale: Float, dark: Bool, reducedMotion: Bool = false,
         waker: Waker, acceptsDynamicWindows: Bool = true) {
        self.primaryKey = primaryKey
        self.size = Vec2(InCanvas.dim(size.x), InCanvas.dim(size.y))
        self.scale = InCanvas.safeScale(scale)
        self.dark = dark
        self.reducedMotion = reducedMotion
        self.waker = waker
        self.inbox = .init(waker)
        self.acceptsDynamicWindows = acceptsDynamicWindows
    }

    var hasVisible: Bool { !zOrder.isEmpty }
    var needsCompositeRedraw: Bool { dirty || hadVisible || hasVisible }
    var primaryFocused: Bool { hostFocused && focused == nil }
    var hasActivePointer: Bool { interaction.slot != nil || captured != nil || hovered != nil }
    var visibleWindowKeys: [String] { zOrder.compactMap { slots[$0]?.key } }
    var focusedKey: String? { focused.flatMap { slots[$0]?.key } }
    var focusedSlot: InCanvas.Slot? { focused.flatMap { slots[$0] } }
    var focusedClient: (any InCanvasChild)? { focusedSlot?.child }
    var cursor: Cursor? { chromeCursor ?? (captured ?? hovered).flatMap { slots[$0]?.child?.cursor } }
    var wantsRedraw: Bool { dirty || zOrder.contains { slots[$0]?.child?.wantsRedraw == true } }
    var livePending: Bool { zOrder.contains { slots[$0]?.child?.livePending == true } }
    var deadline: Double? { zOrder.compactMap { slots[$0]?.child?.deadline }.min() }
    func windowFrame(_ key: String) -> MotionRect? { slots.values.first { $0.key == key }?.outer }

    private func allocate(_ slot: InCanvas.Slot) -> Int {
        let id = nextID
        nextID &+= 1
        slots[id] = slot
        if let autoscrollEnabled { slot.child?.setAutoscrollEnabled(autoscrollEnabled) }
        return id
    }

    @discardableResult
    func open(_ spec: AnyWindowSpec) -> Int? {
        guard !isClosed, !spec.key.isEmpty, spec.key != primaryKey,
              !slots.values.contains(where: { $0.key == spec.key }),
              let entry = spec.nativeHostEntry as? any InCanvasHostable else {
            let message = isClosed ? "canvas closed" : "empty or duplicate window key: \(String(reflecting: spec.key))"
            spec.handle.markClosed(message)
            (spec.nativeHostEntry as? any InCanvasHostable)?.rejectCanvasWindow(message)
            return nil
        }
        let slot = entry.canvasWindow(canvas: size, scale: scale, cascade: &cascade, wake: Waker { [waker] in waker.wake() })
        let id = allocate(slot)
        slot.geometry.attach(to: spec.handle, id: id, inbox: inbox)
        if slot.startVisible { show(id, focus: !slot.openInactive) }
        return id
    }

    @discardableResult
    func addOverlay(_ handle: any InCanvasOverlayHostable) -> Int {
        allocate(handle.webOverlay(waker: waker, dark: dark, reducedMotion: reducedMotion))
    }

    func raise(_ id: Int) {
        guard let slot = slots[id], slot.visible else { return }
        zOrder.removeAll { $0 == id }
        let next = zOrder.firstIndex { (slots[$0]?.band ?? .normalWindow) > slot.band } ?? zOrder.endIndex
        zOrder.insert(id, at: next)
        dirty = true
    }

    func setFocus(_ id: Int?) {
        let next = id.flatMap { slots[$0]?.visible == true && slots[$0]?.acceptsFocus == true ? $0 : nil }
        guard focused != next else { return }
        focusedClient?.focus(false)
        focused = next
        if hostFocused { focusedClient?.focus(true) }
        dirty = true
    }

    func focusKey(_ key: String) {
        guard !key.isEmpty else { return }
        if key == primaryKey { setFocus(nil) }
        else if let id = zOrder.first(where: { slots[$0]?.key == key }) {
            raise(id)
            setFocus(id)
        }
    }

    func fallbackFocus(after hidden: Int) {
        guard focused == hidden else { return }
        setFocus(zOrder.last { $0 != hidden && slots[$0]?.acceptsFocus == true })
    }

    func show(_ id: Int, focus: Bool) {
        guard let slot = slots[id], !slot.isOverlay else { return }
        if let start = slot.pendingStart {
            slot.pendingStart = nil
            slot.pendingRequests = nil
            let wake = Waker { [waker] in waker.wake() }
            slot.child = start(scale, dark, reducedMotion, wake)
            if let autoscrollEnabled { slot.child?.setAutoscrollEnabled(autoscrollEnabled) }
            slot.child?.focus(false)
        }
        slot.setVisible(true)
        slot.sync(canvas: size, scale: scale)
        let created = slot.didCreate
        slot.didCreate = nil
        created?()
        raise(id)
        if focus { setFocus(id) }
    }

    func hide(_ id: Int) {
        guard let slot = slots[id] else { return }
        _ = interaction.step(.windowRemoved(id))
        if hovered == id { hovered = nil; chromeCursor = nil }
        if captured == id { captured = nil }
        touchTargets = touchTargets.filter { $0.value != id }
        if closeHovered == id { closeHovered = nil }
        slot.setVisible(false)
        slot.sync(canvas: size, scale: scale)
        zOrder.removeAll { $0 == id }
        fallbackFocus(after: id)
        dirty = true
    }

    @discardableResult
    func close(_ id: Int, requested: Bool) -> Bool {
        guard let slot = slots[id] else { return false }
        if !slot.isOverlay, let child = slot.child, !child.canClose(requested: requested) {
            dirty = true
            return false
        }
        hide(id)
        if slot.keepRunning { return false }
        slots.removeValue(forKey: id)
        slot.close()
        return true
    }

    func setFrame(_ rect: MotionRect, for id: Int) {
        guard let slot = slots[id], slot.outer != rect, rect.x.isFinite, rect.y.isFinite,
              rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 else { return }
        slot.outer = rect
        slot.sync(canvas: size, scale: scale)
        dirty = true
    }

    func setCanvasSize(_ viewport: Vec2, scale proposed: Float) {
        let next = Vec2(InCanvas.dim(viewport.x), InCanvas.dim(viewport.y))
        let nextScale = InCanvas.safeScale(proposed)
        guard size != next || scale != nextScale else { return }
        size = next
        scale = nextScale
        for slot in slots.values {
            if slot.isOverlay { reflowOverlays = true; continue }
            let outer = slot.outer
            let p = InCanvas.clampOrigin(Vec2(outer.x, outer.y), size: outer.size, canvas: next, titled: slot.metrics.titled)
            slot.outer = .fromXYWH(p.x, p.y, outer.width, outer.height)
            slot.sync(canvas: size, scale: scale)
        }
        if hasVisible { dirty = true }
    }

    func preferences(dark: Bool, reducedMotion: Bool) {
        guard dark != self.dark || reducedMotion != self.reducedMotion else { return }
        self.dark = dark
        self.reducedMotion = reducedMotion
        for slot in slots.values { slot.child?.environment(dark: dark, reducedMotion: reducedMotion) }
        if hasVisible { dirty = true }
    }

    func setHostVisible(_ visible: Bool) {
        for id in zOrder { slots[id]?.child?.visibility(visible) }
    }

    func trimChildren(_ effect: WindowRestMachine.Effect, at now: Double) -> Bool {
        var changed = false
        for id in zOrder where slots[id]?.child?.trim(effect, at: now) == true { changed = true }
        if changed { dirty = true }
        return changed
    }

    func pollCoveredCanvases(at now: Double) -> (delay: Double, work: Bool) {
        var delay = Double.infinity, work = false
        for id in zOrder {
            guard let session = slots[id]?.child?.session() else { continue }
            delay = min(delay, session.pollHidden(now))
            if session.pacing.coveredWork { work = true }
        }
        return (delay, work)
    }

    func setHostFocused(_ active: Bool) {
        guard active != hostFocused else { return }
        hostFocused = active
        if !active { cancelPointer() }
        focusedClient?.focus(active)
        if hasVisible { dirty = true }
    }

    private func applyOverlay(_ change: InCanvas.OverlayChange, _ id: Int, result: inout DrainResult) {
        guard let slot = slots[id] else { return }
        if change.closed {
            if close(id, requested: false) { result.removed.append(id) }
            result.changed = true
            return
        }
        if change.reposition || reflowOverlays {
            slot.outer = change.rect
            slot.sync(canvas: size, scale: scale)
            if slot.visible { dirty = true }
        }
        slot.acceptsFocus = change.acceptsFocus
        let oldBand = slot.band
        slot.band = change.band
        if slot.visible != change.visible {
            if change.visible {
                slot.setVisible(true)
                slot.sync(canvas: size, scale: scale)
                raise(id)
            } else { hide(id) }
            result.changed = true
        } else if oldBand != slot.band, slot.visible {
            raise(id)
            result.changed = true
        }
        switch change.keys {
        case .take where slot.visible && slot.acceptsFocus: setFocus(id)
        case .release: fallbackFocus(after: id)
        default: break
        }
        if change.changed {
            result.changed = true
            if slot.visible { dirty = true }
        }
    }

    /// Callbacks can enqueue more work. Limit a single turn, preserving the
    /// queue and its wake for the next event instead of spinning in WASM.
    @discardableResult
    func drainAll(at now: Double = 0, primaryFocus: (order: UInt64, key: String)? = nil,
                  opened: [AnyWindowSpec] = []) -> DrainResult {
        var result = DrainResult()
        guard !isClosed else { return result }
        let previous = focused
        var latest = primaryFocus
        var pending = opened
        for _ in 0..<8 {
            var progress = false
            if acceptsDynamicWindows { pending.append(contentsOf: RuneMultiWindow.takeOpened()) }
            if !pending.isEmpty {
                for spec in RuneMultiWindow.flatten(pending) { open(spec) }
                pending.removeAll()
                progress = true
            }
            for (id, command) in inbox.take() where slots[id] != nil {
                apply(command, to: id, result: &result)
                progress = true
            }
            for id in slots.keys.sorted() {
                guard let slot = slots[id],
                      let changes = slot.child?.changes(canvas: size, pointer: lastPointer, scale: scale, at: now)
                        ?? slot.pendingRequests?() else { continue }
                if let focus = changes.focus, focus.order >= (latest?.order ?? 0) { latest = focus }
                if changes.quit { result.shouldQuit = true }
                if changes.updated || !changes.commands.isEmpty || !changes.opened.isEmpty || changes.quit {
                    progress = true
                }
                if !changes.opened.isEmpty { pending.append(contentsOf: changes.opened) }
                if let overlay = changes.overlay {
                    applyOverlay(overlay, id, result: &result)
                    progress = progress || overlay.changed || overlay.closed
                }
                for command in changes.commands { apply(command, to: id, result: &result) }
            }
            reflowOverlays = false
            if !progress { break }
            result.changed = true
        }
        for spec in RuneMultiWindow.flatten(pending) { open(spec) }
        if let latest { focusKey(latest.key) }
        result.focusChanged = focused != previous
        result.primaryFocused = primaryFocused
        result.changed = result.changed || result.focusChanged
        return result
    }

    func stepAll(at now: Double, srgbBlend: Bool, gpu: Bool, outlineGliding: Bool? = nil) throws {
        for id in zOrder {
            guard let slot = slots[id], slot.visible, let child = slot.child else { continue }
            slot.clientFrame = try child.draw(at: now, srgbBlend: srgbBlend, gpu: gpu, outlineGliding: outlineGliding)
        }
    }

    func append(to target: inout RenderFrame) {
        for id in zOrder {
            guard let slot = slots[id], slot.visible, let child = slot.child, let frame = slot.clientFrame else { continue }
            let style = InCanvas.ChromeStyle(outer: slot.outer, content: slot.content, scale: scale,
                titled: slot.metrics.titled, shadow: slot.shadow, transparent: slot.transparent,
                focused: hostFocused && focused == id, dark: child.dark, srgbBlend: target.srgbBlend,
                closeHovered: closeHovered == id, closePressed: interaction.closePressedSlot == id,
                clearColor: frame.clearColor)
            style.appendFrame(frame, to: &target)
        }
    }

    func markPresented() {
        var ready: [() -> Void] = []
        hadVisible = hasVisible
        dirty = false
        for id in zOrder {
            guard let slot = slots[id], slot.visible, slot.clientFrame != nil else { continue }
            if !slot.presented, let handle = slot.handle {
                handle.setReady(true)
                slot.sync(canvas: size, scale: scale)
                if let callback = slot.onReady {
                    slot.onReady = nil
                    ready.append { WebCanvasReady.enqueue(callback, handle: handle) }
                }
            }
            slot.presented = true
            slot.child?.submitted()
        }
        for callback in ready { callback() }
    }

    func shutdown() {
        guard !isClosed else { return }
        isClosed = true
        cancelPointer()
        setFocus(nil)
        zOrder.removeAll()
        for slot in slots.values { slot.close() }
        slots.removeAll()
        _ = inbox.take()
    }
}
