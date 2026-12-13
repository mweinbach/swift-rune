import Testing
@testable import Rune

@Suite("Mac full-screen transitions and titlebar geometry")
struct MacChromeObservationTests {
    @Test func failedTransitionsAndDuplicatesDoNotLeaveObserversArmed() {
        var tracker = MacFullScreenTracking(styleMaskFullScreen: false, isPanel: false)
        #expect(tracker.takeChanged() == false)
        #expect(tracker.observe(.willEnter) == true)
        #expect(tracker.state == .entering && tracker.state.isFullScreen)
        #expect(tracker.takeChanged() == true)
        #expect(tracker.observe(.willEnter) == false)
        #expect(tracker.geometryChanged() == false)
        #expect(tracker.observe(.sync(winitFullScreen: false, styleMaskFullScreen: false)) == false)
        #expect(tracker.state == .windowed)
        #expect(tracker.takeChanged() == false)
        #expect(tracker.observe(.didEnter) == true)
        #expect(tracker.state == .fullScreen && tracker.state.isFullScreen)
        #expect(tracker.takeChanged() == true)
        #expect(tracker.takeChanged() == false)
        #expect(tracker.geometryChanged() == true)
        #expect(tracker.takeChanged() == true)
        #expect(tracker.observe(.willExit) == true)
        #expect(!tracker.state.isFullScreen)
        #expect(tracker.takeChanged() == true)
        #expect(tracker.observe(.sync(winitFullScreen: true, styleMaskFullScreen: true)) == false)
        #expect(tracker.state == .exiting)
        #expect(tracker.geometryChanged() == false)
        #expect(tracker.takeChanged() == false)
        #expect(tracker.observe(.didExit) == true)
        #expect(tracker.state == .windowed)
    }

    @Test func panelIgnoresAllSystemTransitionsAndDoubleClickActions() {
        var tracker = MacFullScreenTracking(styleMaskFullScreen: true, isPanel: true)
        for event in [MacOSFullScreenEvent.willEnter, .didEnter, .willExit, .didExit,
                      .sync(winitFullScreen: true, styleMaskFullScreen: true)] {
            #expect(tracker.observe(event) == false)
            #expect(tracker.state == .windowed)
            #expect(tracker.geometryChanged() == false)
        }
        for preference in [nil, "Minimize", "None", "Maximize"] {
            #expect(MacOSChromeLogic.doubleClickAction(setting: preference, isPanel: true) == .none)
        }
        #expect(tracker.takeChanged() == false)
    }

    @Test func detachedTitlebarVisibilityTakesPrecedenceOverTheContentRect() {
        var sample = MacOSChromeLogic.TopInsetSample(windowFrame: [100, 200, 500, 400],
            contentLayoutRect: [0, 0, 500, 340], hasDetachedTitlebarWindow: true,
            detachedTitlebarRect: nil, menuBarHeight: 25)
        func inset() -> Float {
            MacOSChromeLogic.revealedTopInset(state: .fullScreen, styleMaskFullScreen: true, sample: sample)
        }
        #expect(inset() == 0)
        sample.detachedTitlebarRect = [100, 550, 500, 25]
        #expect(inset() == 50)
        sample.detachedTitlebarRect = [600, 550, 500, 25]
        #expect(inset() == 0)
        sample.hasDetachedTitlebarWindow = false
        #expect(inset() == 60)
    }
}

#if os(macOS)
import AppKit

@Suite("AppKit cursor and chrome observer ownership")
@MainActor
struct NativeMacChromeObservationTests {
    @Test func kvoAndDragRegionScopingStayLocalInBothOrders() {
        let first = NSView(), second = NSView()
        let untouched = NSView()
        let before = first.observe(\.isHidden) { _, _ in }
        defer { before.invalidate() }
        RuneDragRegions.scopeDragRegions(on: first)
        #expect(!RuneDragRegions.isScoped(first))
        RuneDragRegions.scopeDragRegions(on: second)
        #expect(RuneDragRegions.isScoped(second))
        let after = second.observe(\.isHidden) { _, _ in }
        defer { after.invalidate() }
        #expect(RuneDragRegions.isScoped(second))
        RuneDragRegions.scopeDragRegions(on: second)
        #expect(!second.mouseDownCanMoveWindow)
        #expect(!RuneDragRegions.isScoped(untouched))
    }

    @Test func contentLayoutObservesOnlySettledFullScreenAndStopsOnDrop() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        var callbacks = 0
        var watch: FullScreenWatch? = .init(window: window, onTransition: { callbacks += 1 })
        func notify() {
            window.willChangeValue(forKey: "contentLayoutRect")
            window.didChangeValue(forKey: "contentLayoutRect")
        }
        notify()
        #expect(watch?.takeChanged() == false)
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window)
        #expect(watch?.takeChanged() == true)
        notify()
        #expect(watch?.takeChanged() == false)
        NotificationCenter.default.post(name: NSWindow.didEnterFullScreenNotification, object: window)
        #expect(watch?.takeChanged() == true)
        notify()
        #expect(watch?.takeChanged() == true)
        watch = nil
        notify()
        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window)
        #expect(callbacks == 2)
    }
}
#endif
