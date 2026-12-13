#if os(Windows) || os(Linux)
import Foundation
import CRuneDesktopServices

/// The worker owns the portal connection. The host retains only the immutable
/// parent snapshot and a cancellation signal it can fire during teardown.
final class DesktopFilePortal: @unchecked Sendable {
    #if os(Linux)
    let job: OpaquePointer?

    init(window: String = "", appID: String? = nil) {
        job = rune_portal_picker_create(window, appID)
    }

    func cancel() { rune_portal_picker_cancel(job) }

    deinit { rune_portal_picker_free(job) }
    #else
    let standalone: Bool
    private let slot = Win32FileDialog.Slot()
    init(standalone: Bool = false) { self.standalone = standalone }

    func perform(_ work: () -> Int32) -> Int32 {
        guard slot.begin(on: rune_picker_thread_id()) else { return 0 }
        defer { slot.finish() }
        return work()
    }

    func cancel() {
        let close: @Sendable (UInt32) -> Bool = { rune_picker_close_dialogs($0) != 0 }
        guard slot.cancel(close) else { return }
        // The STA may still be constructing its dialog. The first successful
        // post or the worker leaving the occupied slot stops the retries.
        Thread.detachNewThread { [slot] in
            for _ in 0..<200 {
                Thread.sleep(forTimeInterval: 0.01)
                if !slot.retry(close) { return }
            }
        }
    }
    #endif
}

/// A picker may run a nested native loop. Keep it off the frame thread and
/// transfer its answer back to the window's normal event pump.
final class DesktopFileDialogPresenter {
    typealias Show = @Sendable (FileDialogPending, UInt) -> RuntimeFileDialogResult
    private let show: Show?
    private var presenting: Operation?
    private var ticket: DesktopDialogActivity.Ticket?

    private final class Operation: @unchecked Sendable {
        let pending: FileDialogPending
        private let lock = NSLock()
        private var answer: RuntimeFileDialogResult?

        private let portal: DesktopFilePortal

        init(_ pending: FileDialogPending, portal: DesktopFilePortal) {
            self.pending = pending
            self.portal = portal
        }

        func cancel() { portal.cancel() }
        deinit { portal.cancel() }

        func perform(parent: UInt, show: Show?, waker: Waker) {
            // IFileDialog requires an STA. A fresh thread avoids inheriting a
            // thread-pool worker's incompatible COM apartment.
            Thread.detachNewThread { [weak self, pending, portal] in
                guard self != nil else { return }
                let result = show?(pending, parent) ??
                    DesktopFileDialogPresenter.choose(pending, parent: parent, portal: portal)
                guard let self else { return }
                lock.withLock { answer = result }
                waker.wake()
            }
        }

        func completed() -> RuntimeFileDialogResult? { lock.withLock { answer } }
    }

    init(show: Show? = nil) {
        self.show = show
    }

    private static func choose(_ pending: FileDialogPending, parent: UInt,
                               portal: DesktopFilePortal) -> RuntimeFileDialogResult {
        do throws(FileDialogError) {
            return .success(try DesktopServices.chooseAnswer(
                kind: pending.kind, options: pending.options, parent: parent, portal: portal))
        } catch {
            return .failure(error)
        }
    }

    static func presentStandalone(_ pending: FileDialogPending,
                                  answer: @escaping OverlayFileDialogs.Answer) -> OverlayFileDialogs.Cancel {
        #if os(Windows)
        let portal = DesktopFilePortal(standalone: true)
        #else
        let portal = DesktopFilePortal()
        #endif
        Thread.detachNewThread { answer(choose(pending, parent: 0, portal: portal)) }
        return { portal.cancel() }
    }

    func pump<State>(
        runtime: Runtime<State>, parent: UInt = 0,
        portal: @autoclosure () -> DesktopFilePortal = DesktopFilePortal(), at now: Double
    ) {
        runtime.refuseShare("this platform has no share sheet Rune can show")
        runtime.refuseUserPresence()
        if let operation = presenting {
            guard let result = operation.completed() else { return }
            presenting = nil
            ticket = nil
            runtime.answerHostedFileDialog(operation.pending, result, at: now)
        }
        guard let pending = runtime.takeHostedFileDialog(at: now) else { return }
        let operation = Operation(pending, portal: portal())
        presenting = operation
        ticket = .init()
        operation.perform(parent: parent, show: show, waker: runtime.waker)
    }

    func cancel<State>(runtime: Runtime<State>, at now: Double) {
        presenting?.cancel()
        presenting = nil
        ticket = nil
        runtime.cancelFileDialogs(at: now)
        runtime.cancelShares(at: now)
        runtime.cancelUserPresence()
    }
}
#endif
