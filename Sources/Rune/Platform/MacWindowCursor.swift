import Foundation
import RuneMotion

/// AppKit owns the resize cursor for the whole live-resize interval. A
/// cursorUpdate on the way out must not restore a stale pre-resize image.
internal enum MacOSCursorSync: Equatable {
    case synced, deferred

    enum Action { case apply, hold }

    mutating func sync(inLiveResize: Bool) -> Action {
        self = inLiveResize ? .deferred : .synced
        return self == .synced ? .apply : .hold
    }

    mutating func reassert(inLiveResize: Bool) -> Action {
        if inLiveResize { self = .deferred }
        return self == .deferred ? .hold : .apply
    }

    mutating func postResize(inLiveResize: Bool) -> Action {
        guard self == .deferred, !inLiveResize else { return .hold }
        self = .synced
        return .apply
    }

    mutating func reset() { self = .synced }

    static func skipHelp(animating: Bool, scrolling: Bool, appDragging: Bool, dragOut: Bool,
                         pointerGrabbed: Bool, inLiveResize: Bool) -> Bool {
        (animating && scrolling) || appDragging || dragOut || pointerGrabbed || inLiveResize
    }
}

internal protocol MacWindowCursorSource: AnyObject {
    func windowCursor(focused: Bool) -> Cursor
    func windowCursorActive(focused: Bool) -> Bool
    func windowToolTips(inLiveResize: Bool) -> [(MotionRect, String)]?
}

extension Runtime: MacWindowCursorSource {
    func windowCursorActive(focused: Bool) -> Bool {
        pointer() != nil || hookPointer != nil || (focused && (isPointerLocked || pointerMode.grab != .none))
    }

    func windowCursor(focused: Bool) -> Cursor {
        WindowPointerGrab.resolveCursor(currentCursor(), hideCursor: hidesCursor, focused: focused)
    }

    /// nil preserves installed regions, [] clears them. Project from view to
    /// window points once, before AppKit rounds to backing pixels.
    func windowToolTips(inLiveResize: Bool) -> [(MotionRect, String)]? {
        guard !MacOSCursorSync.skipHelp(
            animating: isAnimating, scrolling: a11yScrollActive,
            appDragging: isAppDragging(), dragOut: activeDragOut != nil,
            pointerGrabbed: pointerMode.grab != .none || isPointerLocked,
            inLiveResize: inLiveResize
        ) else { return nil }
        let scale = zoom()
        return helpState.regions.map { rect, text in
            let r = rect * scale
            return (MotionRect(left: r.x, top: r.y, right: r.z, bottom: r.w), text)
        }
    }
}

#if os(macOS) && canImport(AppKit)
import AppKit

@MainActor
internal final class MacWindowCursor {
    private var gate: MacOSCursorSync = .synced
    private var applied: Cursor = .default
    private var desired = NativeCursorState()
    private var imageTimer: Timer?
    private var hasHelp = false
    private let toolTips = MacOSToolTipOwner()

    func sync(_ source: AnyObject, focused: Bool, on view: NSView, includeHelp: Bool = false) {
        guard let source = source as? any MacWindowCursorSource else { return }
        let live = view.inLiveResize || view.window?.inLiveResize == true
        if gate.sync(inLiveResize: live) == .apply {
            apply(source, focused: focused, view: view, afterResize: false)
        }
        if includeHelp { syncHelp(source, on: view, resizing: live) }
    }

    private func apply(_ source: any MacWindowCursorSource, focused: Bool, view: NSView, afterResize: Bool) {
        let active = source.windowCursorActive(focused: focused)
        if let next = desired.next(source.windowCursor(focused: focused), active: active) {
            MacOSHostViewHelper.applyCursor(next, previous: &applied, in: view)
        } else if active && afterResize {
            MacOSCursorCache.shared.apply(applied)
        } else if active {
            reassert(on: view)
        }
        guard case .image = applied, active else {
            imageTimer?.invalidate()
            imageTimer = nil
            return
        }
        // AppKit can restore another view's cursor without generating a mouse
        // event. Reassert only while the application actually owns an image.
        guard imageTimer == nil else { return }
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self, let view, let window = view.window, window.isVisible else {
                    self?.imageTimer?.invalidate()
                    self?.imageTimer = nil
                    return
                }
                let point = window.mouseLocationOutsideOfEventStream
                guard view.bounds.contains(view.convert(point, from: nil)) else { return }
                self.reassert(on: view)
            }
        }
        imageTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func syncHelp(_ source: any MacWindowCursorSource, on view: NSView, resizing: Bool) {
        guard let regions = source.windowToolTips(inLiveResize: resizing), hasHelp || !regions.isEmpty else { return }
        toolTips.sync(regions: regions, on: view)
        hasHelp = !regions.isEmpty
    }

    func reassert(on view: NSView) {
        guard case .image = applied else { return }
        let live = view.inLiveResize || view.window?.inLiveResize == true
        if gate.reassert(inLiveResize: live) == .apply { MacOSCursorCache.shared.apply(applied) }
    }

    func flush(_ source: AnyObject, on view: NSView) {
        guard gate == .deferred, let window = view.window,
              let source = source as? any MacWindowCursorSource,
              gate.postResize(inLiveResize: view.inLiveResize || window.inLiveResize) == .apply
        else { return }
        apply(source, focused: window.isKeyWindow, view: view, afterResize: true)
        syncHelp(source, on: view, resizing: false)
    }

    isolated deinit { imageTimer?.invalidate() }

    func reset(in view: NSView) {
        imageTimer?.invalidate()
        imageTimer = nil
        desired = NativeCursorState()
        gate.reset()
        MacOSHostViewHelper.applyCursor(.default, previous: &applied, in: view)
        if hasHelp {
            toolTips.sync(regions: [], on: view)
            hasHelp = false
        }
    }
}
#endif
