#if os(Linux)
import CRuneLinux

extension NativeView {
    /// The Xlib connection or Wayland display associated with this slot.
    /// Borrow it only on the UI thread while the native host is alive.
    @MainActor public func displayHandle() -> UnsafeMutableRawPointer? {
        (backing as? LinuxNativeViewBacking)?.handles?.display
    }

    /// Borrow the embedded X11 child or Wayland subsurface, never the
    /// parent window. Both handles use the same display connection.
    @MainActor public func withRawHandle<R>(_ use: (RawWindowHandle) throws -> R) throws -> R {
        guard let native = (backing as? LinuxNativeViewBacking)?.handles else { throw WindowHandleError.closed }
        if let surface = native.surface { return try use(.wayland(surface: OpaquePointer(surface))) }
        return try use(.xlib(window: native.xid))
    }

    @MainActor public func withRawDisplayHandle<R>(_ use: (RawDisplayHandle) throws -> R) throws -> R {
        guard let native = (backing as? LinuxNativeViewBacking)?.handles,
              let display = native.display else { throw WindowHandleError.closed }
        if native.surface != nil { return try use(.wayland(display: OpaquePointer(display))) }
        return try use(.xlib(display: OpaquePointer(display), screen: native.screen))
    }
}

private extension NativePhysicalRect {
    var linuxBounds: RuneLinuxViewRect {
        RuneLinuxViewRect(x: x, y: y, width: width, height: height)
    }
    var linuxBand: RuneLinuxViewBand {
        RuneLinuxViewBand(x: Int16(clamping: x), y: Int16(clamping: y),
                          width: UInt16(clamping: width), height: UInt16(clamping: height))
    }
}

private extension LinuxNativeViewPlan {
    func changes(from old: Self?) -> Int32 {
        guard let old else { return Int32(RuneViewAllChanges) }
        var changes: Int32 = 0
        if clip != old.clip { changes |= Int32(RuneViewChangeClip) }
        if inner != old.inner { changes |= Int32(RuneViewChangeInner) }
        if clipShape != old.clipShape { changes |= Int32(RuneViewChangeClipShape) }
        if containerShape != old.containerShape { changes |= Int32(RuneViewChangeInnerShape) }
        if hitEnabled != old.hitEnabled { changes |= Int32(RuneViewChangeInput) }
        return changes
    }
}

@MainActor private final class LinuxNativeViewBacking: NativeViewBacking {
    weak var view: NativeView?
    weak var owner: LinuxNativeViews?
    private(set) var attachment = LinuxNativeAttachment()
    private(set) var raw: OpaquePointer?
    private(set) var applied: LinuxNativeViewPlan?
    private var retired: [OpaquePointer] = []
    private var shape: X11NativeViewShape = []

    init(view: NativeView) { self.view = view }

    isolated deinit {
        rune_linux_view_destroy(raw)
        for old in retired { rune_linux_view_destroy(old) }
    }

    var handles: RuneLinuxNativeHandles? {
        var handles = RuneLinuxNativeHandles()
        return rune_linux_view_handles(raw, &handles) ? handles : nil
    }

    var handle: UnsafeMutableRawPointer? {
        guard let handles else { return nil }
        return handles.surface ?? UnsafeMutableRawPointer(bitPattern: handles.xid)
    }

    var inWindow: Bool { raw != nil && handles != nil }
    var hasSubviews: Bool { rune_linux_view_has_children(raw) }

    func updateChildren() {
        attachment.children = hasSubviews
        view?.updateLinuxPlacement(backed: raw != nil, wayland: attachment.backend == .wayland,
                                   children: attachment.children)
    }

    func attach(to host: LinuxNativeViews, parent: inout RuneLinuxNativeHandles, wakeType: UInt32) -> Bool {
        let backend: LinuxNativeViewBackend = parent.surface == nil ? .x11 : .wayland
        let hostID = parent.surface.map { UInt(bitPattern: $0) } ?? parent.xid
        var next = attachment
        let action = next.attach(backend, to: hostID)
        if action == .reuse && owner === host && raw != nil { return true }
        if action == .reparent && rune_linux_view_reparent(raw, &parent) {
            applied = nil
        } else {
            release()
            guard let created = rune_linux_view_create(&parent, wakeType) else { return false }
            raw = created
            shape = X11NativeViewShape(rawValue: rune_linux_view_shape(created))
        }
        owner = host
        attachment = next
        updateChildren()
        return true
    }

    func release() {
        if let raw {
            // Remove the wl_subsurface role before its parent goes away.
            // Keep the borrowed wl_surface alive for the slot's lifetime.
            if attachment.backend == .wayland {
                rune_linux_view_hide(raw)
                retired.append(raw)
            } else {
                rune_linux_view_destroy(raw)
            }
        }
        raw = nil
        owner = nil
        applied = nil
        attachment = LinuxNativeAttachment()
        updateChildren()
    }

    func hide() {
        guard attachment.mapped else { return }
        rune_linux_view_hide(raw)
        attachment.mapped = false
        applied = nil
    }

    func apply(_ draw: NativeViewDraw, scale: Float) -> Bool {
        let plan = attachment.backend == .wayland
            ? LinuxNativeViewPlan.wayland(draw, scale: scale)
            : LinuxNativeViewPlan.x11(draw, shape: shape)
        guard let plan else { hide(); return false }
        let changes = plan.changes(from: applied)
        guard changes != 0 else { return true }
        let clip = plan.clipShape?.map(\.linuxBand) ?? []
        let inner = plan.containerShape?.map(\.linuxBand) ?? []
        let success = clip.withUnsafeBufferPointer { clip in
            inner.withUnsafeBufferPointer { inner in
                rune_linux_view_apply(raw, plan.clip.linuxBounds, plan.inner.linuxBounds,
                                      clip.baseAddress, plan.clipShape == nil ? -1 : Int32(clip.count),
                                      inner.baseAddress, plan.containerShape == nil ? -1 : Int32(inner.count),
                                      plan.hitEnabled, changes)
            }
        }
        guard success else { hide(); return false }
        applied = plan
        attachment.mapped = true
        return true
    }
}

