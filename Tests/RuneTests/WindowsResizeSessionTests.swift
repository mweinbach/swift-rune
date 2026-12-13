import Foundation
import Testing
@testable import Rune

@Suite("Windows synchronized resize handoff")
struct WindowsResizeSessionTests {
    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [Diagnostic] = []
        func append(_ event: Diagnostic) { lock.withLock { events.append(event) } }
        var values: [Diagnostic] { lock.withLock { events } }
    }

    @Test func rejectedSizesReportUntilARealReconfigureRearmsTheDiagnostic() {
        let key = UUID().uuidString
        let reports = Reports()
        let tap = tapDiagnostics { event in
            if event.window == key, event.code == .surfaceConfigureFailed { reports.append(event) }
        }
        defer { tap.cancel() }
        let session = Device().start()
        let status = WindowsSurfaceConfiguration()
        let failure = Int32(bitPattern: 0x887a0001)
        status.observe(failure, window: key, resize: session)
        status.observe(1, window: key, resize: session)
        status.observe(failure, window: key, resize: session)
        #expect(reports.values.count == 1)
        #expect(reports.values.first?.message.contains("fallback drag") == true)
        status.observe(0, window: key, resize: session)
        status.observe(failure, window: key, resize: session)
        #expect(reports.values.count == 2)
        session.presented(width: 320, height: 200)
        #expect(session.exit(now: 1))
        status.observe(failure, window: key, resize: session)
        #expect(reports.values.last?.message.contains("post-drag size: HRESULT 0x887a0001") == true)
        #expect(reports.values.last?.severity == .error)
    }

    private final class Device {
        typealias Command = WindowsResizeSession.Command
        var fail: Command?
        var failTimer = false
        var frame: UInt64? = 20
        var commands: [Command] = []
        var timers: [Int32] = []

        func controller() -> WindowsResizeSession {
            WindowsResizeSession(perform: { command in
                self.commands.append(command)
                return self.fail != command
            }, compositionFrame: { self.frame }, schedule: { millis in
                self.timers.append(millis)
                return millis == -1 || !self.failTimer
            })
        }

        func modal(_ session: WindowsResizeSession? = nil) -> WindowsModalFrames {
            WindowsModalFrames(resize: session) { millis in
                self.timers.append(millis)
                return millis < 0 || !self.failTimer
            }
        }

        func start(sizing: Bool = true) -> WindowsResizeSession {
            let driver = controller()
            driver.enter(sizing: sizing, configured: (320, 200), client: (320, 200), drawable: true)
            return driver
        }
    }

    @Test func detachesBeforeTheFirstSizeChangeAndRestoresOnTheExitFrame() {
        let d = Device()
        let session = d.start()
        let modal = d.modal(session)
        #expect(modal.enter(now: 0, drawable: true, pending: false))
        session.enter(sizing: true, configured: (320, 200), client: (320, 200), drawable: true)
        #expect(d.commands == [.eligible, .begin])
        #expect(session.needsSurface && session.copyFrame)
        session.presented(width: 320, height: 200)
        #expect(modal.frame(now: 0, drawable: true, motion: false, delay: 500))
        #expect(session.state.isPriming && d.timers == [8])
        d.frame = 21
        #expect(modal.tick(now: 0.008, drawable: true, pending: false))
        session.presented(width: 320, height: 200)
        d.frame = 22
        #expect(!modal.tick(now: 0.016, drawable: true, pending: false))
        #expect(d.commands.last == .detach && d.timers.last == 484)
        #expect(session.state == .dragging(width: 320, height: 200, dcomp: .detached))
        session.resize(width: 302, height: 205)
        session.presented(width: 302, height: 205)
        #expect(session.state == .dragging(width: 302, height: 205, dcomp: .detached))
        #expect(modal.exit(now: 1.0) == -1 && d.timers.last == -1)
        #expect(session.exit(now: 1.0))
        #expect(session.state.isLeaving && !session.copyFrame && d.commands.last == .exit && d.timers.last == 500)
        session.presented(width: 302, height: 205)
        #expect(session.state == .idle && !session.needsSurface)
        #expect(Array(d.commands.suffix(2)) == [.attach, .release])
        #expect(d.timers.last == -1)
        #expect(!session.timeout(now: 1.5))
    }

    @Test func moveIsLazyAndRapidResizeReplacesTheWatchdog() {
        let d = Device()
        let session = d.start(sizing: false)
        #expect(session.state == .entering && !session.needsSurface)
        #expect(d.commands == [.eligible])
        #expect(!session.exit(now: 0))
        session.enter(sizing: true, configured: (312, 200), client: (310, 200), drawable: true)
        #expect(!session.needsSurface)
        session.resize(width: 310, height: 200)
        session.resize(width: 300, height: 200)
        #expect(d.commands.filter { $0 == .begin }.count == 1)
        session.presented(width: 300, height: 200)
        #expect(session.state == .dragging(width: 300, height: 200, dcomp: .priming(presentedAt: 20)))
        session.exit(now: 1)
        session.enter(sizing: true, configured: (300, 200), client: (300, 200), drawable: true)
        #expect(Array(d.commands.suffix(3)) == [.attach, .release, .begin])
        #expect(!session.timeout(now: 1.5))
        #expect(session.needsSurface && session.state == .entering)
        session.presented(width: 300, height: 200)
        session.exit(now: 2)
        #expect(!session.timeout(now: 2.25))
        #expect(d.timers.last == 250)
        #expect(session.timeout(now: 2.5))
        #expect(session.state == .idle)
        #expect(d.commands.filter { $0 == .release }.count == 2)
    }

    @Test func rejectedRequestsAndMissingPresentationFeedbackFallBack() {
        let d = Device()
        d.fail = .eligible
        let unsupported = d.start()
        #expect(unsupported.state == .idle && !unsupported.needsSurface)
        #expect(d.commands == [.eligible])
        d.fail = .begin
        let failed = d.start()
        #expect(failed.state == .idle && !failed.needsSurface)
        #expect(Array(d.commands.suffix(3)) == [.begin, .attach, .release])
        d.fail = nil
        d.frame = nil
        let noTiming = d.start()
        noTiming.presented(width: 320, height: 200)
        #expect(noTiming.state == .idle && !noTiming.needsSurface)
        d.frame = 100
        let disappearing = d.start()
        disappearing.presented(width: 320, height: 200)
        d.frame = nil
        #expect(disappearing.prime(needsFrame: false))
        #expect(disappearing.state == .idle && !disappearing.needsSurface)
    }

    @Test func tearingDownMidGestureAndFailingTimersReleaseOnce() {
        for event: Win32ResizeSync.Event in [.hide, .destroy, .deviceLost, .handover] {
            let d = Device()
            let session = d.start()
            session.presented(width: 320, height: 200)
            session.cancel(event)
            session.cancel(.destroy)
            #expect(!session.needsSurface && session.state == .idle)
            #expect(d.commands.filter { $0 == .release }.count == 1)
            #expect(d.commands.contains(.attach) == (event != .destroy))
        }
        let d = Device()
        let session = d.start()
        let modal = d.modal(session)
        #expect(modal.enter(now: 0, drawable: true, pending: false))
        d.failTimer = true
        session.presented(width: 320, height: 200)
        #expect(!modal.frame(now: 0, drawable: true, motion: false, delay: nil))
        #expect(session.state == .idle && d.commands.last == .release)
        d.failTimer = false
        let next = d.start()
        next.presented(width: 320, height: 200)
        d.failTimer = true
        next.exit(now: 1)
        #expect(next.state == .idle && d.commands.last == .release)
    }

    @Test func idleMoveAndSteppedWaitReturnToTheOrdinaryQueue() {
        let d = Device()
        let modal = d.modal()
        #expect(!modal.frame(now: 0, drawable: true, motion: false, delay: 1_000))
        #expect(d.timers.isEmpty)
        #expect(modal.enter(now: 0.25, drawable: true, pending: false))
        #expect(d.timers == [750])
        #expect(modal.frame(now: 0.5, drawable: true, motion: false, delay: 500))
        #expect(d.timers == [750]) // Unchanged deadline does not reset the timer.
        #expect(modal.exit(now: 0.75) == 250)
        #expect(d.timers == [750, -1])
        #expect(!modal.tick(now: 1, drawable: true, pending: false))
        #expect(!modal.frame(now: 1, drawable: true, motion: false, delay: nil))
        d.timers.removeAll()
        #expect(modal.enter(now: 2, drawable: true, pending: false))
        #expect(modal.exit(now: 10) == 0 && d.timers.isEmpty)
    }

    @Test func continuousAnimationIsDemandDrivenEvenWithoutResizeSync() {
        let d = Device()
        let modal = d.modal()
        #expect(modal.enter(now: 0, drawable: true, pending: true))
        for i in 1...10 {
            let now = Double(i) * 0.008
            #expect(modal.tick(now: now, drawable: true, pending: false))
            #expect(modal.frame(now: now, drawable: true, motion: true, delay: nil))
        }
        #expect(d.timers == [8])
        #expect(modal.exit(now: 1) == -1 && d.timers == [8, -1])
        #expect(modal.enter(now: 2, drawable: true, pending: false))
        #expect(!modal.tick(now: 2.1, drawable: false, pending: true))
        #expect(modal.exit(now: 2.2) == 0 && d.timers == [8, -1, 8, -1])
        #expect(modal.enter(now: 3, drawable: true, pending: true))
        modal.destroy()
        modal.destroy()
        #expect(d.timers == [8, -1, 8, -1, 8, -1])
        #expect(!modal.tick(now: 3.1, drawable: true, pending: true))
    }
}
