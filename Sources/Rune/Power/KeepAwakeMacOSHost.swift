import Foundation
#if os(macOS) && canImport(AppKit)
import AppKit
import ObjectiveC

// =============================================================================
// macOS window-host keep-awake wiring (`window/host/lifecycle.rs` set/sync_keep_awake,
// `events/user.rs` WakeEvent::KeepAwake, `lifecycle/close.rs`, commit `38695c064`)
// =============================================================================

nonisolated(unsafe) private var keepAwakeHostKey: UInt8 = 0

/// Attaches keep-awake to one AppKit window: seeds `App.keepAwake`, routes
/// `WindowHandle.setKeepAwake` and `Tx.setKeepAwake` to a ``KeepAwakeController``, follows the
/// window's visibility (order in/out, miniaturize, occlusion changes), and releases the hold when
/// the window closes. Retained by the window itself (associated object), so hosts need one call.
@MainActor
public final class MacKeepAwakeWindowHost<State> {
    public let keepAwake: KeepAwakeWindow
    private weak var window: NSWindow?
    private weak var runtime: Runtime<State>?
    private var observers: [NSObjectProtocol] = []
    private var closed = false

    /// Wires keep-awake for `window`; returns the attached host (also retained by `window`).
    @discardableResult
    public static func attach(
        window: NSWindow,
        handle: WindowHandle,
        runtime: Runtime<State>,
        requested: Bool,
        reason: String
    ) -> MacKeepAwakeWindowHost<State> {
        let host = MacKeepAwakeWindowHost(window: window, handle: handle, runtime: runtime, requested: requested, reason: reason)
        objc_setAssociatedObject(window, &keepAwakeHostKey, host, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return host
    }

    private init(window: NSWindow, handle: WindowHandle, runtime: Runtime<State>, requested: Bool, reason: String) {
        self.window = window
        self.runtime = runtime
        self.keepAwake = KeepAwakeWindow(
            handle: handle,
            requested: requested,
            reason: reason
        )
        runtime.setKeepAwake(keepAwake.controller.requested)
        runtime.onKeepAwakeRequest = { [weak self] request in
            MainActor.assumeIsolated { self?.keepAwake.apply(request) }
        }
        keepAwake.bind { [weak self] request in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.keepAwake.set(request, runtime: { [weak self] in self?.runtime?.setKeepAwake($0) ?? false })
            }
        }
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSWindow.didBecomeKeyNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncVisibility() }
            })
        }
        observers.append(center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
        syncVisibility()
    }

    /// `Host::sync_keep_awake`: shown = ordered in and not miniaturized.
    public func syncVisibility() {
        guard !closed, let window else { return }
        keepAwake.sync(shown: window.isVisible && !window.isMiniaturized)
    }

    /// Releases the hold and detaches (`lifecycle/close.rs`); idempotent.
    public func close() {
        guard !closed else { return }
        closed = true
        keepAwake.close()
        runtime?.onKeepAwakeRequest = nil
        let center = NotificationCenter.default
        for observer in observers { center.removeObserver(observer) }
        observers.removeAll()
        if let window {
            objc_setAssociatedObject(window, &keepAwakeHostKey, nil, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
    }
}
#endif
