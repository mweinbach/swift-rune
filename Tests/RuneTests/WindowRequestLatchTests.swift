import Foundation
import Testing
@testable import Rune

@Suite("Host window requests and applied document state")
struct WindowRequestLatchTests {
    private func runtime() -> Runtime<Void> {
        let runtime = Runtime(state: (), viewport: Vec2(420, 560)) { _, _ in el() }
        _ = runtime.frame(at: 0)
        return runtime
    }

    @Test func hiddenRestTimersUseTheHookClockBeforeTheHostReadsItsDeadline() {
        let runtime = runtime()
        runtime.onRest = { _, tx in
            tx.wakeAfter(4)
            return false
        }
        let delivery = runtime.trimForWindowRest(.giveBackAll, at: 36)
        #expect(runtime.pollWakeDeadline() == nil)
        var observed: Double?
        delivery.flush(shell: {}, publish: {}, ended: { false }, frameRequested: { false },
                       schedule: { observed = runtime.windowWakeDeadline(covered: true) })
        #expect(observed == 40)
    }

    @Test func fitRequestsFollowExternalResizesAndHoldExactlyOneFrame() {
        var fit = FitWindowState()
        let same = fit.ask(height: 300, current: 300)
        let first = fit.ask(height: 420, current: 300)
        let repeated = fit.ask(height: 420, current: 300)
        #expect(!same && first && !repeated)
        let rounded = fit.resized(to: 420.3, current: 300)
        let external = fit.resized(to: 500, current: 420)
        let afterResize = fit.ask(height: 420, current: 500)
        #expect(!rounded && external && afterResize)

        fit.hold = .asked
        let holds = fit.frameHolds()
        let taken = fit.takeHeld()
        let twice = fit.takeHeld()
        #expect(holds && taken && !twice)
        fit.hold = .asked
        let unconsumed = fit.frameHolds()
        let following = fit.frameHolds()
        let expired = fit.takeHeld()
        #expect(unconsumed && !following && !expired)
    }

    @Test func mergingKeepsLastWindowRequestIncludingExplicitClears() {
        var base = Tx()
        base.setWindowBackdrop(.mica)
        base.setWindowTransparent(true)
        base.setColorScheme(.light)
        base.setResizeAnchor(.bottomRight)
        base.setWindowSizeLimits(min: (250, 500))
        base.setWindowAspectRatio((4, 3))
        base.setDocumentEdited(true)
        base.setRepresentedFile(URL(fileURLWithPath: "/tmp/one.md", isDirectory: false))

        var next = Tx()
        next.setWindowBackdrop(.micaAlt)
        next.setWindowTransparent(false)
        next.setColorScheme(.dark)
        next.setResizeAnchor(.topRight)
        next.setWindowSizeLimits(min: (500, 600), max: (300, 800))
        next.setWindowAspectRatio(nil)
        next.setDocumentEdited(false)
        next.setRepresentedFile(nil)
        base.merge(next)
        base.merge(Tx())

        #expect(base.windowBackdropRequest == .micaAlt)
        #expect(base.runtimeActions["windowTransparent"] as? Bool == false)
        #expect(base.colorSchemeRequest == .dark)
        #expect(base.resizeAnchorRequest == .topRight)
        #expect(base.windowSizeLimitsRequest?.min?.0 == 300)
        #expect(base.windowSizeLimitsRequest?.min?.1 == 600)
        #expect(base.windowSizeLimitsRequest?.max?.0 == 300)
        #expect(base.windowSizeLimitsRequest?.max?.1 == 800)
        guard case .some(.none) = base.windowAspectRatioRequest else {
            Issue.record("An explicit aspect-ratio clear must survive merging.")
            return
        }
        #expect(base.documentEditedRequest == false)
        #expect(base.representedFileRequest == .some(nil))
    }

