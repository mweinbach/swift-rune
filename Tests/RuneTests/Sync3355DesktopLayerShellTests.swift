import Foundation
import Testing
@testable import Rune

// Upstream anomalyco/rune 1f3a96306..dc55e616e, slice S3 layer-shell (s3-layershell):
// 83558a9fc on_demand interactivity, c4b6020e0 Fit/FitHeight rescale, ae6e40434 fractional scale,
// d4c1ed6d1 + 4044abdb7 exclusive-key stall watchdog, 72250ec39 hidden-overlay glyph-mask release.

// MARK: - 83558a9fc keyboard interactivity

@Suite("Sync3355 DesktopLayerShell interactivity (83558a9fc)")
struct Sync3355DesktopLayerShellInteractivityTests {
    typealias K = LayerShellKeyboard

    @Test func initialInteractivityHonorsHoldKeysPolicyAndProtocolVersion() {
        // `.none` never requests keyboard interactivity on any version.
        for version: UInt32 in [1, 3, 4, 5] {
            #expect(K.interactivity(policy: .none, layerVersion: version, holdKeys: false) == .none)
            #expect(K.interactivity(policy: .none, layerVersion: version, holdKeys: true) == .none)
        }
        // `.onDemand` commits on_demand on v4+ even without hold_keys; v1-3 lack the enum value.
        #expect(K.interactivity(policy: .onDemand, layerVersion: 1, holdKeys: false) == .none)
        #expect(K.interactivity(policy: .onDemand, layerVersion: 3, holdKeys: false) == .none)
        #expect(K.interactivity(policy: .onDemand, layerVersion: 4, holdKeys: false) == .onDemand)
        #expect(K.interactivity(policy: .onDemand, layerVersion: 5, holdKeys: false) == .onDemand)
        #expect(K.interactivity(policy: .onDemand, layerVersion: 1, holdKeys: true) == .none)
        #expect(K.interactivity(policy: .onDemand, layerVersion: 3, holdKeys: true) == .none)
        #expect(K.interactivity(policy: .onDemand, layerVersion: 4, holdKeys: true) == .onDemand)
        #expect(K.interactivity(policy: .onDemand, layerVersion: 5, holdKeys: true) == .onDemand)
        // `.exclusive` stays none until hold_keys; then exclusive on every version.
        for version: UInt32 in [1, 3, 4, 5] {
            #expect(K.interactivity(policy: .exclusive, layerVersion: version, holdKeys: false) == .none)
            #expect(K.interactivity(policy: .exclusive, layerVersion: version, holdKeys: true) == .exclusive)
        }
    }

    @Test func releaseKeysOnlyWhenPolicyIsRequestableOnTheBoundVersion() {
        #expect(!K.canReleaseKeys(policy: .none, layerVersion: 5))
        #expect(!K.canReleaseKeys(policy: .onDemand, layerVersion: 3))
        #expect(K.canReleaseKeys(policy: .onDemand, layerVersion: 4))
        #expect(K.canReleaseKeys(policy: .exclusive, layerVersion: 1))
    }
}

// MARK: - c4b6020e0 + ae6e40434 Wayland layer configure / content resize

@Suite("Sync3355 DesktopLayerShell content resize (c4b6020e0, ae6e40434)")
struct Sync3355DesktopLayerShellResizeTests {
    @Test func pendingConfigureResolvesZeroAxesToTarget() {
        var state = WaylandOverlayResize.ready
        #expect(state.step(.requestResize(width: 320, height: 260)) == [.commitAndHold(width: 320, height: 260)])
        #expect(state.step(.configured(width: 0, height: 0)) == [.applyConfigured(width: 320, height: 260)])
        #expect(!state.isPending)
        // Ready + configure(0, h) passes zero through (caller substitutes current size).
        #expect(state.step(.configured(width: 0, height: 90)) == [.applyConfigured(width: 0, height: 90)])
    }