@MainActor final class LinuxNativeViews {
    private var slots: [NativeViewId: LinuxNativeViewBacking] = [:]
    private var shown: [NativeViewId] = []
    private weak var inbox: NativeFocusInbox?
    private var focused: NativeViewId?
    private var pending: NativeResponderCommand?

    isolated deinit { detach() }

    /// Called after successful presentation, including a CPU frame that
    /// reused its pixels. A moved child alone can require native updates.
    func sync(_ runtime: any NativeViewWindowSource, in window: OpaquePointer, scale: Float) {
        let draws = runtime.nativeViews()
        inbox = runtime.nativeViewState?.inbox
        if let command = runtime.takeNativeViewFocusCommand() {
            pending = command
            rune_linux_wake(rune_linux_id(window), rune_linux_wake_type(window))
        }
        if draws.isEmpty && shown.isEmpty { return }
        var parent = RuneLinuxNativeHandles()
        guard rune_linux_native_handles(window, &parent) != 0 else { hide(); return }
        let wake = rune_linux_wake_type(window)
        var next: [NativeViewId] = []
        var changed = false
        for index in NativeViewDraw.lastIndices(draws) {
            let draw = draws[index]
            guard let view = draw.view else { continue }
            let slot = (view.backing as? LinuxNativeViewBacking) ?? LinuxNativeViewBacking(view: view)
            view.backing = slot
            let wasAttached = slot.owner === self
            guard slot.attach(to: self, parent: &parent, wakeType: wake) else { continue }
            slots[view.id] = slot
            view.bind(inbox)
            let previous = slot.applied
            if slot.apply(draw, scale: scale) { next.append(view.id) }
            if !wasAttached || previous != slot.applied { changed = true }
        }
        if shown != next {
            let mounted = Set(next)
            for id in shown where !mounted.contains(id) && slots[id]?.owner === self {
                slots[id]?.hide()
            }
            changed = true
        }
        shown = next
        // An X11 client can restack siblings without moving them. The
        // server order check avoids configure requests when it still matches.
        guard changed || (next.count > 1 && parent.surface == nil) else { return }
        let order: [OpaquePointer?] = next.map { slots[$0]?.raw }
        order.withUnsafeBufferPointer { rune_linux_view_stack($0.baseAddress, Int32($0.count)) }
        rune_linux_view_commit(&parent)
    }

    /// Execute focus requests on the next event-loop turn, outside view
    /// construction. The shared event router preserves other hosts' events.
    func poll() -> Bool {
        guard !slots.isEmpty || pending != nil else { return false }
        var changed = false, checkFocus = false
        for (id, slot) in slots {
            guard slot.owner === self, slot.view != nil else {
                if slot.owner === self { slot.release() }
                slots.removeValue(forKey: id)
                shown.removeAll { $0 == id }
                continue
            }
            let events = Int(rune_linux_view_take_events(slot.raw))
            if events & RuneViewInvalid != 0 {
                slot.release()
                slots.removeValue(forKey: id)
                shown.removeAll { $0 == id }
                changed = true
            } else if events & RuneViewChildrenChanged != 0 {
                slot.updateChildren()
                changed = true
            }
            if events & RuneViewFocusChanged != 0 { checkFocus = true }
        }
        if checkFocus { checkHostedFocus() }
        if let command = pending {
            pending = nil
            switch command {
            case .enter(let id, let direction, let seq):
                if let slot = slots[id], slot.owner === self,
                   rune_linux_view_enter(slot.raw, direction == .backward, slot.view?.isOccupied == true) {
                    focused = id
                    inbox?.push(.entered(view: id, seq: seq))
                } else {
                    focused = nil
                    inbox?.push(.refused(view: id, seq: seq))
                }
            case .reclaim(let id):
                reclaim(id)
            }
            changed = true
        }
        return changed
    }

    func hostFocusChanged(_ active: Bool) {
        if active { focused = nil }
        else { checkHostedFocus() }
    }

    private func checkHostedFocus() {
        let next = shown.first { id in
            guard let slot = slots[id], slot.owner === self else { return false }
            return rune_linux_view_focused(slot.raw)
        }
        if let next, next != focused { inbox?.push(.clickedIn(view: next)) }
        focused = next
    }

    func scheduleReclaimOnRunePress() {
        if case .enter = pending { return }
        guard shown.contains(where: { id in
            guard let slot = slots[id], slot.owner === self else { return false }
            return rune_linux_view_focused(slot.raw)
        }) else { return }
        pending = .reclaim(view: nil)
    }

    private func reclaim(_ id: NativeViewId?) {
        for (key, slot) in slots where (id == nil || id == key) && slot.owner === self && slot.attachment.mapped {
            rune_linux_view_reclaim(slot.raw)
        }
        focused = nil
    }

    func hide() {
        for slot in slots.values where slot.owner === self { slot.hide() }
        focused = nil
        shown.removeAll(keepingCapacity: true)
    }

    func detach() {
        for slot in slots.values where slot.owner === self {
            if let inbox { slot.view?.unbind(inbox) }
            slot.release()
        }
        pending = nil
        inbox = nil
        focused = nil
        slots.removeAll()
        shown.removeAll()
    }
}
#endif
