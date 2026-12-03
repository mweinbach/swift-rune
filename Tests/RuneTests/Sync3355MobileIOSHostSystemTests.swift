import Foundation
import Testing
@testable import Rune

// Swift ports of upstream `platform/ios/{insets,touch,tint,scroll_top}_tests.rs` (ca92ffe61,
// e130c780c) plus the display-link watchdog shell (67ce84d6d).

@Suite struct Sync3355MobileIOSHostInsetsTests {
    @Test func sanitizeScaleClampsAndHandlesInvalid() {
        #expect(IOSInsets.sanitizeScale(2.0) == 2.0)
        #expect(IOSInsets.sanitizeScale(3.0) == 3.0)
        #expect(IOSInsets.sanitizeScale(0.1) == IOSInsets.minScale)
        #expect(IOSInsets.sanitizeScale(100) == IOSInsets.maxScale)
        #expect(IOSInsets.sanitizeScale(0) == 1.0)
        #expect(IOSInsets.sanitizeScale(-2) == 1.0)
        #expect(IOSInsets.sanitizeScale(.nan) == 1.0)
        #expect(IOSInsets.sanitizeScale(.infinity) == 1.0)
    }

    @Test func sanitizeViewportRejectsZeroNegativeAndNonFinite() {
        #expect(IOSInsets.sanitizeViewport(393, 852) == SIMD2(393, 852))
        #expect(IOSInsets.sanitizeViewport(0, 852) == nil)
        #expect(IOSInsets.sanitizeViewport(393, 0) == nil)
        #expect(IOSInsets.sanitizeViewport(-1, 10) == nil)
        #expect(IOSInsets.sanitizeViewport(.nan, 10) == nil)
        #expect(IOSInsets.sanitizeViewport(10, .infinity) == nil)
    }

    @Test func uiEdgeInsetsMapsTopLeftBottomRightToCssTopRightBottomLeft() {
        #expect(IOSInsets.uiEdgeInsetsToSafeArea(top: 59, left: 0, bottom: 34, right: 0) == SIMD4(59, 0, 34, 0))
        // Landscape notch on the left: UIKit left inset lands in CSS slot 3.
        #expect(IOSInsets.uiEdgeInsetsToSafeArea(top: 0, left: 59, bottom: 21, right: 47) == SIMD4(0, 47, 21, 59))
        // Negative and non-finite insets collapse to zero.
        #expect(IOSInsets.uiEdgeInsetsToSafeArea(top: -5, left: .nan, bottom: .infinity, right: 3) == SIMD4(0, 3, 0, 0))
    }

    @Test func sanitizeKeyboardInsetRejectsNegativeAndNonFinite() {
        #expect(IOSInsets.sanitizeKeyboardInset(336) == 336)
        #expect(IOSInsets.sanitizeKeyboardInset(0) == 0)
        #expect(IOSInsets.sanitizeKeyboardInset(-12) == 0)
        #expect(IOSInsets.sanitizeKeyboardInset(.nan) == 0)
        #expect(IOSInsets.sanitizeKeyboardInset(.infinity) == 0)
    }

    @Test func userInterfaceStyleMapsLightDarkAndIgnoresUnspecified() {
        #expect(IOSInsets.userInterfaceStyleToDark(IOSInsets.userInterfaceStyleLight) == false)
        #expect(IOSInsets.userInterfaceStyleToDark(IOSInsets.userInterfaceStyleDark) == true)
        #expect(IOSInsets.userInterfaceStyleToDark(IOSInsets.userInterfaceStyleUnspecified) == nil)
        #expect(IOSInsets.userInterfaceStyleToDark(7) == nil)
    }