    @Test func handlesZeroAxesClampingSwapchainMismatchAndIntegerNoop() {
        // 1. configure(0, 0) ("client decides") resolves to the pending target and rescales.
        var state = WaylandOverlayResize.ready
        var plan = OverlaySizing.planWaylandContentResize(state: &state, currentSize: (320, 80), next: (320, 260))
        #expect(plan.action == .hold)
        #expect(plan.commitTarget.map { [$0.0, $0.1] } == [320, 260])
        var cfg = OverlaySizing.applyWaylandConfigure(
            state: &state, configured: (0, 0), currentSize: (320, 80), runtimeViewport: (320, 80),
            liveConfigPx: (320, 80), scale: 1, maxSurfaceDim: 8192
        )
        #expect(cfg == WaylandConfiguredSize(width: 320, height: 260, needsRescale: true))

        // 2. Compositor clamps requested height (260 -> 200): rescales to the clamped size.
        plan = OverlaySizing.planWaylandContentResize(state: &state, currentSize: (320, 80), next: (320, 260))
        #expect(plan.action == .hold)
        #expect(plan.commitTarget.map { [$0.0, $0.1] } == [320, 260])
        cfg = OverlaySizing.applyWaylandConfigure(
            state: &state, configured: (320, 200), currentSize: (320, 80), runtimeViewport: (320, 80),
            liveConfigPx: (320, 80), scale: 1, maxSurfaceDim: 8192
        )
        #expect(cfg == WaylandConfiguredSize(width: 320, height: 200, needsRescale: true))

        // 3. Compositor keeps the old size while viewport and swapchain match: no redundant rescale.
        plan = OverlaySizing.planWaylandContentResize(state: &state, currentSize: (320, 80), next: (320, 260))
        #expect(plan.action == .hold)
        cfg = OverlaySizing.applyWaylandConfigure(
            state: &state, configured: (320, 80), currentSize: (320, 80), runtimeViewport: (320, 80),
            liveConfigPx: (320, 80), scale: 1, maxSurfaceDim: 8192
        )
        #expect(cfg == WaylandConfiguredSize(width: 320, height: 80, needsRescale: false))

        // 4. A stale swapchain or viewport still forces a rescale.
        let staleSwapchain = OverlaySizing.applyWaylandConfigure(
            state: &state, configured: (320, 260), currentSize: (320, 260), runtimeViewport: (320, 260),
            liveConfigPx: (320, 80), scale: 1, maxSurfaceDim: 8192
        )
        #expect(staleSwapchain?.needsRescale == true)
        let staleViewport = OverlaySizing.applyWaylandConfigure(
            state: &state, configured: (320, 260), currentSize: (320, 260), runtimeViewport: (320, 80),
            liveConfigPx: (320, 260), scale: 1, maxSurfaceDim: 8192
        )
        #expect(staleViewport?.needsRescale == true)

        // 5. HiDPI fractional height rounding to the configured integer size is a Ready no-op.
        plan = OverlaySizing.planWaylandContentResize(state: &state, currentSize: (320, 101), next: (320, 100.5))
        #expect(plan.action == .unchanged)
        #expect(plan.commitTarget == nil)
        #expect(!state.isPending)
    }

    @Test func growThenShrinkAlwaysRescalesTheSwapchainAtEveryScale() {
        for scale: Float in [1, 1.5, 2] {
            var state = WaylandOverlayResize.ready
            let start: (Float, Float) = (320, 80)
            let livePx = OverlaySizing.overlayRescaleSize(start, scale: scale, maxDim: 8192)
            let grow = OverlaySizing.planWaylandContentResize(state: &state, currentSize: start, next: (320, 260))
            #expect(grow.action == .hold)
            let target = grow.commitTarget!
            let grown = OverlaySizing.applyWaylandConfigure(
                state: &state, configured: target, currentSize: start, runtimeViewport: start,
                liveConfigPx: livePx, scale: scale, maxSurfaceDim: 8192
            )!
            #expect(grown.needsRescale)
            let grownPx = OverlaySizing.overlayRescaleSize(grown.size, scale: scale, maxDim: 8192)
            #expect(grownPx == (UInt32(Float(target.0) * scale), UInt32(Float(target.1) * scale)))

            let shrink = OverlaySizing.planWaylandContentResize(state: &state, currentSize: grown.size, next: (320, 80))
            #expect(shrink.action == .hold)
            let back = OverlaySizing.applyWaylandConfigure(
                state: &state, configured: shrink.commitTarget!, currentSize: grown.size,
                runtimeViewport: grown.size, liveConfigPx: grownPx, scale: scale, maxSurfaceDim: 8192
            )!
            #expect(back.needsRescale)
            #expect(OverlaySizing.overlayRescaleSize(back.size, scale: scale, maxDim: 8192).1 < grownPx.1)
        }
    }

