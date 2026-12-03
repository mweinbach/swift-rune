import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

// =============================================================================
// keep_awake host glue for the Linux SDL and Win32 window hosts
// (`window/host.rs` `sync_keep_awake` / `set_keep_awake` / `apply_tx_keep_awake`, `38695c064`)
// =============================================================================

/// Per-window keep-awake host for the portable desktop hosts (Linux SDL2, Win32): seeds
/// `Cx.keepAwake()`, routes `WindowHandle.setKeepAwake` and drained `Tx.setKeepAwake`
/// requests, and acquires/releases the platform hold as the window shows and hides. The macOS
/// counterpart is `MacKeepAwakeWindowHost`.
///
/// On Wayland the idle inhibitor needs the window's `wl_surface`; SDL2 does not expose it, so
/// the default backend falls back to its X11/D-Bus ScreenSaver path there.
@MainActor
final class DesktopKeepAwakeHost<State> {
    private let keepAwake: KeepAwakeWindow
    private weak var runtime: Runtime<State>?
    private var closed = false

    init(handle: WindowHandle, runtime: Runtime<State>, requested: Bool, reason: String) {
        self.runtime = runtime
        self.keepAwake = KeepAwakeWindow(handle: handle, requested: requested, reason: reason)
        _ = runtime.setKeepAwake(keepAwake.controller.requested)
        runtime.onKeepAwakeRequest = { [weak self] request in
            MainActor.assumeIsolated { self?.keepAwake.apply(request) }
        }
        keepAwake.bind { [weak self] request in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.keepAwake.set(request, runtime: { [weak self] in self?.runtime?.setKeepAwake($0) ?? false })
            }
        }
    }

    /// `Host::sync_keep_awake`: call on show / hide / minimize / native recreate.
    func sync(shown: Bool) {
        guard !closed else { return }
        keepAwake.sync(shown: shown)
    }

    /// Releases any hold before the native window drops.
    func close() {
        guard !closed else { return }
        closed = true
        runtime?.onKeepAwakeRequest = nil
        keepAwake.close()
    }
}
