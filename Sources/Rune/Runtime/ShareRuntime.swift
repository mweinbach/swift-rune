import Foundation
import RuneMotion

extension Runtime {
    var shareRequested: Bool { sharing?.requested == true }
    var hasShareAnswers: Bool { sharing?.hasAnswers == true }
    public var pendingShare: Share? { sharing?.active?.payload }

    /// Capture-friendly payload for headless and inspector hosts.
    public func shareJSON() -> [String: Any]? { pendingShare?.json }

    func requestShare(_ request: ShareRequest) {
        if OffscreenScope.dialogsSuppressed {
            offscreenRequests.shares.append(request.answer)
            return
        }
        if sharing == nil { sharing = Sharing() }
        sharing?.request(request, overlay: nativeOverlay)
        waker.wake()
    }

    func takeShare(waker: Waker? = nil) -> ShownShare? {
        guard !OffscreenScope.dialogsSuppressed else { return nil }
        return sharing?.take(waker: waker ?? self.waker) { anchor in
            let rect: MotionRect
            switch anchor {
            case .key(let key):
                guard let bounds = anchorRect(forKey: key) else { return nil }
                rect = bounds
            case .point(let x, let y):
                rect = .fromXYWH(x, y, 0, 0)
            }
            return rect.scaled(by: zoom())
        }
    }

    @discardableResult
    func refuseShare(_ why: String) -> Bool {
        guard !OffscreenScope.dialogsSuppressed,
              sharing?.answer(.failure(.unsupported(why))) == true else { return false }
        waker.wake()
        return true
    }

    func dismissShare() {
        if sharing?.answer(.success(nil)) == true { waker.wake() }
    }

    /// Resolve a headless or currently presented request. The callback runs
    /// on the next input turn, consistent with native picker completions.
    public func resolveShare(_ result: ShareResult) throws(ShareError) {
        guard sharing?.answer(result) == true else { throw .failed("no share sheet is open") }
        waker.wake()
    }

    @discardableResult
    func flushShareAnswers(at now: Double) -> Bool {
        guard let sharing, sharing.hasAnswers else { return false }
        let batch = sharing.takeCompletions()
        for (answer, result) in batch {
            withErasedState({ state, tx in answer(&state, result, &tx) }, at: now)
        }
        return !batch.isEmpty
    }

    /// Teardown still has access to app state. Respond before releasing it,
    /// and bound callback chains which keep requesting another presentation.
    func cancelShares(at now: Double? = nil) {
        guard let sharing else { return }
        #if os(macOS)
        forgetNativeShares()
        #endif
        var remaining = 64
        while remaining > 0 {
            sharing.answer(.success(nil))
            let batch = sharing.takeCompletions()
            if batch.isEmpty { return }
            for (answer, result) in batch.prefix(remaining) {
                remaining -= 1
                withErasedState({ state, tx in answer(&state, result, &tx) }, at: now ?? currentTime)
            }
        }
        sharing.drop()
    }
}