    @Test func fractionalScaleConfigureMatchesExactPixelBufferSize() {
        var state = WaylandOverlayResize.ready
        func apply(_ live: (UInt32, UInt32), _ scale: LayerShellSurfaceScale, _ size: (UInt32, UInt32)) -> WaylandConfiguredSize? {
            let f = (Float(size.0), Float(size.1))
            return OverlaySizing.applyWaylandConfigure(
                state: &state, configured: size, currentSize: f, runtimeViewport: f,
                liveConfigPx: live, surfaceScale: scale, maxSurfaceDim: 8192
            )
        }
        #expect(apply((1862, 60), .fractional(180), (1241, 40)) == WaylandConfiguredSize(width: 1241, height: 40, needsRescale: false))
        #expect(apply((2482, 80), .fractional(180), (1241, 40)) == WaylandConfiguredSize(width: 1241, height: 40, needsRescale: true))
        #expect(apply((1551, 50), .fractional(150), (1241, 40)) == WaylandConfiguredSize(width: 1241, height: 40, needsRescale: false))
        #expect(apply((18, 18), .fractional(140), (15, 15)) == WaylandConfiguredSize(width: 15, height: 15, needsRescale: false))
    }

    @Test func overlayRescaleSizeClampsToOneAndMaxDim() {
        #expect(OverlaySizing.overlayRescaleSize((0, 0), scale: 2, maxDim: 8192) == (1, 1))
        #expect(OverlaySizing.overlayRescaleSize((5000, 10), scale: 2, maxDim: 8192) == (8192, 20))
        #expect(OverlaySizing.overlayRescaleSize((10, 10), scale: 1, maxDim: 0) == (1, 1))
    }
}

// MARK: - ae6e40434 fractional scale

@Suite("Sync3355 DesktopLayerShell fractional scale (ae6e40434)")
struct Sync3355DesktopLayerShellScaleTests {
    typealias S = LayerShellSurfaceScale

    @Test func fractionalBufferSizeRoundsHalfwayAwayFromZeroWithoutFloatDrift() {
        #expect(S.fractional(120).bufferSize((1241, 40), maxDim: 8192) == (1241, 40))
        #expect(S.fractional(120).asFloat == 1.0)
        #expect(S.fractional(150).bufferSize((1241, 40), maxDim: 8192) == (1551, 50))
        #expect(S.fractional(150).asFloat == 1.25)
        #expect(S.fractional(180).bufferSize((1241, 40), maxDim: 8192) == (1862, 60))
        #expect(S.fractional(180).asFloat == 1.5)
        #expect(S.fractional(210).bufferSize((1241, 40), maxDim: 8192) == (2172, 70))
        #expect(S.fractional(210).asFloat == 1.75)
        #expect(S.fractional(240).bufferSize((1241, 40), maxDim: 8192) == (2482, 80))
        #expect(S.fractional(240).asFloat == 2.0)
        #expect(S.fractional(140).bufferSize((15, 15), maxDim: 8192) == (18, 18))
        #expect(S.fractional(160).bufferSize((1000, 3), maxDim: 8192) == (1333, 4))
    }

    @Test func bufferSizeClampsSmallLargeAndNonFiniteEdgesSafely() {
        #expect(S.fractional(60).bufferSize((1, 1), maxDim: 8192) == (1, 1))
        #expect(S.fractional(1).bufferSize((1, 1), maxDim: 8192) == (1, 1))
        #expect(S.fractional(180).bufferSize((0, -10), maxDim: 8192) == (2, 2))
        #expect(S.fractional(180).bufferSize((.nan, .infinity), maxDim: 8192) == (2, 2))
        #expect(S.fractional(180).bufferSize((10_000, 40), maxDim: 8192) == (8192, 60))
        #expect(S.fractional(180).bufferSize((100, 40), maxDim: 0) == (1, 1))
        #expect(S.integer(2).bufferSize((300.3, 40), maxDim: 8192) == (602, 80))
        #expect(S.integer(3).bufferSize((5000, 40), maxDim: 8192) == (8190, 120))
        #expect(S.integer(2).bufferSize((5000, 40), maxDim: 8192) == (8192, 80))
    }

