import Foundation

// Display-link shell glue for `RuneIOSViewController` (`crates/rune/src/platform/ios/
// display_link.rs`, upstream ca92ffe61 + 67ce84d6d + 763a7ba7a + 7587a9ef8).
//
// Upstream's `DisplayLink` wraps a `CADisplayLink` plus the `pacing::Pacer` watchdog: on headless
// iOS simulators where `CADisplayLink` never fires, a main-queue timer falls back to chained
// 60 Hz ticks after 250 ms of silence, and yields back the moment a native callback arrives.
// The Swift host keeps its existing `CADisplayLink` in `IOSApp.swift`; this class owns only the
// watchdog timers so it is UIKit-free and runs on every platform with an injected clock.

/// Main-thread watchdog that keeps frames flowing when `CADisplayLink` stays silent.
@MainActor
public final class IOSDisplayLinkWatchdog {
    public private(set) var pacer = IOSPacer()
    #if !os(WASI)
    private var timer: Timer?
    #endif
    private let clock: () -> IOSInstant
    /// Delivers one fallback tick (the host renders a frame with no target timestamp).
    public var onFallbackTick: (() -> Void)?

    public init(clock: @escaping () -> IOSInstant = { IOSInstant.now() }) {
        self.clock = clock
    }

    /// `true` while fallback timers (not `CADisplayLink`) are pacing frames.
    public var isFallbackPacing: Bool {
        if case .fallback = pacer.state { return true }
        return false
    }

    /// The display link was unpaused.
    public func resume() { apply(pacer.step(.resume(now: clock()))) }

    /// A foreground event can precede the resume callback. A paused
    /// controller retains the intent without starting a background timer.
    public func foreground() { apply(pacer.stepPure(.foreground(now: clock()))) }

    /// The display link was paused.
    public func pause() {
        _ = pacer.step(.pause)
        cancelTimer()
    }

    /// A real `CADisplayLink` callback fired.
    public func nativeTick() {
        _ = pacer.step(.nativeTick)
        if !isWatchingOrFallback { cancelTimer() }
    }

    /// The display link was invalidated (view teardown). Terminal.
    public func invalidate() {
        _ = pacer.step(.invalidate)
        cancelTimer()
        onFallbackTick = nil
    }

    /// Delivers a fired timer token (exposed for deterministic tests).
    public func timerFired(_ attempt: AttemptToken) {
        apply(pacer.stepPure(.timerFired(attempt: attempt, now: clock())))
    }

    private var isWatchingOrFallback: Bool {
        switch pacer.state {
        case .watching, .fallback: return true
        default: return false
        }
    }

    private func cancelTimer() {
        #if !os(WASI)
        timer?.invalidate()
        timer = nil
        #endif
    }

    private func apply(_ effects: [IOSPacerEffect]) {
        for effect in effects {
            switch effect {
            case let .scheduleTimer(attempt, delay):
                cancelTimer()
                #if !os(WASI)
                let c = delay.components
                let secs = max(0, Double(c.seconds) + Double(c.attoseconds) * 1e-18)
                let next = Timer(timeInterval: secs, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.timerFired(attempt) }
                }
                timer = next
                RunLoop.main.add(next, forMode: .common)
                #endif
            case .watchdogTripped(let report):
                report.emitDiagnostic()
            case .deliverTick:
                onFallbackTick?()
            }
        }
    }
}