    @Test func drawableSizePxRoundsAndClampsToAtLeastOne() {
        #expect(IOSInsets.drawableSizePx(SIMD2(393, 852), scale: 3) == (1179, 2556))
        #expect(IOSInsets.drawableSizePx(SIMD2(100.4, 50.6), scale: 1) == (100, 51))
        #expect(IOSInsets.drawableSizePx(SIMD2(0, 0), scale: 3) == (1, 1))
        #expect(IOSInsets.drawableSizePx(SIMD2(-10, 20), scale: 2) == (1, 40))
        // Invalid scale falls back to 1.
        #expect(IOSInsets.drawableSizePx(SIMD2(320, 480), scale: .nan) == (320, 480))
    }
}

@Suite struct Sync3355MobileIOSHostTouchTests {
    @Test func phaseFromRawMapsUIKitTouchPhases() {
        #expect(IOSTouch.phase(fromRaw: IOSTouch.phaseBegan) == .started)
        #expect(IOSTouch.phase(fromRaw: IOSTouch.phaseMoved) == .moved)
        #expect(IOSTouch.phase(fromRaw: IOSTouch.phaseStationary) == nil)
        #expect(IOSTouch.phase(fromRaw: IOSTouch.phaseEnded) == .ended)
        #expect(IOSTouch.phase(fromRaw: IOSTouch.phaseCancelled) == .cancelled)
        #expect(IOSTouch.phase(fromRaw: 5) == nil)
        #expect(IOSTouch.phase(fromRaw: -1) == nil)
    }

    @Test func sanitizePointAndTimestampGuardNonFiniteValues() {
        #expect(IOSTouch.sanitizePoint(120.5, 340.25) == SIMD2(120.5, 340.25))
        #expect(IOSTouch.sanitizePoint(-10, 5) == SIMD2(-10, 5))
        #expect(IOSTouch.sanitizePoint(.nan, 10) == nil)
        #expect(IOSTouch.sanitizePoint(10, .infinity) == nil)

        #expect(IOSTouch.sanitizeTimestamp(1234.5) == 1234.5)
        #expect(IOSTouch.sanitizeTimestamp(0) == 0)
        #expect(IOSTouch.sanitizeTimestamp(-1) == 0)
        #expect(IOSTouch.sanitizeTimestamp(.nan) == 0)
        #expect(IOSTouch.sanitizeTimestamp(.infinity) == 0)
    }

    @Test func touchTrackerFiltersStrayEventsAndCancelsActiveContacts() {
        var tracker = IOSTouchTracker()
        func record(_ id: UInt64, _ phase: TouchPhase) -> Bool { tracker.record(id, phase) }
        func cancelAll() -> [UInt64] { tracker.cancelAll() }

        // Stray move/end for an unknown touch are ignored.
        var r = record(1, .moved); #expect(!r)
        r = record(1, .ended); #expect(!r)
        #expect(tracker.activeCount == 0)

        // Normal start -> move -> end sequence.
        r = record(1, .started); #expect(r)
        r = record(1, .started); #expect(!r, "duplicate start ignored")
        r = record(1, .moved); #expect(r)
        #expect(tracker.activeCount == 1)
        r = record(1, .ended); #expect(r)
        r = record(1, .ended); #expect(!r, "duplicate end ignored")
        #expect(tracker.activeCount == 0)

        // Multi-touch cancelAll drains every live contact cleanly.
        r = record(10, .started); #expect(r)
        r = record(20, .started); #expect(r)
        #expect(tracker.activeCount == 2)
        var drained = cancelAll(); #expect(drained == [10, 20])
        #expect(tracker.activeCount == 0)
        drained = cancelAll(); #expect(drained.isEmpty)
    }

    @Test func touchTrackerCapsSimultaneousTouches() {
        var tracker = IOSTouchTracker()
        for id in 1...UInt64(IOSTouch.maxActiveTouches) {
            let r = tracker.record(id, .started)
            #expect(r)
        }
        let overflow = tracker.record(999, .started)
        #expect(!overflow)
        #expect(tracker.activeCount == IOSTouch.maxActiveTouches)
    }

    @Test func touchIDPreservesPointerBits() {
        #expect(IOSTouch.touchID(fromPointer: 0x1_0040_2200) == 0x1_0040_2200)
    }
}

