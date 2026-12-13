// crates/rune/src/window/{handle,startup,spec/erased,host/lifecycle/close}.rs
import Foundation

public enum WindowHandleError: Error, Equatable, LocalizedError {
    case closed
    public var errorDescription: String? { "The window is closed." }
}

extension App {
    /// Called before onClose if the initial native window cannot be created
    /// and the host finishes. Its handles have already been closed.
    public func onOpenFailed(_ hook: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onOpenFailedHook = hook
        return copy
    }
}

extension AppWindowSpec {
    public func onOpenFailed(_ hook: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onOpenFailed = hook
        return copy
    }

    /// A permanently failed open runs this hook even though no window was shown.
    public func onClose(_ hook: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onClose = { state, tx in hook(&state, &tx); return true }
        return copy
    }
}

extension SharedWindowSpec {
    public func onOpenFailed(_ hook: @escaping (inout State, String, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onOpenFailed = hook
        return copy
    }
}

extension AnyWindowSpec {
    /// A rejected spec never owned a runtime. In particular, this must not
    /// construct its state or run its open, close or ready hooks.
    func reject(_ reason: String) {
        guard handle.markClosed(reason) else { return }
        rejectHeadlessOverlay(reason)
        if !isShared { nativeHostEntry?.closeAppQueue(reason: reason) }
    }

    func admitOpen(keyTaken: Bool) -> Bool {
        if key.isEmpty { reject("empty window key"); return false }
        if keyTaken {
            reject("a window keyed \(String(reflecting: key)) is already open")
            return false
        }
        return !handle.isClosed
    }
}

extension TypedHostedWindowEntry {
    func closeAppQueue(reason: String?) {
        if let reason { spec.appShared?.setWindowError(reason) }
        spec.appShared?.closeHost()
    }

    /// Return true if the host has permanently finished. Only a startup
    /// keep-running window may be asked to retry after a creation error.
    @discardableResult
    func finishCreation(
        error: String?, dynamic: Bool, runtimeObj: AnyObject? = nil, gpuLossFailed: Bool = false
    ) -> Bool {
        guard !handle.isClosed else { return true }
        if !gpuLossFailed { spec.appShared?.setWindowError(error) }
        guard let error else {
            if !gpuLossFailed { handle.setFailure(nil) }
            return false
        }
        guard dynamic || !spec.keepRunning else {
            handle.setFailure(error)
            return false
        }
        guard handle.markClosed(error) else { return true }
        closeAppQueue(reason: nil)
        // Failure may precede renderer creation. In this case initialize the
        // model for its hooks without building a view or starting a frame.
        let rt: Runtime<State>
        if let existing = runtimeObj as? Runtime<State> {
            rt = existing
        } else {
            rt = Runtime(state: spec.appSpec.makeState(), viewport: spec.appSpec.size, view: spec.appSpec.view)
            rt.turnHooks = spec.appSpec.turnHooks
        }
        rt.setWindowKey(spec.key)
        if rt.sharedState == nil && SharedStateRegistry.isShared(handle) {
            spec.configureRuntime?(rt)
        }
        if let failed = spec.onOpenFailed {
            rt.update { state, tx in failed(&state, error, &tx) }
        }
        if let close = spec.onClose { rt.onClose = close }
        _ = rt.dispatchClose()
        rt.cancelUserPresence()
        rt.cancelAfterPresented()
        rt.cancelFileDialogs(at: rt.currentTime)
        rt.cancelShares(at: rt.currentTime)
        rt.cancelPointer(at: rt.currentTime)
        rt.unlinkSharedState()
        return true
    }
}

enum WindowCreationRetry { case wait, retry, quit }
