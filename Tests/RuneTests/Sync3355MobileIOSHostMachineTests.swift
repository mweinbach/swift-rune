// Port of upstream `crates/rune/src/platform/ios/machine_tests.rs`.
import Testing
@testable import Rune

@Suite struct Sync3355MobileIOSHostMachineTests {
    private func collect(_ state: inout IOSHostState, _ event: IOSHostEvent) -> [IOSHostEffect] {
        IOSHostMachine.step(&state, event)
    }

    @Test func attachStartsDisplayLinkAndIdleFrameStopsItForZeroCpuRest() {
        var s = IOSHostState()

        let fx = collect(&s, .windowAttached(viewport: SIMD2(393, 852), scale: 3, dark: true,
                                             safeArea: SIMD4(59, 0, 34, 0)))
        #expect(fx == [
            .attachSurface(viewport: SIMD2(393, 852), scale: 3),
            .setDark(true),
            .setAccent(.default),
            .setReduceMotion(false),
            .setIncreasedContrast(false),
            .setReducedTransparency(false),
            .setBoldText(false),
            .setButtonShapes(false),
            .setDifferentiateWithoutColor(false),
            .setInvertColors(false),
            .setTextScale(1.0),
            .setLargeContentViewerEnabled(false),
            .setSafeArea(SIMD4(59, 0, 34, 0)),
            .setKeyboardInset(0),
            .setVisible(true),
            .setActive(true),
            .startDisplayLink,
        ])
        #expect(s.link == .running)

        #expect(collect(&s, .displayLinkTick(targetTimestamp: 12.008)) == [.drawFrame(targetTimestamp: 12.008)])
        #expect(collect(&s, .displayLinkTick(targetTimestamp: nil)) == [.drawFrame(targetTimestamp: nil)])

        // While animating, display link stays running with no redundant StartDisplayLink.
        #expect(collect(&s, .frameDone(animating: true, wakeAfterSecs: nil)).isEmpty)
        #expect(s.link == .running)

        // Once settled, display link pauses immediately for 0% CPU at rest.
        #expect(collect(&s, .frameDone(animating: false, wakeAfterSecs: nil)) == [.stopDisplayLink])
        #expect(s.link == .stopped)
    }

    @Test func backgroundStopsDisplayLinkCancelsTouchesTrimsMemoryAndForegroundResumes() {
        var s = IOSHostState()
        _ = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: false,
                                        safeArea: SIMD4(47, 0, 34, 0)))
        _ = collect(&s, .touch(id: 7, rawPhase: IOSTouch.phaseBegan, x: 100, y: 200, timeSecs: 1.5))

        // Entering background MUST cancel active touches, stop CADisplayLink, notify hooks, and trim caches.
        let bg = collect(&s, .backgrounded)
        #expect(bg == [
            .touch(id: 7, phase: .cancelled, x: 0, y: 0, timeSecs: 0),
            .stopDisplayLink,
            .setActive(false),
            .setVisible(false),
            .trimMemory(all: true, memoryWarning: false),
        ])
        #expect(!s.canDraw)
        #expect(s.link == .stopped)

        // A stray display-link tick, wake, or scroll-to-top while backgrounded must never draw or start the link.
        #expect(collect(&s, .displayLinkTick(targetTimestamp: 1.516)).isEmpty)
        #expect(collect(&s, .wake).isEmpty)
        #expect(collect(&s, .scrollToTop).isEmpty)
        #expect(s.link == .stopped)

        // Returning to foreground restores visibility and starts the display link again.
        #expect(collect(&s, .foregrounded) == [.setVisible(true), .startDisplayLink])
        #expect(s.link == .running)

        // Becoming active restores focus without restarting an already running link.
        #expect(collect(&s, .becomeActive) == [.setActive(true)])
    }

    @Test func resignActiveAndBecomeActiveToggleFocusWithoutStoppingForegroundLink() {
        var s = IOSHostState()
        _ = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true, safeArea: .zero))
        #expect(s.active)

        #expect(collect(&s, .resignActive) == [.setActive(false)])
        #expect(!s.active)
        #expect(s.canDraw)
        #expect(collect(&s, .resignActive).isEmpty)

        #expect(collect(&s, .becomeActive) == [.setActive(true)])
        #expect(s.active)
        #expect(collect(&s, .becomeActive).isEmpty)
    }

    @Test func memoryWarningTrimsCachesInForegroundAndBackgroundWithoutStartingBackgroundLink() {
        var s = IOSHostState()
        _ = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true, safeArea: .zero))
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))

        #expect(collect(&s, .memoryWarning) == [.trimMemory(all: true, memoryWarning: true)])

        _ = collect(&s, .backgrounded)
        #expect(collect(&s, .memoryWarning) == [.trimMemory(all: true, memoryWarning: true)])
        #expect(s.link == .stopped)
    }

    @Test func tintReduceMotionAndDynamicTypePersistBeforeAttachAndDeduplicateAfter() {
        var s = IOSHostState()
        let purple = SystemAccent(
            lightAccent: Color(r: 0.6, g: 0.2, b: 0.9, a: 1.0),
            darkAccent: Color(r: 0.7, g: 0.3, b: 1.0, a: 1.0)
        )

        // Events arriving before WindowAttached update state without emitting premature effects.
        #expect(collect(&s, .tintChanged(purple)).isEmpty)
        #expect(collect(&s, .reduceMotionChanged(true)).isEmpty)
        #expect(collect(&s, .textScaleChanged(1.5)).isEmpty)

        let fx = collect(&s, .windowAttached(viewport: SIMD2(393, 852), scale: 3, dark: true, safeArea: .zero))
        #expect(fx.contains(.setAccent(purple)))
        #expect(fx.contains(.setReduceMotion(true)))
        #expect(fx.contains(.setTextScale(1.5)))

        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(s.link == .stopped)

        // Repeating identical values is a no-op.
        #expect(collect(&s, .tintChanged(purple)).isEmpty)
        #expect(collect(&s, .reduceMotionChanged(true)).isEmpty)
        #expect(collect(&s, .textScaleChanged(1.5)).isEmpty)

        // Changing any preference updates and wakes the display link.
        #expect(collect(&s, .reduceMotionChanged(false)) == [.setReduceMotion(false), .startDisplayLink])
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))

        #expect(collect(&s, .textScaleChanged(2.0)) == [.setTextScale(2.0), .startDisplayLink])
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))

        #expect(collect(&s, .tintChanged(.default)) == [.setAccent(.default), .startDisplayLink])
    }

    @Test func scrollToTopEmitsOnlyWhenAttachedAndForeground() {
        var s = IOSHostState()
        #expect(collect(&s, .scrollToTop).isEmpty)

        _ = collect(&s, .windowAttached(viewport: SIMD2(393, 852), scale: 3, dark: true, safeArea: .zero))
        #expect(collect(&s, .scrollToTop) == [.scrollToTop])

        _ = collect(&s, .backgrounded)
        #expect(collect(&s, .scrollToTop).isEmpty)
    }

    @Test func timedWakeUsesAttemptTokenAndIgnoresStaleTimers() throws {
        var s = IOSHostState()
        _ = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 2, dark: true, safeArea: .zero))

        let fx = collect(&s, .frameDone(animating: false, wakeAfterSecs: 0.5))
        #expect(s.link == .stopped)
        try #require(fx.count == 2)
        #expect(fx[0] == .stopDisplayLink)
        guard case let .scheduleWakeAfter(attempt1, secs) = fx[1] else {
            Issue.record("unexpected effects: \(fx)")
            return
        }
        #expect(secs == 0.5)

        // An immediate wake supersedes the timer.
        #expect(collect(&s, .wake) == [.startDisplayLink])
        #expect(collect(&s, .frameDone(animating: false, wakeAfterSecs: nil)) == [.stopDisplayLink])

        // The old timer firing later must be ignored.
        #expect(collect(&s, .wakeTimer(attempt1)).isEmpty)
        #expect(s.link == .stopped)

        // A fresh timer fires when its matching attempt arrives.
        let fx2 = collect(&s, .frameDone(animating: false, wakeAfterSecs: 0.25))
        try #require(fx2.count == 1)
        guard case let .scheduleWakeAfter(attempt2, _) = fx2[0] else {
            Issue.record("unexpected effects: \(fx2)")
            return
        }
        #expect(attempt1 != attempt2)
        #expect(collect(&s, .wakeTimer(AttemptToken(9999))).isEmpty)
        #expect(collect(&s, .wakeTimer(attempt2)) == [.startDisplayLink])
    }

    @Test func zeroBoundsOnAttachDefersSurfaceUntilLayoutSubviews() {
        var s = IOSHostState()
        var fx = collect(&s, .windowAttached(viewport: SIMD2(0, 0), scale: 3, dark: false,
                                             safeArea: SIMD4(59, 0, 34, 0)))
        #expect(fx.isEmpty, "must not attach a 0x0 Metal layer")
        #expect(s.surface == .detached)
        #expect(!s.canDraw)

        // First real layoutSubviews attaches the Metal layer with stored dark/safe-area state.
        fx = collect(&s, .layoutChanged(viewport: SIMD2(393, 852), scale: 3))
        #expect(fx == [
            .attachSurface(viewport: SIMD2(393, 852), scale: 3),
            .setDark(false),
            .setAccent(.default),
            .setReduceMotion(false),
            .setIncreasedContrast(false),
            .setReducedTransparency(false),
            .setBoldText(false),
            .setButtonShapes(false),
            .setDifferentiateWithoutColor(false),
            .setInvertColors(false),
            .setTextScale(1.0),
            .setLargeContentViewerEnabled(false),
            .setSafeArea(SIMD4(59, 0, 34, 0)),
            .setKeyboardInset(0),
            .setVisible(true),
            .setActive(true),
            .startDisplayLink,
        ])
        #expect(s.canDraw)

        // Rotation changes viewport and triggers ResizeSurface.
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))
        let rot = collect(&s, .layoutChanged(viewport: SIMD2(852, 393), scale: 3))
        #expect(rot == [
            .resizeSurface(viewport: SIMD2(852, 393), scale: 3),
            .startDisplayLink,
        ])

        // Identical layout does not emit a redundant resize or wake when settled.
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(collect(&s, .layoutChanged(viewport: SIMD2(852, 393), scale: 3)).isEmpty)
    }

    @Test func increaseContrastAndReduceTransparencyReplayOnAttachAndEachWakeTheIdleLink() {
        var state = IOSHostState()
        #expect(collect(&state, .increasedContrastChanged(true)).isEmpty)
        #expect(collect(&state, .reducedTransparencyChanged(true)).isEmpty)
        let attached = collect(&state, .windowAttached(viewport: [390, 844], scale: 3, dark: true, safeArea: .zero))
        #expect(attached.contains(.setIncreasedContrast(true)))
        #expect(attached.contains(.setReducedTransparency(true)))
        _ = collect(&state, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(collect(&state, .increasedContrastChanged(true)).isEmpty)
        #expect(collect(&state, .reducedTransparencyChanged(true)).isEmpty)
        #expect(collect(&state, .increasedContrastChanged(false)) == [.setIncreasedContrast(false), .startDisplayLink])
        _ = collect(&state, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(collect(&state, .reducedTransparencyChanged(false)) == [.setReducedTransparency(false), .startDisplayLink])
        _ = collect(&state, .backgrounded)
        #expect(collect(&state, .increasedContrastChanged(true)) == [.setIncreasedContrast(true)])
        #expect(state.link == .stopped)
    }

    @Test func displayFeaturesPublishBeforeAttachReplayAndClearAtIdle() {
        var state = IOSHostState()
        let fold = DisplayFeature.fold([390, 0, 0, 844], orientation: .vertical, state: .halfOpened)
        #expect(collect(&state, .displayFeaturesChanged([])).isEmpty)
        #expect(collect(&state, .displayFeaturesChanged([fold])) == [.setDisplayFeatures([fold])])
        #expect(state.link == .stopped)
        let attached = collect(&state, .windowAttached(viewport: [780, 844], scale: 3, dark: true, safeArea: .zero))
        #expect(attached.contains(.setDisplayFeatures([fold])))
        _ = collect(&state, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(collect(&state, .displayFeaturesChanged([fold])).isEmpty)
        #expect(collect(&state, .displayFeaturesChanged([])) == [.setDisplayFeatures([]), .startDisplayLink])
        #expect(state.displayFeatures.isEmpty)
    }

    @Test func safeAreaKeyboardAndDarkModeDeduplicateAndWakeOnChange() {
        var s = IOSHostState()
        _ = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true,
                                        safeArea: SIMD4(47, 0, 34, 0)))
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))

        // Unchanged values are no-ops.
        #expect(collect(&s, .safeAreaChanged(SIMD4(47, 0, 34, 0))).isEmpty)
        #expect(collect(&s, .keyboardInsetChanged(0)).isEmpty)
        #expect(collect(&s, .traitDarkChanged(true)).isEmpty)

        // Changing safe area updates and wakes.
        #expect(collect(&s, .safeAreaChanged(SIMD4(0, 47, 21, 47))) == [
            .setSafeArea(SIMD4(0, 47, 21, 47)),
            .startDisplayLink,
        ])
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))

        // Changing keyboard inset updates and wakes.
        #expect(collect(&s, .keyboardInsetChanged(310)) == [.setKeyboardInset(310), .startDisplayLink])
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))

        // Trait collection flip to light updates dark mode and wakes.
        #expect(collect(&s, .traitDarkChanged(false)) == [.setDark(false), .startDisplayLink])
    }

    @Test func touchForwardingSkipsStationaryAndWakesIdleLink() {
        var s = IOSHostState()
        _ = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true, safeArea: .zero))
        _ = collect(&s, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(s.link == .stopped)

        // Stationary phase is ignored and keeps the display link asleep.
        #expect(collect(&s, .touch(id: 42, rawPhase: IOSTouch.phaseStationary, x: 50, y: 60, timeSecs: 1.0)).isEmpty)
        #expect(s.link == .stopped)

        // Began -> Moved -> Ended flow.
        #expect(collect(&s, .touch(id: 42, rawPhase: IOSTouch.phaseBegan, x: 50, y: 60, timeSecs: 1.0)) == [
            .touch(id: 42, phase: .started, x: 50, y: 60, timeSecs: 1.0),
            .startDisplayLink,
        ])
        #expect(collect(&s, .touch(id: 42, rawPhase: IOSTouch.phaseMoved, x: 55, y: 80, timeSecs: 1.016)) == [
            .touch(id: 42, phase: .moved, x: 55, y: 80, timeSecs: 1.016),
        ])
        #expect(collect(&s, .touch(id: 42, rawPhase: IOSTouch.phaseEnded, x: 55, y: 80, timeSecs: 1.032)) == [
            .touch(id: 42, phase: .ended, x: 55, y: 80, timeSecs: 1.032),
        ])
    }

    @Test func windowDetachTerminateAndDestroyTearDownCleanlyAndBecomeTerminal() {
        var s = IOSHostState()
        _ = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true, safeArea: .zero))

        #expect(collect(&s, .windowDetached) == [.stopDisplayLink, .setVisible(false), .detachSurface])
        #expect(s.surface == .detached)
        #expect(!s.windowAttached)

        // Reattaching to a window attaches a fresh surface cleanly.
        let reattach = collect(&s, .windowAttached(viewport: SIMD2(390, 844), scale: 3, dark: true, safeArea: .zero))
        if case .attachSurface = reattach.first {
        } else {
            Issue.record("expected AttachSurface first, got \(reattach)")
        }

        // WillTerminate fires once; Destroy afterwards does not duplicate WillTerminate.
        #expect(collect(&s, .willTerminate) == [.willTerminate])
        #expect(collect(&s, .willTerminate).isEmpty)

        // Destroy stops link, detaches surface, emits Shutdown, and ignores all later events.
        #expect(collect(&s, .destroy) == [.stopDisplayLink, .detachSurface, .shutdown])
        #expect(s.destroyed)
        #expect(collect(&s, .wake).isEmpty)
        #expect(collect(&s, .foregrounded).isEmpty)
        #expect(collect(&s, .memoryWarning).isEmpty)
        #expect(collect(&s, .displayLinkTick(targetTimestamp: 9.0)).isEmpty)
    }
}