@Suite struct Sync3355MobileIOSHostTintTests {
    @Test func convertsUIKitSRGBRGBAToLinearColorAndRejectsNonFinite() throws {
        // Apple's iOS systemBlue: #007AFF light, #0A84FF dark.
        let light = try #require(IOSTint.color(srgbRed: 0, green: 122.0 / 255.0, blue: 1, alpha: 1))
        let dark = try #require(IOSTint.color(srgbRed: 10.0 / 255.0, green: 132.0 / 255.0, blue: 1, alpha: 1))
        #expect(light.hex().lowercased().hasPrefix("#007aff"))
        #expect(dark.hex().lowercased().hasPrefix("#0a84ff"))

        // Out-of-range extended sRGB values clamp cleanly to [0, 1].
        let clamped = try #require(IOSTint.color(srgbRed: 1.25, green: -0.1, blue: 0.5, alpha: 1.5))
        #expect(clamped.r == 1)
        #expect(clamped.g == 0)
        #expect(clamped.a == 1)

        // Non-finite channels are rejected.
        #expect(IOSTint.color(srgbRed: .nan, green: 0, blue: 0, alpha: 1) == nil)
        #expect(IOSTint.color(srgbRed: 0, green: .infinity, blue: 0, alpha: 1) == nil)
        #expect(IOSTint.color(srgbRed: 0, green: 0, blue: 0, alpha: -.infinity) == nil)
    }

    @Test func convertsGrayscaleWhiteAlphaFallback() throws {
        let mid = try #require(IOSTint.color(white: 0.5, alpha: 0.8))
        #expect(mid.r == mid.g)
        #expect(mid.g == mid.b)
        #expect(abs(mid.a - 0.8) < 1e-6)
        #expect(IOSTint.color(white: .nan, alpha: 1) == nil)
    }

    @Test func combinesLightAndDarkTintVariantsIntoSystemAccent() throws {
        let light = try #require(IOSTint.color(srgbRed: 1, green: 0.2, blue: 0.4, alpha: 1))
        let dark = try #require(IOSTint.color(srgbRed: 1, green: 0.4, blue: 0.6, alpha: 1))

        let both = try #require(IOSTint.systemAccent(light: light, dark: dark))
        #expect(both.accent(dark: false) == light)
        #expect(both.accent(dark: true) == dark)
        #expect(abs(both.focus(dark: false).a - 0.5) < 1e-6)
        #expect(abs(both.focus(dark: true).a - 0.5) < 1e-6)

        let lightOnly = try #require(IOSTint.systemAccent(light: light, dark: nil))
        #expect(lightOnly.accent(dark: false) == light)
        #expect(lightOnly.accent(dark: true) == light)

        let darkOnly = try #require(IOSTint.systemAccent(light: nil, dark: dark))
        #expect(darkOnly.accent(dark: false) == dark)
        #expect(darkOnly.accent(dark: true) == dark)

        #expect(IOSTint.systemAccent(light: nil, dark: nil) == nil)
    }

    @Test @MainActor func iosTintUpdatesRuntimeAccentAcrossAppearances() throws {
        let runtime = Runtime(state: 0, viewport: Vec2(390, 844), pixelScale: 3) { _, _ in
            el().size(390, 844)
        }
        runtime.systemDark = false
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.systemAccent() == SystemAccent.default)

        let lightPurple = try #require(IOSTint.color(srgbRed: 0.686, green: 0.322, blue: 0.871, alpha: 1))
        let darkPurple = try #require(IOSTint.color(srgbRed: 0.749, green: 0.353, blue: 0.949, alpha: 1))
        let purple = try #require(IOSTint.systemAccent(light: lightPurple, dark: darkPurple))
        var host = IOSHostState()
        _ = IOSHostMachine.step(&host, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: false, safeArea: .zero))
        let effects = IOSHostMachine.step(&host, .tintChanged(purple))
        #expect(effects.contains(.setAccent(purple)))
        for case let .setAccent(accent) in effects { runtime.setSystemAccent(accent) }
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.systemAccent().accent(dark: false) == lightPurple)
        #expect(runtime.systemAccent().accent(dark: true) == darkPurple)
        #expect(runtime.systemAccent().focus(dark: true) == purple.focus(dark: true))
    }
}

