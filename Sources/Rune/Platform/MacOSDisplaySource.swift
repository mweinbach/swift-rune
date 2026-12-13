// crates/rune/src/platform/display_link/{backend,callback,timing}.rs and promotion.rs

/// A display callback records the most recent pulse at its source. Only its
/// place in this turn's delivery order needs to be kept here (window/handler.rs).
struct PendingDisplayTicks<Slot: Equatable> {
    private var slots: [Slot] = []

    mutating func push(_ slot: Slot) {
        if !slots.contains(slot) { slots.append(slot) }
    }

    mutating func take() -> [Slot] {
        let result = slots
        slots = []
        return result
    }

    mutating func clear() { slots.removeAll(keepingCapacity: true) }
}

#if os(macOS) && canImport(AppKit)
import AppKit
import CoreFoundation
import CoreVideo
import Foundation
import QuartzCore

/// CADisplayLink retains its target. Keep the driver and its host out of
/// that relationship so dropping the host can tear down the display source.
@MainActor private final class MacOSLinkTarget: NSObject {
    weak var source: MacOSDisplaySource?
    @objc func frame(_ link: CADisplayLink) { source?.receive(link) }
}

/// Same-turn input and window wakes can join the current display tick before
/// the main loop sleeps. The target only holds a weak reference to its source.
@MainActor private final class MacOSDisplayTurn {
    static let shared = MacOSDisplayTurn()
    private var pending = PendingDisplayTicks<MacOSLinkTarget>()
    private var observer: CFRunLoopObserver?
    private var termination: NSObjectProtocol?

    private init() {
        observer = CFRunLoopObserverCreateWithHandler(
            nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0
        ) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.deliver() }
        }
        if let observer {
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        termination = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.pending.clear() }
        }
    }

    func enqueue(_ target: MacOSLinkTarget) {
        pending.push(target)
        if observer == nil { deliver() }
    }

    private func deliver() {
        let targets = pending.take()
        for target in targets { target.source?.deliverPendingTick() }
    }

    isolated deinit {
        if let observer { CFRunLoopObserverInvalidate(observer) }
        if let termination { NotificationCenter.default.removeObserver(termination) }
    }
}

private extension DisplayRefreshRange {
    var native: CAFrameRateRange {
        CAFrameRateRange(minimum: minimum, maximum: maximum, preferred: preferred)
    }
}

/// A CVDisplayLink emits on a background thread. Never wait on the main
/// queue in this callback. Stop and release can themselves run on that queue.
private final class CVLinkCallbacks: @unchecked Sendable {
    let pulses = DisplayLinkCallbackSeqlock()
    let frequency = CVGetHostClockFrequency()
    private let lock = NSLock()
    private var period = DisplayLinkClock.initialPeriodNS
    private let wake: @Sendable () -> Void

    init(wake: @escaping @Sendable () -> Void) {
        self.wake = wake
    }

    var periodNS: UInt64 {
        get { lock.withLock { period } }
        set { lock.withLock { period = newValue } }
    }

    func receive(_ timestamp: CVTimeStamp) {
        guard !pulses.isStopped else { return }
        if let ns = DisplayLinkClock.cvPeriodNS(value: timestamp.videoRefreshPeriod,
                                                scale: timestamp.videoTimeScale) {
            periodNS = ns
        }
        let now = CVGetCurrentHostTime()
        let target: UInt64
        if timestamp.flags.contains(.hostTimeValid) {
            target = timestamp.hostTime
        } else {
            let delta = (Double(periodNS) * 1e-9 * frequency).rounded(.towardZero)
            target = now &+ (UInt64(exactly: delta) ?? 0)
        }
        if pulses.onTick(target: target, firedAt: now) { wake() }
    }
}

/// One NSView display link supplies both the frame opportunity and its
/// ProMotion vote. The CV fallback is for hosts that cannot supply it.
@MainActor final class MacOSDisplaySource {
    struct Failure: Error {
        let status: Int32
    }

    private static let linkSelector = NSSelectorFromString("displayLinkWithTarget:selector:")
    private static let rangeSelector = NSSelectorFromString("setPreferredFrameRateRange:")
    private(set) weak var view: NSView?
    private weak var window: NSWindow?
    private var callback: ((MacOSDisplaySource, Double, Double, Double) -> Void)?
    private let target = MacOSLinkTarget()
    private var caLink: CADisplayLink?
    private var ca = DisplayLinkCAState(supportsRange: true)
    private let caPulses = DisplayLinkMediaPulses()
    private var coasting = false
    private var lastReceipt: (target: Double, consumed: DisplayLinkCallbackSeqlock.Consumption)?
    var isCA: Bool { caLink != nil }