    @Test func monitorScaleMapsToFractionalOrCeilingInteger() {
        #expect(S.fromMonitor(scaleFactor: 1.0, fractionalCapable: false) == .integer(1))
        #expect(S.fromMonitor(scaleFactor: 1.25, fractionalCapable: false) == .integer(2))
        #expect(S.fromMonitor(scaleFactor: 1.5, fractionalCapable: false) == .integer(2))
        #expect(S.fromMonitor(scaleFactor: 2.0, fractionalCapable: false) == .integer(2))
        #expect(S.fromMonitor(scaleFactor: 0.0, fractionalCapable: false) == .integer(1))
        #expect(S.fromMonitor(scaleFactor: .nan, fractionalCapable: false) == .integer(1))
        #expect(S.fromMonitor(scaleFactor: 1.0, fractionalCapable: true) == .fractional(120))
        #expect(S.fromMonitor(scaleFactor: 1.25, fractionalCapable: true) == .fractional(150))
        #expect(S.fromMonitor(scaleFactor: 1.5, fractionalCapable: true) == .fractional(180))
        #expect(S.fromMonitor(scaleFactor: 1.75, fractionalCapable: true) == .fractional(210))
        #expect(S.fromMonitor(scaleFactor: 2.0, fractionalCapable: true) == .fractional(240))
        #expect(S.fromMonitor(scaleFactor: 0.0, fractionalCapable: true) == .fractional(S.fractionalDenominator))
        #expect(S.fromMonitor(scaleFactor: -1.5, fractionalCapable: true) == .fractional(S.fractionalDenominator))
    }

    @Test func surfaceScaleHelpersHandleModeCoercionAndZeroValidation() {
        #expect(S.fractional120(0) == nil)
        #expect(S.fractional120(150) == .fractional(150))
        #expect(S.fractional(180).bufferScale == 1)
        #expect(S.integer(2).bufferScale == 2)
        #expect(S.integer(0).bufferScale == 1)
        #expect(S.integer(2).coerceMode(fractional: true) == .fractional(240))
        #expect(S.fractional(150).coerceMode(fractional: false) == .integer(2))
        #expect(S.fractional(120).coerceMode(fractional: false) == .integer(1))
        #expect(S.fractional(241).coerceMode(fractional: false) == .integer(3))
    }

    @Test func fractionalStateMachineKeepsBufferScaleOneAndDeduplicatesViewport() {
        var state = LayerShellScale.State.fractionalInitial
        #expect(state.isFractional)
        #expect(LayerShellScale.step(state: &state, event: .preferredFractional(0)).isEmpty)
        #expect(Array(LayerShellScale.step(state: &state, event: .preferredFractional(180))) == [.reportScale(.fractional(180))])
        #expect(LayerShellScale.step(state: &state, event: .preferredFractional(180)).isEmpty)
        // `preferred_buffer_scale` must not override an active fractional scale.
        #expect(LayerShellScale.step(state: &state, event: .preferredInteger(2)).isEmpty)

        #expect(Array(LayerShellScale.step(state: &state, event: .apply(logicalWidth: 1241, logicalHeight: 40, scale: .fractional(180))))
            == [.setBufferScale(1), .setDestination(1241, 40)])
        #expect(Array(LayerShellScale.step(state: &state, event: .preferredFractional(150))) == [.reportScale(.fractional(150))])
        #expect(LayerShellScale.step(state: &state, event: .apply(logicalWidth: 1241, logicalHeight: 40, scale: .fractional(150))).isEmpty)
        #expect(Array(LayerShellScale.step(state: &state, event: .apply(logicalWidth: 1241, logicalHeight: 80, scale: .fractional(150))))
            == [.setDestination(1241, 80)])
        #expect(Array(LayerShellScale.step(state: &state, event: .apply(logicalWidth: 300.2, logicalHeight: 40, scale: .fractional(150))))
            == [.setDestination(301, 40)])
    }

    @Test func integerFallbackStateMachineUsesSetBufferScaleOnly() {
        var state = LayerShellScale.State.integerInitial
        #expect(!state.isFractional)
        #expect(LayerShellScale.step(state: &state, event: .preferredFractional(180)).isEmpty)
        #expect(Array(LayerShellScale.step(state: &state, event: .preferredInteger(0))) == [.reportScale(.integer(1))])
        #expect(Array(LayerShellScale.step(state: &state, event: .preferredInteger(2))) == [.reportScale(.integer(2))])
        #expect(Array(LayerShellScale.step(state: &state, event: .apply(logicalWidth: 1241, logicalHeight: 40, scale: .integer(2))))
            == [.setBufferScale(2)])
        #expect(LayerShellScale.step(state: &state, event: .apply(logicalWidth: 1241, logicalHeight: 80, scale: .integer(2))).isEmpty)
        #expect(Array(LayerShellScale.step(state: &state, event: .apply(logicalWidth: 1241, logicalHeight: 80, scale: .integer(3))))
            == [.setBufferScale(3)])
    }

    @Test func readinessKeepsAFractionalScaleSentBeforeTheFirstConfigure() {
        var state = LayerShellLifecycleState.initial
        _ = LayerShellLifecycleMachine.step(state: &state, event: .scale(.fractional(180)))
        #expect(!state.isConfigured)
        #expect(state.size == nil)
        _ = LayerShellLifecycleMachine.step(state: &state, event: .configure(width: 10, height: 20))
        _ = LayerShellLifecycleMachine.step(state: &state, event: .configure(width: 30, height: 40))
        #expect(state.takeSize().map { [$0.0, $0.1] } == [30, 40])
        #expect(state.takeSize() == nil)
        #expect(state.isConfigured)
        #expect(state.takeScale() == .fractional(180))
        // Integer literals still read as whole scales.
        let whole: LayerShellSurfaceScale = 2
        #expect(whole == .integer(2))
    }
}