@Suite @MainActor struct Sync3355MobileIOSHostScrollTopTests {
    private static func listView(_ id: String, width: Float, height: Float, rows: Int) -> El<Int> {
        var inner: El<Int> = col().w(width)
        for i in 0..<rows {
            inner = inner.child(el().key("\(id)-row-\(i)").focusable().w(width).h(40))
        }
        return col().key(id).size(width, height).scrollY().child(inner)
    }

    private static func settle(_ runtime: Runtime<Int>, from start: Double) -> Double {
        var t = start
        for _ in 0..<240 {
            t += 1.0 / 60.0
            _ = runtime.renderFrame(at: t)
            if !runtime.isAnimating { break }
        }
        return t
    }

    @Test func statusBarScrollToTopGlidesPrimaryListAndReturnsFalseAtTop() {
        let runtime = Runtime(state: 0, viewport: Vec2(390, 400), pixelScale: 3) { _, _ in
            Self.listView("feed", width: 390, height: 400, rows: 40)
        }
        runtime.setSystemReducedMotion(false)
        _ = runtime.renderFrame(at: 0)

        // Already at top: no-op returning false.
        #expect(!runtime.scrollToTop())

        runtime.update(at: 0) { _, tx in tx.scrollToInstant("feed", x: 0, y: 600) }
        _ = runtime.renderFrame(at: 0)
        #expect(abs(runtime.scrollOffset(forKey: "feed").y - 600) < 1)

        // Tap status bar -> glides smoothly back to top.
        #expect(runtime.scrollToTop())
        _ = runtime.renderFrame(at: 1.0 / 60.0)
        let mid = runtime.scrollOffset(forKey: "feed").y
        #expect(mid < 600, "expected glide toward 0, got \(mid)")

        _ = Self.settle(runtime, from: 1.0 / 60.0)
        #expect(abs(runtime.scrollOffset(forKey: "feed").y) < 0.5)
        #expect(!runtime.scrollToTop())
    }

    @Test func statusBarScrollToTopJumpsImmediatelyUnderReduceMotion() {
        let runtime = Runtime(state: 0, viewport: Vec2(390, 400), pixelScale: 3) { _, _ in
            Self.listView("feed", width: 390, height: 400, rows: 40)
        }
        runtime.setSystemReducedMotion(true)
        _ = runtime.renderFrame(at: 0)
        runtime.update(at: 0) { _, tx in tx.scrollToInstant("feed", x: 0, y: 600) }
        _ = runtime.renderFrame(at: 0)
        #expect(abs(runtime.scrollOffset(forKey: "feed").y - 600) < 1)

        #expect(runtime.scrollToTop())
        _ = runtime.renderFrame(at: 1.0 / 60.0)
        #expect(abs(runtime.scrollOffset(forKey: "feed").y) < 0.5)
    }

    @Test func statusBarScrollToTopPrefersFocusedListThenLargestPrimaryList() {
        let runtime = Runtime(state: 0, viewport: Vec2(390, 600), pixelScale: 3) { _, _ in
            row().size(390, 600)
                .child(Self.listView("side", width: 120, height: 300, rows: 30))
                .child(Self.listView("main", width: 270, height: 600, rows: 60))
        }
        runtime.setSystemReducedMotion(true)
        _ = runtime.renderFrame(at: 0)
        runtime.update(at: 0) { _, tx in
            tx.scrollToInstant("side", x: 0, y: 200)
            tx.scrollToInstant("main", x: 0, y: 500)
        }
        _ = runtime.renderFrame(at: 0)
        runtime.update(at: 0) { _, tx in tx.focus("side-row-8") }
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.scrollOffset(forKey: "side").y > 0.5)
        #expect(runtime.scrollOffset(forKey: "main").y > 0.5)

