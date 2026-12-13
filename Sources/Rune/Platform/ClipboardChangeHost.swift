extension App {
    /// Runs one app update on the host's UI thread when the OS clipboard
    /// changes. No clipboard is read and the hook does not observe PRIMARY.
    public func onClipboardChange(_ hook: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onClipboardChangeHook = hook
        return copy
    }

    public func clearOnClipboardChange() -> Self {
        var copy = self
        copy.onClipboardChangeHook = nil
        return copy
    }
}

extension AppWindowSpec {
    /// Overrides the clipboard hook for this window alone.
    public func onClipboardChange(_ hook: @escaping (inout State, inout Tx) -> Void) -> Self {
        var copy = self
        copy.onClipboardChange = hook
        return copy
    }

    public func clearOnClipboardChange() -> Self {
        var copy = self
        copy.onClipboardChange = nil
        return copy
    }
}

extension Runtime {
    /// Installs an observer only for live app windows. Headless runtimes use
    /// dispatchClipboardChange directly and never start an OS listener.
    func watchClipboardChanges(shared: AppShared<State>?, board: Clipboard = .shared) {
        clipboardSubscription = nil
        guard onClipboardChange != nil, let shared else { return }
        let id = runtimeId
        clipboardSubscription = board.onChanged { [weak shared] in
            shared?.enqueueHotAction { runtime, now in
                guard runtime.runtimeId == id, runtime.clipboardSubscription != nil else { return }
                runtime.dispatchClipboardChange(at: now)
            }
        }
    }

    /// Delivers a clipboard change as an ordinary app update.
    @discardableResult
    public func dispatchClipboardChange(at now: Double? = nil) -> Bool {
        guard let hook = onClipboardChange else { return false }
        update(at: now, hook)
        return true
    }
}