// MARK: - d4c1ed6d1 + 4044abdb7 exclusive-key stall watchdog

@Suite("Sync3355 DesktopLayerShell key watchdog (d4c1ed6d1, 4044abdb7)", .serialized)
struct Sync3355DesktopLayerShellKeyWatchdogTests {
    typealias W = LayerShellKeyWatchdog

    @Test func stateMachineProbesThenReleasesThenSyncsFocusOnResume() {
        var state = W.State.disarmed
        #expect(Array(W.step(state: &state, event: .arm(turn: 3))) == [.notifyWatchdog])
        #expect(state == .monitoring(turn: 3))
        #expect(W.step(state: &state, event: .waitElapsed(turn: 4, timedOut: true)).isEmpty)
        #expect(state == .monitoring(turn: 4))
        #expect(Array(W.step(state: &state, event: .waitElapsed(turn: 4, timedOut: true))) == [.probeLoop])
        #expect(state == .probing(turn: 4))
        #expect(Array(W.step(state: &state, event: .waitElapsed(turn: 4, timedOut: true))) == [.releaseExclusive])
        #expect(state == .released)
        #expect(W.step(state: &state, event: .waitElapsed(turn: 4, timedOut: true)).isEmpty)
        #expect(state == .released)
        #expect(Array(W.step(state: &state, event: .acknowledgeRelease)) == [.syncFocusReleased])
        #expect(state == .disarmed)
        #expect(W.step(state: &state, event: .acknowledgeRelease).isEmpty)
    }

    @Test func probeTurnRecoversToMonitoring() {
        var state = W.State.probing(turn: 7)
        #expect(W.step(state: &state, event: .waitElapsed(turn: 8, timedOut: true)).isEmpty)
        #expect(state == .monitoring(turn: 8))
    }

    @Test func rearmOrDisarmClearsReleasedWithoutStaleBlur() {
        var state = W.State.released
        #expect(Array(W.step(state: &state, event: .arm(turn: 10))) == [.notifyWatchdog])
        #expect(state == .monitoring(turn: 10))
        #expect(W.step(state: &state, event: .acknowledgeRelease).isEmpty)
        state = .released
        #expect(Array(W.step(state: &state, event: .disarm)) == [.notifyWatchdog])
        #expect(state == .disarmed)
        #expect(W.step(state: &state, event: .acknowledgeRelease).isEmpty)
    }

    @Test func stopIsTerminalFromEveryState() {
        for start: W.State in [.disarmed, .monitoring(turn: 1), .probing(turn: 1), .released] {
            var state = start
            #expect(Array(W.step(state: &state, event: .stop)) == [.notifyWatchdog])
            #expect(state == .stopped)
            #expect(W.step(state: &state, event: .arm(turn: 2)).isEmpty)
            #expect(W.step(state: &state, event: .waitElapsed(turn: 2, timedOut: true)).isEmpty)
            #expect(W.step(state: &state, event: .acknowledgeRelease).isEmpty)
            #expect(state == .stopped)
        }
    }