        // The focused element's list wins even though `main` is larger.
        #expect(runtime.scrollToTop())
        _ = runtime.renderFrame(at: 1.0 / 60.0)
        #expect(abs(runtime.scrollOffset(forKey: "side").y) < 0.5)
        #expect(runtime.scrollOffset(forKey: "main").y > 0.5)

        // With the focused list already at the top, the largest scrolled-down list goes next.
        #expect(runtime.scrollToTop())
        _ = runtime.renderFrame(at: 2.0 / 60.0)
        #expect(abs(runtime.scrollOffset(forKey: "main").y) < 0.5)
        #expect(!runtime.scrollToTop())
    }

    @Test func statusBarScrollToTopIgnoresHorizontalOnlyScrollers() {
        let runtime = Runtime(state: 0, viewport: Vec2(390, 200), pixelScale: 3) { _, _ in
            var strip: El<Int> = row().h(100)
            for i in 0..<20 { strip = strip.child(el().key("chip-\(i)").w(80).h(100)) }
            return col().key("chips").size(390, 100).scrollX().child(strip)
        }
        runtime.setSystemReducedMotion(true)
        _ = runtime.renderFrame(at: 0)
        runtime.update(at: 0) { _, tx in tx.scrollToInstant("chips", x: 400, y: 0) }
        _ = runtime.renderFrame(at: 0)
        #expect(runtime.scrollOffset(forKey: "chips").x > 0.5)
        #expect(!runtime.scrollToTop())
    }

    @Test func sentinelGeometryStaysArmed() {
        #expect(IOSScrollTop.sentinelHeight == 1)
        #expect(IOSScrollTop.contentHeight > IOSScrollTop.sentinelHeight)
        #expect(IOSScrollTop.armedOffsetY == 1)
        #expect(IOSScrollTop.sentinelWidth(forViewWidth: 390) == 390)
        #expect(IOSScrollTop.sentinelWidth(forViewWidth: 0) == 1)
        #expect(IOSScrollTop.sentinelWidth(forViewWidth: .nan) == 1)
    }
}

@Suite @MainActor struct Sync3355MobileIOSHostDisplayLinkTests {
    final class Clock: @unchecked Sendable { var now = IOSInstant(seconds: 100) }

    @Test func watchdogFallsBackAfterSilenceAndYieldsToNativeTicks() throws {
        let clock = Clock()
        let watchdog = IOSDisplayLinkWatchdog { clock.now }
        var ticks = 0
        watchdog.onFallbackTick = { ticks += 1 }

        watchdog.resume()
        guard case let .watching(a1, due) = watchdog.pacer.state else {
            Issue.record("expected watching, got \(watchdog.pacer.state)"); return
        }
        #expect(due == IOSInstant(seconds: 100) + IOSPacing.watchdogTimeout)

        // 250 ms of silence: fallback engages and delivers a tick.
        clock.now = due
        watchdog.timerFired(a1)
        #expect(watchdog.isFallbackPacing)
        #expect(ticks == 1)

        // A native CADisplayLink tick takes over at once; stale fallback timers are ignored.
        guard case let .fallback(a2, _) = watchdog.pacer.state else { Issue.record("expected fallback"); return }
        watchdog.nativeTick()
        #expect(watchdog.pacer.state == .nativeRunning)
        clock.now = clock.now + .milliseconds(20)
        watchdog.timerFired(a2)
        #expect(ticks == 1)

        // Pause/resume while native stays native without re-arming the watchdog.
        watchdog.pause()
        #expect(watchdog.pacer.state == .nativePaused)
        watchdog.resume()
        #expect(watchdog.pacer.state == .nativeRunning)

        watchdog.invalidate()
        #expect(watchdog.pacer.state == .invalidated)
        watchdog.resume()
        #expect(watchdog.pacer.state == .invalidated)
    }
}