    @Test func aNoChangeTransactionStillDeliversNormalizedRequests() throws {
        let runtime = runtime()
        let changed = runtime.updateIf { _, tx in
            tx.setColorScheme(.light)
            tx.setColorScheme(.dark)
            tx.setResizeAnchor(.center)
            tx.setResizeAnchor(.bottomRight)
            tx.setWindowSizeLimits(min: (300, 300), max: (800, 900))
            tx.setWindowSizeLimits(min: (-90, 240), max: (.nan, 300))
            tx.setWindowAspectRatio((9, 19.5))
            return false
        }
        #expect(!changed && !runtime.isStale)
        #expect(runtime.takeColorScheme() == .dark)
        #expect(runtime.takeColorScheme() == nil)
        #expect(runtime.takeResizeAnchor() == .bottomRight)
        #expect(runtime.takeResizeAnchor() == nil)
        let limits = try #require(runtime.takeWindowSizeLimits())
        #expect(limits.min?.0 == 0 && limits.min?.1 == 240)
        #expect(limits.max == nil)
        #expect(runtime.takeWindowSizeLimits() == nil)
        let ratio = try #require(runtime.takeWindowAspectRatio())
        #expect(ratio?.0 == 9 && ratio?.1 == 19.5)
        #expect(runtime.takeWindowAspectRatio() == nil)

        let invalid: [(Float, Float)?] = [nil, (0, 1), (1, -2), (.nan, 1), (1, .infinity)]
        for value in invalid {
            _ = runtime.updateIf { _, tx in
                tx.setWindowAspectRatio(value)
                return false
            }
            guard case .some(.none) = runtime.takeWindowAspectRatio() else {
                Issue.record("An invalid ratio should explicitly clear the lock.")
                continue
            }
            #expect(runtime.takeWindowAspectRatio() == nil)
            #expect(!runtime.isStale)
        }
    }

    @Test func documentStateIsDeduplicatedAndAvailableForNativeRecreation() {
        let runtime = runtime()
        let one = URL(fileURLWithPath: "/tmp/one.md", isDirectory: false)
        let two = URL(fileURLWithPath: "/tmp/two.md", isDirectory: false)
        #expect(runtime.sync2921.representedFile.current == nil)
        #expect(runtime.sync2921.documentEdited.current == nil)
        runtime.sync2921.representedFile.seed(one)
        runtime.sync2921.documentEdited.seed(false)
        func set(_ file: URL?, _ edited: Bool) {
            let changed = runtime.updateIf { _, tx in
                tx.setRepresentedFile(file)
                tx.setDocumentEdited(edited)
                return false
            }
            #expect(!changed && !runtime.isStale)
        }
        set(one, false)
        #expect(runtime.takeRepresentedFile() == nil && runtime.takeDocumentEdited() == nil)

        set(two, true)
        #expect(runtime.sync2921.representedFile.current == .some(two))
        #expect(runtime.sync2921.documentEdited.current == true)
        #expect(runtime.takeRepresentedFile() == .some(two))
        #expect(runtime.takeDocumentEdited() == true)
        #expect(runtime.sync2921.representedFile.current == .some(two))
        #expect(runtime.sync2921.documentEdited.current == true)
        set(two, true)
        #expect(runtime.takeRepresentedFile() == nil && runtime.takeDocumentEdited() == nil)

        set(one, false)
        set(two, true)
        #expect(runtime.takeRepresentedFile() == nil && runtime.takeDocumentEdited() == nil)
        set(nil, false)
        #expect(runtime.takeRepresentedFile() == .some(nil))
        #expect(runtime.takeDocumentEdited() == false)
        set(one, true)
        set(nil, false)
        #expect(runtime.takeRepresentedFile() == nil && runtime.takeDocumentEdited() == nil)
        #expect(runtime.sync2921.representedFile.current == .some(nil))

        set(one, true)
        runtime.sync2921.representedFile.seed(two)
        runtime.sync2921.documentEdited.seed(false)
        runtime.sync2921.representedFile.markApplied()
        runtime.sync2921.documentEdited.markApplied()
        #expect(runtime.takeRepresentedFile() == nil && runtime.takeDocumentEdited() == nil)
        #expect(runtime.sync2921.representedFile.current == .some(one))
        #expect(runtime.sync2921.documentEdited.current == true)
    }
}
