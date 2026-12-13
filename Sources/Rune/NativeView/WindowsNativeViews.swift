#if os(Windows)
import CRuneWin32

@MainActor
final class WindowsNativeViewBacking: NativeViewBacking {
    fileprivate weak var view: NativeView?
    private(set) var raw: OpaquePointer?
    var handle: UnsafeMutableRawPointer? { rune_win_view_handle(raw) }
    var inWindow: Bool { rune_win_view_attached(raw, nil) != 0 }
    var hasSubviews: Bool { rune_win_view_occupied(raw) != 0 }

    init(_ view: NativeView) {
        self.view = view
        raw = rune_win_view_create(view.id.rawValue, Unmanaged.passUnretained(self).toOpaque()) { context, _, kind, value in
            guard let context, kind == RUNE_VIEW_CHILDREN_CHANGED else { return }
            let slot = Unmanaged<WindowsNativeViewBacking>.fromOpaque(context).takeUnretainedValue()
            MainActor.assumeIsolated {
                slot.view?.updatePlacement(attached: slot.inWindow, occupied: value != 0)
            }
        }
    }

    isolated deinit { rune_win_view_destroy(raw) }

    fileprivate func update() {
        view?.updatePlacement(attached: inWindow, occupied: hasSubviews)
    }
}

/// HWND ownership follows the slot, not the window. Unmounted slots park
/// until their next placement and continue to own application child HWNDs.
@MainActor
final class WindowsNativeViews {
    private var raw: OpaquePointer?
    private weak var inbox: NativeFocusInbox?
    private var shown: [WindowsNativeViewState] = []
    private var mounted: [NativeViewId: WindowsNativeViewBacking] = [:]
    private var retryPlacement = false

    isolated deinit { detach() }

    private func attach(_ hwnd: UnsafeMutableRawPointer?) -> OpaquePointer? {
        if let raw { return raw }
        guard let hwnd else { return nil }
        raw = rune_win_views_create(hwnd, Unmanaged.passUnretained(self).toOpaque()) { context, value, kind, data in
            guard let context else { return }
            let host = Unmanaged<WindowsNativeViews>.fromOpaque(context).takeUnretainedValue()
            let id = NativeViewId(rawValue: value)
            let event: NativeFocusEvent
            switch Int(kind) {
            case RUNE_VIEW_ENTERED: event = .entered(view: id, seq: data)
            case RUNE_VIEW_REFUSED: event = .refused(view: id, seq: data)
            case RUNE_VIEW_CLICKED: event = .clickedIn(view: id)
            case RUNE_VIEW_TABBED_OUT: event = .tabbedOut(view: id, dir: NativeFocusDirection(backward: data != 0))
            default: return
            }
            MainActor.assumeIsolated { host.inbox?.push(event) }
        }
        return raw
    }

    func matches(_ source: any NativeViewWindowSource) -> Bool {
        if retryPlacement || source.nativeViewState?.focus.hasPendingCommand == true { return false }
        let draws = source.nativeViews()
        if draws.isEmpty { return shown.isEmpty }
        return WindowsNativeViewPlan(previous: shown, draws: draws).matches(shown) &&
            shown.allSatisfy { rune_win_view_attached(mounted[$0.viewId]?.raw, raw) != 0 }
    }

    func sync(_ source: any NativeViewWindowSource, in window: UnsafeMutableRawPointer?) {
        let draws = source.nativeViews()
        guard !(draws.isEmpty && shown.isEmpty && source.nativeViewState?.focus.hasPendingCommand != true) else { return }
        inbox = source.nativeViewState?.inbox
        guard let host = attach(window) else {
            if case let .enter(id, _, seq) = source.takeNativeViewFocusCommand() {
                inbox?.push(.refused(view: id, seq: seq))
            }
            return
        }
        let plan = WindowsNativeViewPlan(previous: shown, draws: draws)
        if retryPlacement || !plan.matches(shown) ||
            shown.contains(where: { rune_win_view_attached(mounted[$0.viewId]?.raw, host) == 0 }) {
            apply(plan, draws: draws, to: host)
        }
        switch source.takeNativeViewFocusCommand() {
        case let .enter(id, dir, seq): rune_win_views_enter(host, id.rawValue, dir == .backward ? 1 : 0, seq)
        case let .reclaim(id): rune_win_views_reclaim(host, id?.rawValue ?? 0, 0)
        case nil: break
        }
    }

    private func apply(_ plan: WindowsNativeViewPlan, draws: [NativeViewDraw], to host: OpaquePointer) {
        var next: [WindowsNativeViewState] = []
        var ops: [RuneWinViewPosition] = []
        var clipOrder: [UInt] = []
        var failed = false
        for id in plan.hidden {
            guard let slot = mounted.removeValue(forKey: id) else { continue }
            rune_win_view_detach(slot.raw, host)
            if let inbox { slot.view?.unbind(inbox) }
            slot.update()
        }
        let old = Dictionary(uniqueKeysWithValues: shown.map { ($0.viewId, $0) })
        for (index, state) in plan.placements {
            guard let view = draws[index].view,
                  let slot = view.ensureBacking() as? WindowsNativeViewBacking, let raw = slot.raw else { continue }
            let same = rune_win_view_attached(raw, host) != 0 && !retryPlacement
            guard rune_win_view_attach(raw, host) != 0 else {
                failed = true
                continue
            }
            view.bind(inbox)
            let changes = state.changes(since: same ? old[state.viewId] : nil)
            if changes.hit { rune_win_view_set_enabled(raw, state.hitEnabled ? 1 : 0) }
            if changes.inner {
                rune_win_view_set_inner(raw, state.inner.x, state.inner.y, state.inner.width, state.inner.height)
            }
            if changes.region {
                let region = state.region
                if rune_win_view_set_region(raw, region?.right ?? 0, region?.bottom ?? 0, region?.ellipse ?? 0) == 0 {
                    failed = true
                }
            }
            clipOrder.append(rune_win_view_clip(raw))
            ops.append(RuneWinViewPosition(slot: raw, x: state.clip.x, y: state.clip.y, width: state.clip.width,
                                           height: state.clip.height, show: changes.show ? 1 : 0,
                                           move: changes.clip ? 1 : 0))
            next.append(state)
            mounted[state.viewId] = slot
            slot.update()
        }
        var reorder = false
        if clipOrder.count > 1 {
            var topToBottom = [UInt](repeating: 0, count: 512)
            let count = rune_win_views_order(host, &topToBottom, topToBottom.count)
            topToBottom.removeSubrange(count...)
            reorder = WindowsNativeViewPlan.needsReorder(topToBottom: topToBottom, bottomToTop: clipOrder)
        }
        if rune_win_views_place(host, ops, ops.count, reorder ? 1 : 0) == 0 { failed = true }
        retryPlacement = failed
        shown = next
    }

    func reclaimOnPress() {
        if let raw, rune_win_views_focused(raw) != 0 { rune_win_views_reclaim(raw, 0, 1) }
    }

    func detach() {
        guard let host = raw else { return }
        for slot in mounted.values {
            rune_win_view_detach(slot.raw, host)
            if let inbox { slot.view?.unbind(inbox) }
            slot.update()
        }
        rune_win_views_destroy(host)
        raw = nil
        mounted.removeAll()
        shown.removeAll()
        inbox = nil
        retryPlacement = false
    }
}
#endif
