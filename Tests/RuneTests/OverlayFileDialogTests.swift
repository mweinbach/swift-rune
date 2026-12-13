// crates/rune/src/overlay/file_dialog_tests.rs and file_dialog/{photos,windows}_tests.rs
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Overlay file dialogs")
struct OverlayFileDialogTests {
    struct State {
        var callbacks = 0
        var polls = 0
        var single: FileDialogResult?
        var photos: PhotoPickerError?
        var shownWhenAnswered: Bool?
    }

    final class Picker: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [(FileDialogPending, OverlayFileDialogs.Answer)] = []
        private var stops = 0
        var cancellations: Int { lock.withLock { stops } }
        var count: Int { lock.withLock { pending.count } }
        var lastRequest: FileDialogPending? { lock.withLock { pending.last?.0 } }

        var presenter: OverlayFileDialogs.Present {
            { [self] request, answer in
                lock.withLock { pending.append((request, answer)) }
                return { [self] in lock.withLock { stops += 1 } }
            }
        }

        func complete(_ answer: RuntimeFileDialogResult, at index: Int? = nil) {
            let callback = lock.withLock { index.map { pending[$0].1 } ?? pending.last?.1 }
            callback?(answer)
        }
    }

    func panel(_ name: String = "picker", suspend: Bool = true,
               loss: GpuLossLatch? = nil,
               activity: DesktopDialogActivity = DesktopDialogActivity(),
               shown: Bool = true) -> OverlayHandle<State> {
        let spec = OverlaySpec(name: name, size: Vec2(160, 60), makeState: { State() }) { _, _ in
            el().key("badge").sizeFull()
        }.suspendDuringFileDialog(suspend)
        let handle = OverlayHandle<State>(pending: ())
        handle.fileDialogs.activity = activity
        handle.connect(ConfiguredOverlay(spec: spec), to: .headless, gpuLossLatch: loss)
        if shown { handle.show() }
        _ = handle.runtime.frame(at: 0)
        return handle
    }

    func request(_ handle: OverlayHandle<State>) {
        handle.update { [weak handle] _, tx in
            tx.openFile { (state: inout State, result, _) in
                state.single = result
                state.shownWhenAnswered = handle?.isVisible
                state.callbacks += 1
            }
        }
    }

    @Test func reducerDistinguishesRequestedAndInheritedVisibility() {
        var state = OverlayDialogSuspension.idle
        typealias Event = OverlayDialogSuspension.Event
        typealias Effect = OverlayDialogSuspension.Effect
        func expect(_ event: Event, _ effect: Effect?, _ next: OverlayDialogSuspension) {
            let applied = state.step(event)
            #expect(applied == effect)
            #expect(state == next)
        }
        expect(.sync(active: true, policy: false, shown: true), nil, .idle)
        expect(.sync(active: true, policy: true, shown: false), nil, .idle)
        expect(.sync(active: true, policy: true, shown: true), .suspendHide, .suspended)
        expect(.sync(active: true, policy: true, shown: false), nil, .suspended)
        expect(.sync(active: true, policy: true, shown: true), .suspendHide, .suspended)
        expect(.sync(active: false, policy: true, shown: false), .restoreShow, .idle)
        expect(.policyChanged(active: true, policy: true, shown: true), .suspendHide, .suspended)
        expect(.policyChanged(active: true, policy: false, shown: false), .restoreShow, .idle)
        expect(.explicitShow(active: true, policy: true), nil, .suspended)
        expect(.explicitHide, nil, .idle)
        expect(.sync(active: false, policy: true, shown: false), nil, .idle)
        expect(.explicitShow(active: true, policy: false), .showNow, .idle)
        expect(.explicitShow(active: false, policy: true), .showNow, .idle)
    }

    @Test func pendingHandleOverridesTheBuilderInEitherDirection() {
        for enabled in [false, true] {
            let spec = OverlaySpec(name: "deferred", size: Vec2(120, 40), makeState: { () }) { _, _ in el() }
            let pending = OverlayHandle<Void>(pending: ())
            pending.setSuspendDuringFileDialog(enabled)
            #expect(pending.suspendsDuringFileDialog() == enabled)
            pending.connect(ConfiguredOverlay(spec: spec).suspendDuringFileDialog(!enabled), to: .headless)
            #expect(pending.suspendsDuringFileDialog() == enabled)
            pending.setSuspendDuringFileDialog(!enabled)
            #expect(pending.suspendsDuringFileDialog() != enabled)
        }
        #expect(panel().suspendsDuringFileDialog())
        #expect(!panel(suspend: false).suspendsDuringFileDialog())
    }

    @Test func allStandaloneMethodsRetainTheirResultKind() throws {
        let handle = panel(suspend: false)
        let picker = Picker()
        typealias Method = (FileDialogKind, Bool, Bool, (inout Tx) -> Void)
        let methods: [Method] = [
            (.open, false, false, { $0.openFile { (state: inout State, _, _) in state.callbacks += 1 } }),
            (.open, true, false, { $0.openFiles { (state: inout State, _, _) in state.callbacks += 1 } }),
            (.folder, false, false, { $0.openFolder { (state: inout State, _, _) in state.callbacks += 1 } }),
            (.save, false, false, { $0.saveFile { (state: inout State, _, _) in state.callbacks += 1 } }),
            (.open, false, true, { $0.pickFile { (state: inout State, _, _) in state.callbacks += 1 } }),
            (.open, true, true, { $0.pickFiles { (state: inout State, _, _) in state.callbacks += 1 } }),
            (.save, false, true, { $0.pickSaveFile { (state: inout State, _, _) in state.callbacks += 1 } }),
            (.save, false, false, { $0.saveFileWithFilter { (state: inout State, _, _) in state.callbacks += 1 } }),
        ]
        for (i, method) in methods.enumerated() {
            let t = Double(i + 1)
            handle.update { _, tx in method.3(&tx) }
            handle.serviceOverlayFileDialogs(at: t, present: picker.presenter)
            let request = try #require(picker.lastRequest)
            #expect(request.kind == method.0 && request.multiple == method.1 && request.handles == method.2)
            #expect(handle.isVisible && picker.count == i + 1)
            picker.complete(.success(.urls([URL(fileURLWithPath: "/tmp/selected.txt")])))
            handle.serviceOverlayFileDialogs(at: t + 0.02, present: picker.presenter)
            _ = handle.runtime.frame(at: t + 0.03)
            #expect(handle.runtime.state.callbacks == i + 1)
        }
        #expect(picker.cancellations == 0)
    }

    @Test func sideEffectOnlyMultiFilePickerWakesAnIdlePanel() throws {
        let handle = panel()
        let picker = Picker()
        let signal = DispatchSemaphore(value: 0)
        handle.runtime.waker.setCallback { signal.signal() }
        let changed = handle.updateIf { [weak handle] _, tx in
            tx.openFiles(.init(confirmLabel: "Attach", message: "Select files.")) { (state: inout State, _, _) in
                state.callbacks += 1
                state.shownWhenAnswered = handle?.isVisible
            }
            return false
        }
        #expect(!changed)
        #expect(signal.wait(timeout: .now()) == .success)
        handle.serviceOverlayFileDialogs(at: 1, present: picker.presenter)
        let active = try #require(picker.lastRequest)
        #expect(active.multiple && active.legacyOpenFiles)
        #expect(active.options.confirmLabel == "Attach")
        #expect(active.options.message == "Select files.")
        #expect(handle.runtime.fileDialogJSON()?["confirmLabel"] as? String == "Attach")
        #expect(handle.runtime.fileDialogJSON()?["multiple"] as? Bool == true)
        #expect(!handle.isVisible && handle.fileDialogs.suspended)
        picker.complete(.success(.urls(nil)))
        handle.serviceOverlayFileDialogs(at: 2, present: picker.presenter)
        #expect(handle.runtime.state.callbacks == 1)
        #expect(handle.runtime.state.shownWhenAnswered == true)
        #expect(!handle.runtime.hasOpenFilesDialog())
        #expect(handle.runtime.fileDialogJSON() == nil)
    }

    @Test func selfSuspensionKeepsThePickerAndRestoresBeforeDelivery() {
        let handle = panel()
        let picker = Picker()
        request(handle)
        handle.serviceOverlayFileDialogs(at: 1, present: picker.presenter)
        #expect(picker.count == 1 && !handle.isVisible && handle.fileDialogs.suspended)
        #expect(handle.runtime.fileDialogIsShowing && picker.cancellations == 0)
        let selected = URL(fileURLWithPath: "/tmp/answer")
        picker.complete(.success(.urls([selected])))
        picker.complete(.success(.urls(nil)))
        handle.serviceOverlayFileDialogs(at: 2, present: picker.presenter)
        #expect(handle.isVisible && !handle.fileDialogs.suspended)
        _ = handle.runtime.frame(at: 2.1)
        #expect(handle.runtime.state.single == .success(selected))
        #expect(handle.runtime.state.shownWhenAnswered == true && handle.runtime.state.callbacks == 1)
    }

    @Test func closeWindowWhileSuspendedCancelsExactlyOnceAndRejectsStaleReplies() {
        let handle = panel()
        let picker = Picker()
        request(handle)
        handle.serviceOverlayFileDialogs(at: 1, present: picker.presenter)
        handle.update { _, tx in tx.closeWindow() }
        #expect(!handle.isVisible && !handle.fileDialogs.suspended && !handle.fileDialogs.active)
        #expect(picker.cancellations == 1)
        #expect(handle.runtime.state.single == .success(nil))
        handle.show()
        request(handle)
        handle.serviceOverlayFileDialogs(at: 2, present: picker.presenter)
        picker.complete(.success(.urls([URL(fileURLWithPath: "/tmp/stale")])), at: 0)
        handle.serviceOverlayFileDialogs(at: 3, present: picker.presenter)
        #expect(!handle.isVisible && handle.fileDialogs.active)
        handle.close()
        #expect(handle.isClosed && picker.cancellations == 2)
        #expect(handle.runtime.state.callbacks == 2)
    }

    @Test func explicitHidePreservesAnAcceptedAnswerWaitingForASibling() {
        let activity = DesktopDialogActivity()
        let handle = panel(activity: activity)
        let sibling = DesktopDialogActivity.Ticket(activity)
        let picker = Picker()
        request(handle)
        handle.serviceOverlayFileDialogs(at: 1, present: picker.presenter)
        let selected = URL(fileURLWithPath: "/tmp/selected")
        picker.complete(.success(.urls([selected])))
        handle.serviceOverlayFileDialogs(at: 2, present: picker.presenter)
        #expect(handle.fileDialogs.suspended && handle.runtime.state.callbacks == 0)
        handle.hide()
        #expect(handle.runtime.state.single == .success(selected))
        #expect(picker.cancellations == 0)
        sibling.end()
        handle.serviceOverlayFileDialogs(at: 3, present: picker.presenter)
        #expect(!handle.isVisible && handle.runtime.state.callbacks == 1)
    }

    #if os(Linux) || os(Windows)
    @Test func showDuringFadeSuspendsStillDrawingPanelImmediately() {
        let activity = DesktopDialogActivity()
        let spec = OverlaySpec(name: "fade", size: Vec2(160, 60), makeState: { State() }) { _, _ in
            el().sizeFull()
        }.suspendDuringFileDialog(true)
        let handle = OverlayHandle<State>(pending: ())
        handle.fileDialogs.activity = activity
        handle.connect(ConfiguredOverlay(spec: spec), to: .desktop)
        defer { handle.close() }
        handle.show()
        handle.fadeOut(5, now: 1)
        #expect(handle.overlayPresence.isFading && !handle.isVisible)
        let ticket = DesktopDialogActivity.Ticket(activity)
        handle.show()
        #expect(handle.fileDialogs.suspended)
        #expect(!handle.overlayPresence.isDrawing)
        ticket.end()
        handle.serviceOverlayFileDialogs(at: 2)
        #expect(handle.isVisible && handle.overlayPresence.isShown)
    }

    @Test func suspendedPanelDefersPollsAndAnswersUntilTheLastPickerCloses() {
        let activity = DesktopDialogActivity()
        let spec = OverlaySpec(name: "busy", size: Vec2(160, 60), makeState: { State() }) { _, _ in
            el().sizeFull()
        }.suspendDuringFileDialog(true)
        let handle = OverlayHandle<State>(pending: ())
        handle.fileDialogs.activity = activity
        handle.connect(ConfiguredOverlay(spec: spec).poll { state, _, _ in
            state.polls += 1
            return false
        }, to: .desktop)
        defer { handle.close() }
        let picker = Picker()
        let other = DesktopDialogActivity.Ticket(activity)
        handle.show()
        #expect(!handle.isVisible && handle.fileDialogs.suspended)
        request(handle)
        handle.serviceOverlayFileDialogs(at: 1, present: picker.presenter)
        #expect(picker.count == 1)
        picker.complete(.success(.urls(nil)))
        handle.serviceOverlayFileDialogs(at: 2, present: picker.presenter)
        #expect(handle.serviceFramelessWake(at: 2.1, woken: true) == nil)
        #expect(!handle.isVisible && handle.runtime.state.polls == 0)
        #expect(handle.runtime.state.callbacks == 0)
        other.end()
        handle.serviceOverlayFileDialogs(at: 3, present: picker.presenter)
        _ = handle.runtime.frame(at: 3.1)
        #expect(handle.runtime.state.shownWhenAnswered == true)
        #expect(handle.runtime.state.callbacks == 1)
    }
    #endif

    @Test func terminalLossCancelsAnOwnedPickerAndItsSuspension() {
        let owner = GpuLossLatch()
        let handle = panel(loss: owner)
        let tracker = GpuDeviceTracker()
        handle.attachOverlayGpu(tracker)
        let picker = Picker()
        request(handle)
        handle.serviceOverlayFileDialogs(at: 1, present: picker.presenter)
        #expect(handle.fileDialogs.suspended && picker.count == 1)
        tracker.noteOpenGLFailure("draw frame: GL error 0x0507")
        #expect(handle.pollTerminalGpuLoss())
        #expect(!handle.isVisible && !handle.fileDialogs.suspended && !handle.fileDialogs.active)
        #expect(handle.runtime.fileDialog == nil && picker.cancellations == 1)
        #expect(handle.runtime.state.single == .success(nil))
        picker.complete(.success(.urls([URL(fileURLWithPath: "/tmp/stale")])))
        handle.serviceOverlayFileDialogs(at: 2, present: picker.presenter)
        #expect(handle.runtime.state.callbacks == 1 && !handle.isVisible)
    }

    @Test func siblingPolicyTracksTheLastActiveWindowButRespectsExplicitHide() {
        let group = DesktopDialogActivity()
        let a = DesktopDialogActivity.Ticket(group)
        let b = DesktopDialogActivity.Ticket(group)
        let handle = panel(activity: group)
        handle.serviceOverlayFileDialogs(at: 1)
        #expect(!handle.isVisible && handle.fileDialogs.suspended)
        a.end()
        handle.serviceOverlayFileDialogs(at: 2)
        #expect(!handle.isVisible)
        handle.setSuspendDuringFileDialog(false)
        handle.serviceOverlayFileDialogs(at: 3)
        #expect(handle.isVisible)
        handle.setSuspendDuringFileDialog(true)
        handle.serviceOverlayFileDialogs(at: 4)
        #expect(!handle.isVisible)
        handle.hide()
        b.end()
        handle.serviceOverlayFileDialogs(at: 5)
        #expect(!handle.isVisible && !handle.fileDialogs.suspended)
    }

    @Test func hiddenRequestsAndUnsupportedPhotosNeverOpenAPicker() {
        let picker = Picker()
        let handle = panel(shown: false)
        request(handle)
        handle.serviceOverlayFileDialogs(at: 1, present: picker.presenter)
        #expect(handle.runtime.state.single == .failure(FileDialogError(OverlayFileDialogs.hiddenReason)))
        for visible in [false, true] {
            if visible { handle.show() }
            handle.update { state, tx in
                state.photos = nil
                tx.pickPhotos { (state: inout State, result, _) in
                    if case .failure(let reason) = result { state.photos = reason }
                }
            }
            handle.serviceOverlayFileDialogs(at: 2, present: picker.presenter)
            _ = handle.runtime.frame(at: 2.1)
            #expect(handle.runtime.state.photos == .unsupported)
        }
        #expect(picker.count == 0)
    }

    @Test func headlessPickerAppearsInTheTreeAndCancelsOnClose() throws {
        let handle = OverlayHandle<State>(pending: ())
        let spec = OverlaySpec(name: "tree", size: Vec2(160, 60), makeState: { State() }) { _, _ in el() }
        handle.connect(ConfiguredOverlay(spec: spec).suspendDuringFileDialog(true), to: .headlessPool)
        let host = HeadlessOverlay(handle)
        host.prepare(selected: true, area: nil, wake: Waker {})
        host.resolve(.single(scale: 1), at: 0, scale: 1)
        request(handle)
        #expect(handle.runtime.fileDialogJSON() != nil)
        let path = URL(fileURLWithPath: "/tmp/virtual")
        try handle.runtime.resolveFileDialog(path)
        _ = handle.runtime.frame(at: 1)
        #expect(handle.runtime.state.single == .success(path))
        request(handle)
        handle.close()
        #expect(handle.runtime.state.single == .success(nil) && handle.runtime.fileDialog == nil)
    }

    @Test func windowsSlotNeverClosesAnotherWorkerOrACompletedPicker() {
        let before = Win32FileDialog.Slot()
        #expect(!before.cancel { _ in true })
        #expect(!before.begin(on: 19))
        let live = Win32FileDialog.Slot()
        #expect(live.begin(on: 42))
        var posted = [UInt32]()
        #expect(live.cancel { posted.append($0); return false })
        #expect(!live.retry { posted.append($0); return true })
        #expect(!live.retry { posted.append($0); return true })
        #expect(posted == [42, 42])
        live.finish()
        #expect(!live.retry { _ in false })
        #expect(!live.begin(on: 43))
        let done = Win32FileDialog.Slot()
        #expect(done.begin(on: 50))
        done.finish()
        #expect(!done.cancel { _ in Issue.record("closed an already completed dialog"); return false })
    }
}
