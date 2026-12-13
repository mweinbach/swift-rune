import Foundation

/// A native offscreen turn is synchronous. Suppression follows the host thread across
/// nested runtime calls, without being inherited by child tasks or unrelated windows.
internal enum OffscreenScope {
    private static let dialogs = "dev.rune.offscreen.dialogs"
    private static let keys = "dev.rune.offscreen.refusalKeys"

    private static func active(_ key: String) -> Bool {
        #if os(WASI)
        false
        #else
        Thread.current.threadDictionary[key] != nil
        #endif
    }

    private static func enter<T>(_ key: String, _ body: () throws -> T) rethrows -> T {
        #if !os(WASI)
        let local = Thread.current.threadDictionary
        if local[key] != nil { return try body() }
        local[key] = true
        defer { local.removeObject(forKey: key) }
        #endif
        return try body()
    }

    static var dialogsSuppressed: Bool { active(dialogs) }
    static var refusalKeysSuppressed: Bool { active(keys) }

    static func suppressDialogs<T>(_ body: () throws -> T) rethrows -> T {
        try enter(dialogs, body)
    }

    static func suppressRefusalKeys<T>(_ body: () throws -> T) rethrows -> T {
        try enter(keys, body)
    }
}

/// Requests from a synthetic gesture have no native owner. Keep them separate so
/// they cannot supersede a deferred link, a queued popup, or an active picker.
internal struct OffscreenRequests {
    static let fileError = FileDialogError("offscreen input cannot open native file dialogs")
    static let linkError = OpenUrlError.failed("offscreen input cannot open external links")

    var popups: [ErasedPopupRequest] = []
    var files: [RuntimeFileDialogCallback] = []
    var shares: [ShareCallback] = []
    var links: [TxOpenUrlThenRequest] = []
    var refusedLink = false
    var draining = false
}

extension Runtime {
    /// Refuses dialogs from synthetic input, including a waiting file picker. A picker
    /// already on screen and menus belonging to ordinary input keep their owners.
    @discardableResult
    public func refuseOffscreenDialogs() -> Bool {
        refuseOffscreenRequests(includeWaitingFileDialog: true)
    }

    @discardableResult
    internal func refuseOffscreenRequests(includeWaitingFileDialog: Bool) -> Bool {
        guard !offscreenRequests.draining else { return false }
        offscreenRequests.draining = true
        defer { offscreenRequests.draining = false }
        return OffscreenScope.suppressDialogs {
            // One budget across every queue, including alternating URL / picker /
            // popup chains. No refusal can route a key back into ordinary input.
            var remaining = 64
            var refused = false
            while remaining > 0 {
                let initial = remaining
                while remaining > 0, !offscreenRequests.popups.isEmpty {
                    let batch = offscreenRequests.popups
                    offscreenRequests.popups = []
                    for menu in batch.prefix(remaining) {
                        remaining -= 1
                        if !menu.isFieldMenu {
                            runOffscreenRefusal { state, tx in menu.onPick(&state, nil, &tx) }
                        }
                    }
                }
                while remaining > 0 {
                    if includeWaitingFileDialog { collectWaitingFileDialogs() }
                    guard !offscreenRequests.files.isEmpty else { break }
                    let batch = offscreenRequests.files
                    offscreenRequests.files = []
                    for answer in batch.prefix(remaining) {
                        remaining -= 1
                        runOffscreenRefusal { state, tx in
                            answer(&state, .failure(OffscreenRequests.fileError), &tx)
                        }
                    }
                }
                while remaining > 0, !offscreenRequests.shares.isEmpty {
                    let batch = offscreenRequests.shares
                    offscreenRequests.shares = []
                    for answer in batch.prefix(remaining) {
                        remaining -= 1
                        runOffscreenRefusal { state, tx in
                            answer(&state, .failure(.unsupported("offscreen input cannot open a share sheet")), &tx)
                        }
                    }
                }
                if takeWindowMenu() != nil { refused = true }
                while remaining > 0, !offscreenRequests.links.isEmpty {
                    let batch = offscreenRequests.links
                    offscreenRequests.links = []
                    for link in batch.prefix(remaining) {
                        remaining -= 1
                        runOffscreenRefusal { state, tx in
                            _ = link.invoke(&state, .failure(OffscreenRequests.linkError), &tx)
                        }
                    }
                }
                if offscreenRequests.refusedLink {
                    offscreenRequests.refusedLink = false
                    refused = true
                }
                if remaining == initial { return refused }
                refused = true
            }
            if includeWaitingFileDialog { collectWaitingFileDialogs() }
            _ = takeWindowMenu()
            offscreenRequests = OffscreenRequests()
            return refused
        }
    }

    private func runOffscreenRefusal(_ body: (inout Any, inout Tx) -> Void) {
        OffscreenScope.suppressRefusalKeys {
            withErasedState(body, at: currentTime, why: CommitWhy.dirty)
        }
    }

    private func collectWaitingFileDialogs() {
        if case .requested(let entry) = runtimeFileDialogState {
            runtimeFileDialogState = .closed
            offscreenRequests.files.append(entry.onAnswer)
        }
        for pending in sync2921.queuedOpenFiles {
            if let request = sync2921.inFlightOpenFiles.removeValue(forKey: pending.id) {
                refuseOffscreenOpenFiles(request)
            }
        }
        sync2921.queuedOpenFiles.removeAll(keepingCapacity: true)
    }

    internal func refuseOffscreenOpenFiles(_ request: TxOpenFilesRequest) {
        offscreenRequests.files.append { state, _, tx in
            _ = request.invoke(&state, .failure(OffscreenRequests.fileError), &tx)
        }
    }
}

extension Runtime {
    /// Host input precedes synthetic updates even when no surface can be acquired.
    /// Most platform events dispatch immediately in Swift. An outstanding frame
    /// may still own sent keys, touches, or replies from the previous wake.
    internal func prepareOffscreenInput(_ compositor: AnyCompositor<State>?, at time: Double) {
        guard compositor?.offscreenWorkPending == true, !OffscreenScope.dialogsSuppressed else { return }
        if queuedInputWaiting || !pendingSentKeys.isEmpty || hasPendingDispatch {
            _ = frame(at: time)
        }
    }

    /// The compositor borrows the device only for its callback. Native clipboard
    /// writes flush in recordCopy. Refuse synthetic UI before processing close and
    /// quit, and once more for requests raised by shell callbacks during teardown.
    @discardableResult
    internal func runOffscreenTurn(
        _ compositor: AnyCompositor<State>?,
        gpu: @autoclosure () -> OffscreenGPU?,
        invalidate: () -> Void,
        applyShell: () -> Void
    ) -> OffscreenUpdate? {
        guard let compositor, !OffscreenScope.dialogsSuppressed else { return nil }
        let update = OffscreenScope.suppressDialogs { () -> OffscreenUpdate? in
            let device = gpu()
            var result = compositor.offscreenWake(self, gpu: device)
            device?.endWake()
            if device?.used == true { result?.usedWindowRenderer = true }
            guard var result else { return nil }
            if result.usedWindowRenderer { invalidate() }
            if refuseOffscreenRequests(includeWaitingFileDialog: false) { result.redraw = true }
            applyShell()
            if refuseOffscreenRequests(includeWaitingFileDialog: false) { result.redraw = true }
            return result
        }
        if update != nil { compositor.offscreenWakeFinished(self) }
        return update
    }
}