    @Test func watchdogReleaseReconcilesKeyboardFocusWithAndWithoutCompositorLeave() {
        typealias K = LayerShellKeyboard
        // Compositor sends leave after the release: blur once, then the leave is absorbed.
        var focus = K.FocusState.unfocused
        #expect(Array(K.stepFocus(state: &focus, event: .enterOurs)) == [.focus(true)])
        #expect(Array(K.stepFocus(state: &focus, event: .released)) == [.focus(false)])
        #expect(focus == .released)
        #expect(K.stepFocus(state: &focus, event: .leaveOurs).isEmpty)
        #expect(focus == .unfocused)
        // No leave ever arrives: the release alone blurs, and a re-request refocuses.
        var noLeave = K.FocusState.unfocused
        _ = K.stepFocus(state: &noLeave, event: .enterOurs)
        #expect(Array(K.stepFocus(state: &noLeave, event: .released)) == [.focus(false)])
        #expect(Array(K.stepFocus(state: &noLeave, event: .requested)) == [.focus(true)])
        #expect(noLeave == .focused)
        // Leave arrived before the watchdog acknowledged: the release changes nothing.
        var left = K.FocusState.focused
        #expect(Array(K.stepFocus(state: &left, event: .leaveOurs)) == [.focus(false)])
        #expect(left == .unfocused)
        #expect(K.stepFocus(state: &left, event: .released).isEmpty)
    }

    final class Counter: @unchecked Sendable {
        private let lock = NSCondition()
        private var value = 0
        func bump() { lock.lock(); value += 1; lock.broadcast(); lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
        func wait(for target: Int, timeout: TimeInterval) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let deadline = Date(timeIntervalSinceNow: timeout)
            while value < target {
                if !lock.wait(until: deadline) { return value >= target }
            }
            return true
        }
    }

    static let testStall: TimeInterval = 0.08

    @Test func stalledLoopProbesThenReleasesOnceDisarmsAndFlagsResume() {
        let wakes = Counter()
        let releases = Counter()
        let watchdog = LayerShellKeyWatchdogDriver(stall: Self.testStall, wake: { wakes.bump() }, release: { releases.bump() })
        defer { watchdog.stop() }
        watchdog.armWith {}
        #expect(releases.wait(for: 1, timeout: Self.testStall * 10))
        #expect(wakes.count >= 1, "watchdog should wake idle loop before releasing")
        Thread.sleep(forTimeInterval: Self.testStall * 2)
        #expect(releases.count == 1, "must release exactly once and disarm")
        #expect(watchdog.isReleasedPending)
        #expect(watchdog.takeReleased())
        #expect(!watchdog.isReleasedPending)
        #expect(!watchdog.takeReleased())
        watchdog.armWith {}
        #expect(releases.wait(for: 2, timeout: Self.testStall * 10))
        #expect(releases.count == 2)
        #expect(watchdog.takeReleased())
    }

    @Test func healthyTurningLoopNeverReleases() {
        let wakes = Counter()
        let releases = Counter()
        let watchdog = LayerShellKeyWatchdogDriver(stall: Self.testStall, wake: { wakes.bump() }, release: { releases.bump() })
        defer { watchdog.stop() }
        watchdog.armWith {}
        // Turn every sixth of the stall by the clock, yielding while waiting (4044abdb7): a sleep
        // can overshoot where the OS coalesces timers, which is a real stall the watchdog probes.
        let start = Date()
        var last = start
        watchdog.recordTurn()
        while Date().timeIntervalSince(start) < Self.testStall * 4 {
            if Date().timeIntervalSince(last) >= Self.testStall / 6 {
                watchdog.recordTurn()
                last = Date()
            }
            Thread.sleep(forTimeInterval: 0.0005)
        }
        #expect(releases.count == 0, "actively turning loop must keep keys")
        #expect(!watchdog.takeReleased())
        #expect(wakes.count == 0, "actively turning loop should not even need probing")
    }