extension Sync3355MobileIOSHostMachineTests {
    @Test func preferencesSeedAttachmentAndOnlyChangedValuesWakeIdleViews() {
        var state = IOSHostState()
        let prefs: [(IOSHostEvent, IOSHostEffect)] = [
            (.boldTextChanged(true), .setBoldText(true)),
            (.buttonShapesChanged(true), .setButtonShapes(true)),
            (.differentiateWithoutColorChanged(true), .setDifferentiateWithoutColor(true)),
            (.invertColorsChanged(true), .setInvertColors(true)),
            (.hourCycleChanged(.h24), .setHourCycle(.h24)),
            (.largeContentViewerEnabledChanged(true), .setLargeContentViewerEnabled(true))
        ]
        for (event, _) in prefs { #expect(collect(&state, event).isEmpty) }
        let attach = collect(&state, .windowAttached(viewport: SIMD2(360, 780), scale: 3, dark: true, safeArea: .zero))
        for (event, effect) in prefs {
            #expect(attach.contains(effect))
            #expect(collect(&state, event).isEmpty)
        }
        _ = collect(&state, .frameDone(animating: false, wakeAfterSecs: nil))
        #expect(collect(&state, .hourCycleChanged(.h12)) == [.setHourCycle(.h12), .startDisplayLink])
        for kind in [ClockChangeKind.systemClockAdjusted, .significantTimeChange, .timeZoneChanged] {
            #expect(collect(&state, .clockChanged(kind)) == [.clockChanged(kind)])
        }
        _ = collect(&state, .destroy)
        for (event, _) in prefs { #expect(collect(&state, event).isEmpty) }
        #expect(collect(&state, .clockChanged(.systemClockAdjusted)).isEmpty)
    }
}
