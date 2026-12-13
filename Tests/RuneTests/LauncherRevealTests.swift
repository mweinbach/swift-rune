import Testing
@testable import Rune

@MainActor
@Suite("Prepared launcher reveals")
struct LauncherRevealTests {
    private let small = LauncherReveal.DrawSize(160, 80)
    private let large = LauncherReveal.DrawSize(320, 140)

    @Test func hiddenResizeRejectsCompletedWorkUntilTheNewPixelsAreReady() throws {
        var events: [String] = []
        var deadline: Double?
        let driver = LauncherReveal(redraw: { events.append("draw") }, report: { _ in events.append("error") },
                                    schedule: { deadline = $0 })
        driver.prepare(at: 10)
        #expect(deadline == 10)
        driver.reveal(visible: false, stale: true, size: small, at: 10) { events.append("order") }
        #expect(driver.waitsForGPU)
        driver.due(at: 10)
        #expect(events == ["draw"])
        let retry = try #require(deadline)
        #expect(abs(retry - 10.016) < 0.000001)
        driver.due(at: 10.010)
        driver.submitted(size: small, expected: large, stale: false) { events.append("too soon") }
        #expect(driver.waitsForGPU && driver.first.revealing)
        #expect(driver.first.deadline?.1 == 12)
        #expect(events == ["draw"])
        driver.due(at: retry)
        driver.submitted(size: large, expected: large, stale: false) { events.append("ready") }
        #expect(events == ["draw", "draw", "ready", "order"])
        #expect(!driver.preparing && !driver.waitsForGPU)
        #expect(driver.preparedSize == large)
        #expect(deadline == nil)
        driver.hide()
        driver.reveal(visible: false, stale: false, size: large, at: 60) { events.append("cached") }
        #expect(events.last == "cached")
        #expect(deadline == nil)
    }

    @Test func hideAndReplacementCancelEarlierOrdersWithoutRenewingTimeout() {
        var orders: [String] = []
        var draws = 0
        let driver = LauncherReveal(redraw: { draws += 1 }, report: { _ in }, schedule: { _ in })
        driver.prepare(at: 0)
        driver.reveal(visible: false, stale: false, size: small, at: 0) { orders.append("cancelled") }
        driver.hide()
        driver.submitted(size: small, expected: small, stale: false) {}
        #expect(orders.isEmpty)
        driver.reveal(visible: false, stale: false, size: large, at: 3) { orders.append("old") }
        #expect(driver.preparing)
        driver.reveal(visible: false, stale: true, size: large, at: 4.95) { orders.append("new") }
        #expect(driver.first.deadline?.1 == 5)
        driver.submitted(size: large, expected: large, stale: true) { orders.append("stale") }
        #expect(orders.isEmpty)
        driver.due(at: 5)
        #expect(orders == ["new"])
        #expect(draws == 1)
        driver.due(at: 6)
        #expect(orders == ["new"] && draws == 1)
    }

    @Test func coldTimeoutReportsFailureWithoutShowingAndLateSuccessClearsIt() {
        var events: [String] = []
        let driver = LauncherReveal(redraw: {}, report: { events.append($0 ?? "cleared") }, schedule: { _ in })
        driver.reveal(visible: false, stale: false, size: small, at: 1.5) { events.append("shown") }
        driver.due(at: 3.5)
        #expect(events == [LauncherReveal.timeout])
        #expect(driver.first.revealing && driver.waitsForGPU)
        driver.submitted(size: small, expected: small, stale: false) { events.append("ready") }
        #expect(events == [LauncherReveal.timeout, "cleared", "ready", "shown"])
    }

    @Test func visibleLauncherDoesNotHideWhileItsNextFrameIsOutstanding() {
        var events: [String] = []
        let driver = LauncherReveal(redraw: { events.append("draw") }, report: { _ in }, schedule: { _ in })
        driver.submitted(size: small, expected: small, stale: false) {}
        driver.reveal(visible: true, stale: true, size: large, at: 5) { events.append("focus") }
        #expect(events == ["focus", "draw"])
        #expect(!driver.first.revealing && !driver.preparing)
        driver.reveal(visible: false, stale: true, size: small, at: 6) { events.append("cancelled") }
        driver.hide()
        driver.due(at: 8)
        #expect(events == ["focus", "draw"])
    }

    @Test func hiddenResizeInvalidatesOnlyTheOldPixelExtent() {
        let driver = LauncherReveal(redraw: {}, report: { _ in }, schedule: { _ in })
        driver.submitted(size: large, expected: large, stale: false) {}
        driver.resized(to: large)
        #expect(!driver.waitsForGPU)
        driver.resized(to: small)
        #expect(driver.waitsForGPU)
        #expect(driver.preparedSize == nil)
        #expect(driver.first.notified)
    }
}