    @Test func idleLoopWokenByHeartbeatProbeKeepsKeys() {
        final class Slot: @unchecked Sendable {
            let lock = NSLock()
            var watchdog: LayerShellKeyWatchdogDriver?
        }
        let wakes = Counter()
        let releases = Counter()
        let slot = Slot()
        let watchdog = LayerShellKeyWatchdogDriver(
            stall: Self.testStall,
            wake: {
                wakes.bump()
                slot.lock.withLock { slot.watchdog }?.recordTurn()
            },
            release: { releases.bump() }
        )
        slot.lock.withLock { slot.watchdog = watchdog }
        watchdog.armWith {}
        Thread.sleep(forTimeInterval: Self.testStall * 4)
        #expect(wakes.count >= 1, "idle loop should be woken by heartbeat probe")
        #expect(releases.count == 0, "idle loop that turns when woken must keep keys")
        #expect(!watchdog.takeReleased())
        slot.lock.withLock { slot.watchdog = nil }
        watchdog.stop()
    }

    @Test func disarmAndStopCleanlyWithoutReleasing() {
        let releases = Counter()
        let watchdog = LayerShellKeyWatchdogDriver(stall: Self.testStall, wake: {}, release: { releases.bump() })
        watchdog.armWith {}
        watchdog.disarmWith {}
        Thread.sleep(forTimeInterval: Self.testStall * 2)
        #expect(releases.count == 0, "disarmed watchdog must never release")
        #expect(!watchdog.takeReleased())
        watchdog.armWith {}
        watchdog.stop()
        Thread.sleep(forTimeInterval: Self.testStall * 2)
        #expect(releases.count == 0, "stopped watchdog must exit without releasing")
    }

    @Test func requestKeysSerializesAfterAnInProgressRelease() {
        final class Log: @unchecked Sendable {
            let lock = NSLock()
            var events: [String] = []
            var finish = false
            var finished = false
            func push(_ e: String) { lock.withLock { events.append(e) } }
        }
        let log = Log()
        let entered = DispatchSemaphore(value: 0)
        let watchdog = LayerShellKeyWatchdogDriver(stall: 0.02, wake: {}, release: {
            log.push("release_start")
            entered.signal()
            while !log.lock.withLock({ log.finish }) {
                Thread.sleep(forTimeInterval: 0.002)
            }
            log.push("release_end")
            log.lock.withLock { log.finished = true }
        })
        defer { watchdog.stop() }
        watchdog.armWith {}
        entered.wait()
        let armed = DispatchSemaphore(value: 0)
        let sawFinished = Counter()
        Thread.detachNewThread {
            watchdog.armWith {
                if log.lock.withLock({ log.finished }) { sawFinished.bump() }
                log.push("rearm")
            }
            armed.signal()
        }
        Thread.sleep(forTimeInterval: 0.015)
        log.lock.withLock { log.finish = true }
        armed.wait()
        #expect(sawFinished.count == 1, "request_keys must not run before an in-progress release finishes")
        #expect(!watchdog.takeReleased(), "re-arming after release must clear pending blur flag")
        #expect(log.lock.withLock { log.events } == ["release_start", "release_end", "rearm"])
    }
}

// MARK: - 72250ec39 hidden-overlay glyph-mask release

@Suite("Sync3355 DesktopLayerShell hidden mask release (72250ec39)")
struct Sync3355DesktopLayerShellMaskReleaseTests {
    @Test func masksReleaseOnlyOnceTheGpuSurfaceIsGoneAndNotPrewarmed() {
        var presence = OverlayPresence.shown(occluded: false)
        #expect(!presence.gpuReleased(.now))
        _ = presence.step(.hide(fadeSeconds: 0, now: 1), release: .now)
        #expect(presence.gpuReleased(.now))
        #expect(presence.masksReleased(.now, prewarm: false))
        #expect(!presence.masksReleased(.now, prewarm: true), "prewarmed overlay keeps glyph masks")
        // Keep never releases.
        #expect(!presence.gpuReleased(.keep))
        // A deferred release only counts once its deadline fired.
        var deferred = OverlayPresence.shown(occluded: false)
        _ = deferred.step(.hide(fadeSeconds: 0, now: 1), release: .after(5))
        #expect(!deferred.gpuReleased(.after(5)))
        #expect(deferred.step(.due(now: 6), release: .after(5)) == [.releaseGpu])
        #expect(deferred.masksReleased(.after(5), prewarm: false))
        _ = deferred.step(.show, release: .after(5))
        #expect(!deferred.masksReleased(.after(5), prewarm: false))
    }
}