    func takeReceipt(for tick: Double?) -> DisplayLinkCallbackSeqlock.Consumption? {
        defer { lastReceipt = nil }
        guard let tick, let receipt = lastReceipt, tick == receipt.target else { return nil }
        return receipt.consumed
    }

    func unconsume(_ receipt: DisplayLinkCallbackSeqlock.Consumption) {
        if let legacyCallback { legacyCallback.pulses.unconsume(receipt) }
        else { caPulses.unconsume(receipt) }
    }

    /// Pause without destroying the link or dropping a returned future target.
    func pauseCA() {
        guard let caLink else { return }
        coasting = true
        lastReceipt = nil
        caPulses.pauseStopped()
        if ca.setPaused(true) { caLink.isPaused = true }
    }

    private var legacy: CVDisplayLink?
    private var legacyCallback: CVLinkCallbacks?
    private var legacyDisplay: CGDirectDisplayID?
    private var vote = DisplayPromotion.uninitialized
    private var voteLink: CADisplayLink?
    private let quietTarget = MacOSLinkTarget()

    init(view: NSView, window: NSWindow,
         callback: @escaping (MacOSDisplaySource, Double, Double, Double) -> Void) throws(Failure) {
        self.view = view
        self.window = window
        self.callback = callback
        if view.responds(to: Self.linkSelector) {
            let link = view.displayLink(target: target, selector: #selector(MacOSLinkTarget.frame(_:)))
            link.isPaused = true
            caLink = link
            ca = DisplayLinkCAState(supportsRange: link.responds(to: Self.rangeSelector))
            link.add(to: .main, forMode: .common)
        } else {
            var created: CVDisplayLink?
            let status = CVDisplayLinkCreateWithActiveCGDisplays(&created)
            guard status == kCVReturnSuccess, let created else {
                throw Failure(status: status == kCVReturnSuccess ? -1 : status)
            }
            let bridge = CVLinkCallbacks { [weak self] in
                DispatchQueue.main.async { [weak self] in self?.receiveLegacy() }
            }
            let attached = CVDisplayLinkSetOutputHandler(created) { _, _, output, _, _ in
                bridge.receive(output.pointee)
                return kCVReturnSuccess
            }
            guard attached == kCVReturnSuccess else { throw Failure(status: attached) }
            legacyCallback = bridge
            legacy = created
        }
        target.source = self
    }

    isolated deinit { invalidate() }

    func matches(_ next: NSView) -> Bool {
        window != nil && next === view && next.window === window
    }

    func start() throws(Failure) {
        if let caLink {
            caPulses.armActive()
            if ca.setPaused(false) { caLink.isPaused = false }
        } else if let legacy {
            legacyCallback?.pulses.armActive()
            let status = CVDisplayLinkStart(legacy)
            guard status == kCVReturnSuccess else { throw Failure(status: status) }
        } else {
            throw Failure(status: -1)
        }
    }

    func setScreen(_ screen: NSScreen?, nominal: Double) -> Double {
        if let ns = DisplayLinkClock.hzPeriodNS(nominal) {
            caPulses.periodNS = ns
        }
        guard let legacy else { return nominal }
        let display = (screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
        if let display, display != legacyDisplay {
            legacyDisplay = display
            _ = CVDisplayLinkSetCurrentCGDisplay(legacy, display)
        }
        let time = CVDisplayLinkGetNominalOutputVideoRefreshPeriod(legacy)
        let nominalNS = DisplayLinkClock.cvPeriodNS(value: time.timeValue, scale: time.timeScale,
                                                    indefinite: time.flags & 1 != 0)
        let ns = nominalNS ?? caPulses.periodNS
        legacyCallback?.periodNS = ns
        return 1e9 / Double(ns)
    }

    func setDesiredRange(_ range: DisplayRefreshRange?) {
        if let caLink {
            guard !coasting else { return }
            if let next = ca.setDesiredRange(range) { caLink.preferredFrameRateRange = next.native }
        } else if legacy != nil {
            applyHint(.sync(range?.legacyHint))
        }
    }

    private func applyHint(_ event: DisplayPromotion.Event) {
        for effect in vote.step(event) {
            switch effect {
            case .create(let range):
                guard let content = window?.contentView, content.responds(to: Self.linkSelector) else {
                    _ = vote.step(.markUnsupported)
                    return
                }
                let link = content.displayLink(target: quietTarget, selector: #selector(MacOSLinkTarget.frame(_:)))
                guard link.responds(to: Self.rangeSelector) else {
                    link.invalidate()
                    _ = vote.step(.markUnsupported)
                    return
                }
                link.preferredFrameRateRange = range.native
                link.add(to: .main, forMode: .common)
                voteLink = link
                _ = vote.step(.attached(range))
            case .setPaused(let paused): voteLink?.isPaused = paused
            case .setRange(let range): voteLink?.preferredFrameRateRange = range.native
            case .invalidate:
                voteLink?.invalidate()
                voteLink = nil
            }
        }
    }

    func invalidate() {
        coasting = false
        lastReceipt = nil
        caPulses.reset()
        callback = nil
        target.source = nil
        if let caLink, ca.invalidate() {
            caLink.invalidate()
            self.caLink = nil
        }
        if let legacy {
            // Stop even if pacing is already idle. No previous closure can
            // run after the callback thread has joined and been detached.
            _ = CVDisplayLinkStop(legacy)
            _ = CVDisplayLinkSetOutputHandler(legacy) { _, _, _, _, _ in kCVReturnSuccess }
            legacyCallback?.pulses.reset()
            legacyCallback = nil
            self.legacy = nil
            applyHint(.invalidate)
        }
    }

    func armCoast(_ ticks: UInt8) {
        coasting = true
        if let legacyCallback { legacyCallback.pulses.armCoast(ticks) }
        else { caPulses.armCoast(ticks) }
    }

    var coastExpired: Bool {
        coasting && (legacyCallback?.pulses.isCoastExpired ?? caPulses.expired)
    }

    func resumeActive() -> (target: Double, firedAt: Double)? {
        guard coasting else { return nil }
        coasting = false
        if let legacyCallback {
            legacyCallback.pulses.armActive()
            return takeLegacyPulse(legacyCallback)
        }
        caPulses.armActive()
        if let caLink, ca.setPaused(false) { caLink.isPaused = false }
        return takeCAPulse()
    }

    private func takeCAPulse() -> (target: Double, firedAt: Double)? {
        guard let pulse = caPulses.takeWithReceipt() else { return nil }
        lastReceipt = (pulse.target, pulse.consumed)
        return (pulse.target, pulse.firedAt)
    }

    fileprivate func receive(_ link: CADisplayLink) {
        guard link === caLink, !ca.isPaused, !ca.isInvalidated else { return }
        guard caPulses.receive(timestamp: link.timestamp, target: link.targetTimestamp,
                               duration: link.duration, firedAt: CACurrentMediaTime()) else { return }
        MacOSDisplayTurn.shared.enqueue(target)
    }

    private func receiveLegacy() {
        guard legacyCallback != nil, !coasting || coastExpired else { return }
        MacOSDisplayTurn.shared.enqueue(target)
    }

    fileprivate func deliverPendingTick() {
        guard !coasting || coastExpired else { return }
        if let legacyCallback {
            guard let pulse = takeLegacyPulse(legacyCallback) else { return }
            callback?(self, pulse.target, pulse.firedAt, Double(legacyCallback.periodNS) * 1e-9)
        } else if !ca.isPaused, !ca.isInvalidated, let pulse = takeCAPulse() {
            callback?(self, pulse.target, pulse.firedAt, Double(caPulses.periodNS) * 1e-9)
        }
    }

    private func takeLegacyPulse(_ legacyCallback: CVLinkCallbacks) -> (target: Double, firedAt: Double)? {
        let (target, firedAt, receipt) = legacyCallback.pulses.takeTargetSeq()
        guard target != 0, let receipt else { return nil }
        let now = CACurrentMediaTime()
        let hostNow = CVGetCurrentHostTime()
        let frequency = legacyCallback.frequency
        let presentation = DisplayLinkClock.targetTime(now: now, hostNow: hostNow, hostTarget: target,
                                                        frequency: frequency)
        let fired = DisplayLinkClock.targetTime(now: now, hostNow: hostNow, hostTarget: firedAt,
                                                 frequency: frequency)
        lastReceipt = (presentation, receipt)
        return (presentation, fired)
    }
}
#endif
