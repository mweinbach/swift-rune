import Foundation
import RuneMotion

#if os(macOS) && canImport(AppKit)
import AppKit
import QuartzCore

/// Shared AppKit NSEvent -> Rune `KeyEvent` / `Mods` / `flagsChanged` mapping (`window/keys.rs`).
public enum MacOSKeyMapper {
    public static func mods(from flags: NSEvent.ModifierFlags) -> Mods {
        Mods(
            shift: flags.contains(.shift),
            ctrl: flags.contains(.control),
            alt: flags.contains(.option),
            cmd: flags.contains(.command),
            logo: flags.contains(.command)
        )
    }

    public static func mods(for event: NSEvent) -> Mods {
        mods(from: event.modifierFlags)
    }

    public static func makeKeyEvent(from event: NSEvent, optionAsAlt: Bool = false) -> KeyEvent? {
        let m = mods(for: event)
        let key: Key
        if let named = MacKeyboardPosition.named(event.keyCode) {
            return KeyEvent(key: named, mods: m)
        }
        switch event.keyCode {
        case 49:
            if !m.cmd, !m.ctrl, !(m.alt && optionAsAlt),
               let text = RawKeyEvent.typedText(event.characters, fallback: nil), text != " " {
                key = .text(text)
            } else {
                key = .space
            }
        default:
            let rawChars = event.characters ?? ""
            let ign = event.charactersIgnoringModifiers ?? rawChars
            let chars: String
            if optionAsAlt, m.alt, !m.cmd, !ign.isEmpty {
                if !m.shift && !m.ctrl {
                    chars = ign
                } else if let applied = event.characters(byApplyingModifiers: event.modifierFlags.subtracting(.option)), !applied.isEmpty {
                    chars = applied
                } else {
                    chars = ign
                }
            } else {
                chars = rawChars
            }
            if ign.unicodeScalars.count == 1, let s = ign.unicodeScalars.first {
                switch s.value {
                case 0xF727: key = .insert; return KeyEvent(key: key, mods: m)
                case 0xF72E, 0xF731: key = .printScreen; return KeyEvent(key: key, mods: m)
                case 0xF72F: key = .scrollLock; return KeyEvent(key: key, mods: m)
                case 0xF730, 0xF732: key = .pause; return KeyEvent(key: key, mods: m)
                default: break
                }
            }
            if m.cmd, ign.count == 1, let ch = ign.lowercased().first {
                key = .command(ch)
            } else if !chars.isEmpty {
                key = .text(chars)
            } else {
                return nil
            }
        }
        return KeyEvent(key: key, mods: m)
    }

    public static func modifierKeyEvent(
        keyCode: UInt16,
        flags: NSEvent.ModifierFlags
    ) -> (event: KeyEvent, mods: Mods)? {
        let m = mods(from: flags)
        let mapped: (ModifierKey, Bool)?
        switch keyCode {
        case 56: mapped = (.shiftLeft, flags.contains(.shift))
        case 60: mapped = (.shiftRight, flags.contains(.shift))
        case 59: mapped = (.controlLeft, flags.contains(.control))
        case 62: mapped = (.controlRight, flags.contains(.control))
        case 58: mapped = (.altLeft, flags.contains(.option))
        case 61: mapped = (.altRight, flags.contains(.option))
        case 55: mapped = (.superLeft, flags.contains(.command))
        case 54: mapped = (.superRight, flags.contains(.command))
        case 63: mapped = (.fn, flags.contains(.function))
        default: mapped = nil
        }
        guard let (modKey, pressed) = mapped else { return nil }
        return (KeyEvent(key: .modifier(modKey, pressed: pressed), mods: m), m)
    }
}

/// Converts `AppIcon` RGBA8 data to an AppKit `NSImage` and updates the macOS Dock icon (`platform/app_icon.rs`).
@MainActor
public enum MacOSDockIconApplier {
    public static func makeNSImage(from icon: AppIcon) -> NSImage? {
        let w = icon.width
        let h = icon.height
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bitmapFormat: [],
            bytesPerRow: w * 4,
            bitsPerPixel: 32
        ), let dst = rep.bitmapData else {
            return nil
        }
        icon.rgba.withUnsafeBytes { raw in
            guard let src = raw.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = min(raw.count, w * h * 4)
            for i in stride(from: 0, to: count, by: 4) {
                let a = UInt16(src[i + 3])
                dst[i] = UInt8((UInt16(src[i]) * a + 127) / 255)
                dst[i + 1] = UInt8((UInt16(src[i + 1]) * a + 127) / 255)
                dst[i + 2] = UInt8((UInt16(src[i + 2]) * a + 127) / 255)
                dst[i + 3] = src[i + 3]
            }
        }
        let img = NSImage(size: NSSize(width: w, height: h))
        img.addRepresentation(rep)
        return img
    }

    public static func apply(_ icon: AppIcon, to application: NSApplication = .shared) {
        if let image = makeNSImage(from: icon) {
            application.applicationIconImage = image
        }
    }
}

/// Observes macOS scroll-bar, accent color, and reduced-motion notifications (`platform/scroll_bars.rs`, `platform/accent.rs`).
@MainActor
public final class MacOSSystemObserver {
    private nonisolated(unsafe) var defaultTokens: [NSObjectProtocol] = []
    private nonisolated(unsafe) var workspaceTokens: [NSObjectProtocol] = []
    private let onChange: @MainActor () -> Void

    public convenience init(onChange: @escaping @MainActor () -> Void) {
        self.init(watchWorkspace: true, onChange: onChange)
    }

    init(watchWorkspace: Bool, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        let center = NotificationCenter.default
        let wsCenter = NSWorkspace.shared.notificationCenter
        SystemAccent.refreshMacOSAccent()

        defaultTokens.append(center.addObserver(
            forName: NSScroller.preferredScrollerStyleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                _ = SystemScrollBars.reread()
                self?.onChange()
            }
        })

        defaultTokens.append(center.addObserver(
            forName: NSLocale.currentLocaleDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                notifyHourCycleSettingChange()
                self?.onChange()
            }
        })

        defaultTokens.append(center.addObserver(
            forName: NSColor.systemColorsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                SystemAccent.refreshMacOSAccent()
                self?.onChange()
            }
        })

        guard watchWorkspace else { return }
        workspaceTokens.append(wsCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                _ = SystemScrollBars.reread()
                self?.onChange()
            }
        })
    }

    deinit {
        let center = NotificationCenter.default
        for token in defaultTokens {
            center.removeObserver(token)
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceTokens {
            wsCenter.removeObserver(token)
        }
    }
}

/// Display-linked vsync animation driver using `NSView.displayLink` (`CADisplayLink`) with `Timer` fallback (`platform/display_link.rs`).
@MainActor
public final class MacOSDisplayLinkDriver: NSObject {
    private var displayLink: MacOSDisplaySource?
    private var attachment = DisplayLinkAttachment.detached
    private var wakeSignal = DisplayWakeSignal()
    private var displayObserver: DisplayWakeObserver?
    private var screenMaximum: Double?
    // An input burst can appear idle between a frame finishing and its next native event.
    // Keep one real target available without drawing, then stop on the next unused pulse.
    private var awaitingInput = false
    private var idleTarget: Double?
    private var idleFiredAt: Double?
    private var hwPeriodSeconds: Double = 1.0 / 60.0
    private var fallbackTimer: Timer?
    private var deadlineTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var powerObserver: NSObjectProtocol?
    private var pacer = DisplayLinkCore()
    private var pendingTickTarget: Double?
    private var lastClaim: (ClaimRollback, DisplayLinkCallbackSeqlock.Consumption?)?

    /// A quiet display tick submitted nothing. Let the next input use that same
    /// target if a newer hardware tick has not arrived in the meantime.
    func unclaimPacing() {
        guard let (rollback, receipt) = lastClaim else { return }
        lastClaim = nil
        pacer.unclaim(rollback)
        if let receipt { displayLink?.unconsume(receipt) }
    }
    /// Read before beginFrame consumes the pulse. A slot retry, native
    /// exposure or urgent app wake must still acquire its own drawable.
    var canCompareTick: Bool {
        pendingTickTarget != nil && !isDeadlineTick && !slotBusy &&
            !presumesShown && presentationLog.onScreen != 0
    }
    var presentationLog = DrawablePresentLog(traced: false)
    /// The lightweight launch watch can retire after a confirmed display.
    /// FIFO still consumes timestamps for pacing. One-shot and presenter
    /// callbacks retain their own subscription in FramePresentationHost.
    var presentationLogForSubmission: DrawablePresentLog? {
        let persistent = presentationLog.isTraced || boundLayer?.displaySyncEnabled != false
        let displayed = presentationLog.onScreen != 0
        let subscribed = presentationLog.callbackWatching
        if shouldDetachTemporaryHook(hasPersistentLog: persistent, hasShadow: shadowWindow != nil,
                                     hasPendingAfterPresented: subscribed, launchDisplay: launch,
                                     displayed: displayed) { return nil }
        let attach = shouldAttachLaunchHook(hasPersistentLog: persistent, visible: launchWindow?.isVisible == true,
                                            isPanel: launchWindow is NSPanel, onDisplayRecorded: displayed)
        return persistent || subscribed || attach || shadowWindow != nil || launch.awaitingDisplay ? presentationLog : nil
    }
    private var launch = LaunchDisplay.settled
    private var prime = WindowPrime.launching()
    private var wasVisible = false
    var presumesShown: Bool { prime.presumes }
    private weak var launchWindow: NSWindow?
    private lazy var slotWake = MetalSlotWake { [weak self] ticket in
        DispatchQueue.main.async { [weak self] in self?.slotAvailable(ticket) }
    }
    private var slotBinding: SlotWakeBinding?
    private var slots = MetalDrawableSlots()
    private weak var boundLayer: CAMetalLayer?
    var slotBusy: Bool { slotWake.isWaiting }
    private var shadow = MacWindowShadowState()
    private var shadowTurnScheduled = false
    private weak var shadowWindow: NSWindow?
    private(set) var lastSkip: PacingSkip?
    private var lowPowerCap = false
    private var thermalState: DisplayLinkThermalState = .nominal
    private var windowFocused: Bool = true
    private var lastEnvPoll: Double = 0
    private weak var lastScreen: NSScreen?
    private var rendering = false
    private(set) var isDeadlineTick = false
    private var requestedDuringFrame = false
    private let onTick: @MainActor () -> Void

    var deadlineWoke: (() -> Void)?
    private var tickRetry: DispatchWorkItem?
    private var deferredSubmission: DispatchWorkItem?
    private var cancelSubmission: (@MainActor () -> Void)?
    private var earlyTickDeadline: Double?
    private var preparation = MacOSFramePreparation()

    public init(onTick: @escaping @MainActor () -> Void) {
        self.onTick = onTick
        super.init()
    }

    isolated deinit { stop() }

    private func bindShadow(_ window: NSWindow?) {
        guard let window, !window.isOpaque, window.hasShadow else {
            shadowWindow = nil
            shadow.hidden()
            presentationLog.watch(false)
            return
        }
        guard shadowWindow !== window else { return }
        shadowWindow = window
        shadow.shown()
        watchShadow()
    }

    /// A first drawable submitted before order-in can be discarded without
    /// another display-link tick. Keep this watch independent of the shadow.
    private func sampleLaunch(uncovered: Bool) -> Bool {
        guard launch.awaitingDisplay else { return false }
        let effect: LaunchDisplayEffect?
        if presentationLog.onScreen > 0 {
            effect = launch.step(.drawableDisplayed)
        } else if presentationLog.skipped > 0 {
            let visible = launchWindow?.isVisible == true && launchWindow?.occlusionState.contains(.visible) == true
            effect = launch.step(.drawableSkipped(uncovered: uncovered || visible))
        } else if uncovered {
            effect = launch.step(.uncovered)
        } else {
            return false
        }
        presentationLog.watchSkip(launch.watchesSkip)
        if effect == .redrawNow { markUrgent() }
        return effect == .redrawNow
    }

    func launchUncovered() -> Bool { sampleLaunch(uncovered: true) }

    /// A drawable must be available before AppKit can confirm a newly
    /// ordered-in panel's first visible transaction. A cover notification
    /// is authoritative even if two presumed frames have not yet run.
    func nativelyOccluded(_ window: NSWindow) -> Bool {
        if !wasVisible && window is NSPanel { prime.arm() }
        wasVisible = true
        if window.isMiniaturized { prime.stop(); return true }
        return prime.occluded(reported: WindowCoverWatch.occluded(window))
    }

    func coverAnswered(visible: Bool) {
        prime.stop()
        wasVisible = visible
    }

    func surfaceConfigured() {
        // A completion from an old drawable generation cannot free a slot
        // in the new one, even if both belong to the same CAMetalLayer.
        slotWake.detach()
        slotBinding = nil
        boundLayer = nil
        presentationLog.clearPacing()
        pacer.resetDrain()
    }

    private func drawableLanded() {
        watchShadow()
        if sampleLaunch(uncovered: false) { onTick() }
    }

    private func slotAvailable(_ ticket: UInt64) {
        guard let retry = slotWake.takeWake(ticket) else { return }
        slotWake.stageActiveRetry(retry)
        defer { slotWake.clearActiveRetry() }
        onTick()
    }

    func acquireDrawable(from layer: CAMetalLayer, target: Double?, urgent: Bool)
        -> (drawable: CAMetalDrawable, lease: MetalDrawableLease)? {
        if boundLayer !== layer {
            pacer.resetDrain()
            presentationLog.clearPacing()
            boundLayer = layer
            slotBinding = slotWake.bind()
            slots = MetalDrawableSlots()
        }
        guard let slotBinding else { return nil }
        guard let lease = slots.reserve(limit: layer.maximumDrawableCount, binding: slotBinding) else {
            LiveFrameLog.current?.slotBusy()
            slotWake.noteSlotBusy(target: target, urgent: urgent)
            return nil
        }
        slotWake.noteAcquired()
        guard let drawable = layer.nextDrawable() else {
            LiveFrameLog.current?.nextDrawableNil()
            return nil
        }
        drawable.addPresentedHandler { _ in lease.release() }
        return (drawable, lease)
    }

    func showShadow(in window: NSWindow?) {
        bindShadow(window)
        guard shadowWindow != nil else { return }
        shadow.shown()
        watchShadow()
    }

    func hideShadow() {
        shadow.hidden()
        presentationLog.watch(false)
    }

    func redrawShadow() {
        shadow.redraw()
        watchShadow()
    }

    private func watchShadow() {
        guard shadowWindow != nil else { return }
        presentationLog.watch(shadow.watching)
        guard shadow.needsWake(landed: presentationLog.landed), !shadowTurnScheduled else { return }
        shadowTurnScheduled = true
        // AppKit samples the alpha mask from the committed layer tree. A
        // transactional present cannot invalidate it during the submission.
        let activities = CFRunLoopActivity.beforeWaiting.rawValue | CFRunLoopActivity.exit.rawValue
        let observer = CFRunLoopObserverCreateWithHandler(nil, activities, false, Int.max - 1) { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.shadowTurnScheduled = false
                guard let window = self.shadowWindow else { return }
                if self.shadow.turn(landed: self.presentationLog.landed) {
                    window.invalidateShadow()
                }
                self.presentationLog.watch(self.shadow.watching)
            }
        }
        let loop = CFRunLoopGetMain()
        CFRunLoopAddObserver(loop, observer, .commonModes)
        CFRunLoopWakeUp(loop)
    }

    public var isRunning: Bool {
        displayLink != nil || fallbackTimer != nil
    }

    var pacing: Pacing {
        if awaitingInput { return .idle }
        if displayLink != nil { return .paced }
        if let status = attachment.failureStatus { return .failed(status) }
        return fallbackTimer != nil ? .unpaced : .idle
    }

    var refreshHz: Double { 1 / pacer.framePeriod(at: CACurrentMediaTime()) }

    /// Configures ambient / unfocused frame-rate caps (`#2118`).
    public func setSteering(ambientFps: UInt32? = nil, unfocusedFps: UInt32? = nil, focused: Bool = true) {
        setFrameRates(ambient: ambientFps.map(Float.init), unfocused: unfocusedFps.map(Float.init), focused: focused)
    }

    func setFrameRates(ambient: Float?, unfocused: Float?, focused: Bool) {
        windowFocused = focused
        pacer.setAmbientFPS(ambient)
        pacer.setUnfocusedFPS(unfocused)
        pacer.setFocused(focused)
        if let displayLink {
            configure(link: displayLink, screen: lastScreen)
        }
    }

    public func setWindowFocused(_ focused: Bool) {
        guard windowFocused != focused else { return }
        windowFocused = focused
        pacer.setFocused(focused)
        if let displayLink {
            configure(link: displayLink, screen: lastScreen)
        }
    }

    /// Marks the next opportunity urgent so input/interaction bypasses coasting (`#2531`).
    public func markUrgent() {
        pacer.admitOnce()
    }

    func input(_ event: NSEvent?) {
        let now = CACurrentMediaTime()
        let previous = pacer.framePeriod(at: now)
        pacer.noteInput(at: now)
        if let event, event.type == .scrollWheel {
            let ended = event.phase.contains(.cancelled) || event.momentumPhase.contains(.ended)
                || (event.phase.contains(.ended) && event.momentumPhase.isEmpty)
            pacer.notePreciseScroll(at: now, active: event.hasPreciseScrollingDeltas && !ended)
        }
        if previous != pacer.framePeriod(at: now), let displayLink { configure(link: displayLink, screen: lastScreen) }
    }

    private func collectPresentations() {
        presentationLog.drainPacing { seq, time in
            pacer.notePresented(seq, presentedAt: time)
        }
    }

    /// Polls macOS thermal pressure & Low Power Mode at most once per second (`#2109`, `#2664`).
    public func pollThermalAndLowPower(now: Double = CACurrentMediaTime()) {
        guard now - lastEnvPoll >= DisplayLinkConstants.powerPollInterval || lastEnvPoll == 0 else { return }
        lastEnvPoll = now
        let nextThermal: DisplayLinkThermalState
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: nextThermal = .nominal
        case .fair: nextThermal = .fair
        case .serious: nextThermal = .serious
        case .critical: nextThermal = .critical
        @unknown default: nextThermal = .nominal
        }
        let prevThermal = thermalState
        thermalState = nextThermal
        pacer.setThermal(nextThermal)
        if let displayLink, prevThermal != nextThermal || lowPowerCap != ProcessInfo.processInfo.isLowPowerModeEnabled {
            configure(link: displayLink, screen: lastScreen)
        }
    }

    /// Claims one opportunity for all redraw sources, including input and runtime wakes.
    /// A first frame after rest can draw immediately. When a frame is already in flight
    /// AppKit may reenter the view, for instance while applying its window size.
    func beginFrame(in view: NSView, paced: Bool) -> DisplayLinkOpportunity {
        if launchWindow !== view.window {
            launch.step(.reset)
            presentationLog.watchSkip(false)
            launchWindow = view.window
        }
        if presentationLog.onLanding == nil {
            presentationLog.onLanding = { [weak self] in self?.drawableLanded() }
        }
        bindShadow(view.window)
        guard !rendering else {
            requestedDuringFrame = true
            return .wait
        }
        lastClaim = nil
        if !isRunning, let screen = view.window?.screen, lastScreen !== screen {
            updateRate(for: screen)
        }
        if let displayLink, !displayLink.matches(view) || wakeSignal.takeStale() {
            rebuildDisplayLink(in: view)
        } else if fallbackTimer != nil, view.window != nil {
            start(in: view)
        }
        let now = CACurrentMediaTime()
        collectPresentations()
        lastSkip = nil
        var staleTick = false
        var deadline = earlyTickDeadline
        if awaitingInput {
            awaitingInput = false
            wakeSignal.setRunning(true)
            if let pulse = displayLink?.resumeActive() {
                idleTarget = pulse.target
                idleFiredAt = pulse.firedAt
            }
            pacer.start()
            syncPromotion(at: now)
            if paced, let idleTarget {
                let fresh = idleFiredAt.map { firedAt in
                    DisplayLinkConstants.tickIsFreshForScroll(
                        tickAge: DisplayLinkClock.mediaTickAge(mediaNow: now, mediaFired: firedAt),
                        targetLead: idleTarget - now,
                        hwPeriod: hwPeriodSeconds,
                        wasCoasting: true,
                        preciseScroll: pacer.isPreciseScrolling(at: now)
                    )
                } ?? true
                staleTick = !fresh
                if fresh {
                    pendingTickTarget = idleTarget
                    if !DisplayLinkPacer.permits(
                        lastPresent: pacer.lastPresent,
                        lastTarget: pacer.lastTarget,
                        target: idleTarget,
                        now: now,
                        period: pacer.framePeriod
                    ) {
                        deadline = Self.retryTime(for: idleTarget, lastPresent: pacer.lastPresent, lastTarget: pacer.lastTarget,
                                                  now: now, period: pacer.framePeriod)
                    }
                }
            }
            idleTarget = nil
            idleFiredAt = nil
            cancelDeadline()
        }
        earlyTickDeadline = nil
        // An early tick has already passed the target checks. Claim this target once,
        // then enforce the actual submission deadline after preparing its pixels.
        let urgent = pacer.isUrgent
        let rollback = pacer.rollbackSnapshot()
        let opportunity: DisplayLinkOpportunity
        let retry = slotWake.takeActiveRetry()
        if !paced {
            pacer.takeUrgent()
            pacer.noteTransactionalFrame()
            opportunity = .now
        } else if let retry {
            let claim = pacer.claimSlotRetry(tick: pendingTickTarget, staleTick: staleTick,
                                             now: max(now, deadline ?? now),
                                             retryTarget: retry.target, retryUrgent: retry.urgent)
            opportunity = claim.opportunity
            lastSkip = claim.skip
        } else {
            let claim = pacer.claimWithSkip(tick: pendingTickTarget, staleTick: staleTick, now: max(now, deadline ?? now))
            opportunity = claim.opportunity
            lastSkip = claim.skip
        }
        if let lastSkip { LiveFrameLog.current?.pacingSkip(lastSkip) }
        let receipt = displayLink?.takeReceipt(for: pendingTickTarget)
        pendingTickTarget = nil
        guard opportunity != .wait else {
            start(in: view)
            return .wait
        }
        if paced { lastClaim = (rollback, receipt) }
        rendering = true
        preparation.begin(at: now, earliestSubmission: (paced && !urgent) ? deadline : nil)
        return opportunity
    }

    /// Acquire and submit the drawable once ready. A shorter-than-predicted update
    /// leaves the main thread available to receive input until submission is permitted.
    func finishPreparation(onCancel: (@MainActor () -> Void)? = nil, _ submit: @escaping @MainActor () -> Void) {
        let now = CACurrentMediaTime()
        guard let deadline = preparation.finished(at: now) else {
            submit()
            return
        }
        cancelSubmission = onCancel
        scheduleSubmission(submit, at: deadline, now: now)
    }

    private func scheduleSubmission(_ submit: @escaping @MainActor () -> Void, at deadline: Double, now: Double) {
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let now = CACurrentMediaTime()
            if now < deadline {
                self.scheduleSubmission(submit, at: deadline, now: now)
                return
            }
            self.deferredSubmission = nil
            self.cancelSubmission = nil
            defer { self.endFrame() }
            submit()
        }
        deferredSubmission = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (deadline - now), execute: work)
    }

    /// A drawable has not yet been acquired. Resizing or closing may discard this prepared frame.
    func cancelPreparedFrame() {
        guard let deferredSubmission else { return }
        deferredSubmission.cancel()
        self.deferredSubmission = nil
        rendering = false
        requestedDuringFrame = false
        let cleanup = cancelSubmission
        cancelSubmission = nil
        cleanup?()
    }

    func submitted(at timestamp: CFTimeInterval = CACurrentMediaTime(), sequence: UInt64? = nil,
                   target: Double? = nil, cpuWork: Double = 0, transactional: Bool = false) {
        prime.spend()
        pacer.presented(at: timestamp)
        if !launch.awaitingDisplay, presentationLog.onScreen == 0 {
            launch.step(.launchFramePresented(hasConfirmation: sequence != nil))
            presentationLog.watchSkip(launch.watchesSkip)
        }
        if sampleLaunch(uncovered: false) { requestedDuringFrame = true }
        if let sequence, shadowWindow != nil {
            shadow.presented(sequence, transactional: transactional)
            watchShadow()
        }
        let mode = WindowPresentMode.select([], frameCallbackPaced: false,
                                            vsync: boundLayer?.displaySyncEnabled ?? true)
        if transactional || launchWindow?.inLiveResize == true {
            pacer.noteTransactionalFrame()
        } else if mode.tracksFifoDrain, launchWindow?.isVisible != false, let sequence, let target {
            pacer.noteSubmitted(sequence, target: target, cpuWork: cpuWork)
        }
    }

    func endFrame() {
        guard deferredSubmission == nil else { return }
        rendering = false
        if requestedDuringFrame {
            requestedDuringFrame = false
            DispatchQueue.main.async { [weak self] in self?.onTick() }
        }
    }

    public func start(in view: NSView) {
        if awaitingInput {
            wakeSignal.setRunning(true)
            _ = displayLink?.resumeActive()
            pacer.start()
        }
        awaitingInput = false
        idleTarget = nil
        idleFiredAt = nil
        cancelDeadline()
        if let displayLink {
            if !displayLink.matches(view) || wakeSignal.takeStale() {
                rebuildDisplayLink(in: view)
            } else {
                syncPromotion(at: CACurrentMediaTime())
            }
            return
        }
        if attachment.failureStatus != nil && !DisplayLinkFailures.shared.retryDue(at: CACurrentMediaTime()) {
            startFallbackTimer(in: view)
            return
        }
        guard let window = view.window else {
            // An animated app can request a frame before AppKit attaches its view.
            pacer.start()
            startFallbackTimer(in: view)
            return
        }
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        pacer.start()
        if attachment.failureStatus != nil {
            rebuildDisplayLink(in: view)
        } else {
            attachment = .attached
            attachDisplayLink(in: view, window: window)
        }
    }

    private func startFallbackTimer(in view: NSView) {
        guard fallbackTimer == nil else { return }
        let interval = pacer.framePeriod
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self, weak view] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let view, view.window != nil, DisplayLinkFailures.shared.retryDue(at: CACurrentMediaTime()) {
                    self.start(in: view)
                    if self.displayLink != nil { return }
                }
                self.deadlineWoke?()
                self.pendingTickTarget = CACurrentMediaTime() + interval
                self.onTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fallbackTimer = timer
    }

    private func attachDisplayLink(in view: NSView, window: NSWindow) {
        do {
            let link = try MacOSDisplaySource(view: view, window: window) { [weak self] sender, target, fired, period in
                self?.handleDisplayLink(sender, target: target, firedAt: fired, period: period)
            }
            displayLink = link
            if attachment == .rebuilding {
                for effect in attachment.step(.rebuilt(restart: true)) {
                    if effect == .restart { pacer.start() }
                }
            }
            configure(link: link, screen: window.screen)
            try link.start()
            DisplayLinkFailures.shared.clear()
            observeDisplay(window)
        } catch {
            for effect in attachment.step(.failed(status: error.status)) {
                switch effect {
                case .stopAndDetach: detachDisplaySource()
                case .resetCore:
                    pacer.startFailed()
                    _ = pacer.takeUrgent()
                    pacer.resetDisplayDrain()
                case .recordFailure(let status):
                    DisplayLinkFailures.shared.record(status, now: CACurrentMediaTime())
                default: break
                }
            }
            startFallbackTimer(in: view)
        }
    }

    private func observeDisplay(_ window: NSWindow) {
        let center = NotificationCenter.default
        screenObserver = center.addObserver(forName: NSWindow.didChangeScreenNotification, object: window,
                                            queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated { self?.screenChanged(window) }
        }
        powerObserver = center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                           queue: .main) { [weak self, weak window] _ in
            MainActor.assumeIsolated { self?.screenChanged(window) }
        }
        let signal = DisplayWakeSignal()
        wakeSignal = signal
        signal.setRunning(true)
        displayObserver = DisplayWakeObserver(workspace: NSWorkspace.shared.notificationCenter, application: center,
                                               signal: signal) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, signal === self.wakeSignal, signal.takeStale(),
                      let view = self.displayLink?.view else { return }
                self.rebuildDisplayLink(in: view)
            }
        }
    }

    /// Waking a display can leave its Core Animation link silent even when
    /// its screen number and the NSView identity both remain unchanged.
    private func rebuildDisplayLink(in view: NSView) {
        guard let window = view.window else {
            stopDisplayLink()
            start(in: view)
            return
        }
        let active = pacer.isPaced && !awaitingInput
        for effect in attachment.step(.rebuild(wasActive: active)) {
            switch effect {
            case .stopAndDetach: detachDisplaySource()
            case .resetCore:
                pacer.stop()
                pacer.resetDisplayDrain()
                presentationLog.clearPacing()
            case .create(let restart):
                if restart {
                    attachDisplayLink(in: view, window: window)
                } else {
                    // Release an unclaimed coast opportunity while retaining
                    // the independent one-shot wake deadline.
                    stopDisplayLink()
                }
            default: break
            }
        }
    }

    private func screenChanged(_ window: NSWindow?) {
        pacer.resetDisplayDrain()
        presentationLog.clearPacing()
        idleTarget = nil
        tickRetry?.cancel()
        tickRetry = nil
        cancelPreparedFrame()
        if let displayLink { configure(link: displayLink, screen: window?.screen) }
    }

    private func updateRate(for screen: NSScreen?) {
        lastScreen = screen
        lowPowerCap = ProcessInfo.processInfo.isLowPowerModeEnabled
        let advertised = screen?.maximumFramesPerSecond ?? 0
        screenMaximum = advertised > 0 ? Double(advertised) : nil
        let rate = screenMaximum ?? 60
        let nativeRate = displayLink?.setScreen(screen, nominal: rate) ?? rate
        hwPeriodSeconds = 1.0 / max(1.0, nativeRate)
        pacer.setPeriod(hwPeriodSeconds)
        pacer.setCapped(lowPowerCap)
        pacer.setThermal(thermalState)
    }

    private func configure(link: MacOSDisplaySource, screen: NSScreen?) {
        updateRate(for: screen)
        link.setDesiredRange(pacer.promotionRange(at: CACurrentMediaTime(), screenMaximum: screenMaximum))
    }

    private func syncPromotion(at now: Double) {
        displayLink?.setDesiredRange(pacer.promotionRange(at: now, screenMaximum: screenMaximum))
    }

    private func cancelDeadline() {
        deadlineTimer?.invalidate()
        deadlineTimer = nil
    }

    public func stop() {
        if boundLayer != nil {
            slotWake.detach()
            slotBinding = nil
            boundLayer = nil
        }
        bindShadow(nil)
        cancelDeadline()
        stopDisplayLink()
    }

    private func stopDisplayLink() {
        awaitingInput = false
        idleTarget = nil
        idleFiredAt = nil
        _ = attachment.step(.detach)
        detachDisplaySource()
        fallbackTimer?.invalidate()
        fallbackTimer = nil
        pacer.stop()
        presentationLog.clearPacing()
    }

    private func detachDisplaySource() {
        lastClaim = nil
        wakeSignal.setRunning(false)
        displayObserver = nil
        cancelPreparedFrame()
        tickRetry?.cancel()
        tickRetry = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let powerObserver { NotificationCenter.default.removeObserver(powerObserver) }
        screenObserver = nil
        powerObserver = nil
        displayLink?.invalidate()
        displayLink = nil
        pendingTickTarget = nil
    }

    /// Sleeps between discrete frames on a host clock measured in `timeScale` seconds per real second.
    func sleep(until deadline: Double?, now: Double, timeScale: Double, afterPacedFrame: Bool = false) {
        cancelDeadline()
        if afterPacedFrame, let displayLink {
            awaitingInput = true
            idleTarget = nil
            idleFiredAt = nil
            lastClaim = nil
            if displayLink.isCA {
                if pacer.coastImmediate().contains(.stopLink) {
                    displayLink.pauseCA()
                    wakeSignal.setRunning(false)
                }
            } else {
                for effect in pacer.coast() {
                    if case .armCoast(let ticks) = effect { displayLink.armCoast(ticks) }
                }
            }
            syncPromotion(at: CACurrentMediaTime())
        } else {
            stopDisplayLink()
        }
        guard let deadline, deadline.isFinite, timeScale > 0 else { return }
        let delay = max(0, (deadline - now) / timeScale)
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.deadlineTimer = nil
                self.isDeadlineTick = true
                defer { self.isDeadlineTick = false }
                self.deadlineWoke?()
                self.onTick()
            }
        }
        deadlineTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Saves a fresh pulse for the next input and retires the link if it goes unused.
    func handleIdleTick(target: Double, firedAt: Double = CACurrentMediaTime()) -> Bool {
        guard awaitingInput else { return false }
        if idleTarget == nil {
            idleTarget = target
            idleFiredAt = firedAt
        } else {
            stopDisplayLink()
        }
        return true
    }

    private func handleDisplayLink(_ sender: MacOSDisplaySource, target: Double, firedAt: Double, period: Double) {
        guard sender === displayLink else { return }
        if awaitingInput && sender.coastExpired {
            _ = pacer.stopIfExpired(callbackExpired: true)
            stopDisplayLink()
            return
        }
        if wakeSignal.takeStale(), let view = sender.view {
            rebuildDisplayLink(in: view)
            return
        }
        let nowForEnv = CACurrentMediaTime()
        pollThermalAndLowPower(now: nowForEnv)
        if DisplayQueueRegistry.shared.hasWatches() {
            DisplayQueueRegistry.shared.dispatchPending()
        }
        if period.isFinite && period > 0 {
            hwPeriodSeconds = period
            pacer.setPeriod(period)
        }
        syncPromotion(at: nowForEnv)
        tickRetry?.cancel()
        tickRetry = nil
        if handleIdleTick(target: target, firedAt: firedAt) { return }
        let now = CACurrentMediaTime()
        guard DisplayLinkConstants.tickIsFreshForScroll(
            tickAge: DisplayLinkClock.mediaTickAge(mediaNow: now, mediaFired: firedAt),
            targetLead: target - now,
            hwPeriod: hwPeriodSeconds, wasCoasting: false, preciseScroll: pacer.isPreciseScrolling(at: now)
        ) else {
            lastSkip = .stale
            LiveFrameLog.current?.pacingSkip(.stale)
            return
        }
        if !DisplayLinkPacer.permits(lastPresent: pacer.lastPresent, lastTarget: pacer.lastTarget,
                                     target: target, now: now, period: pacer.framePeriod),
           let retryAt = Self.retryTime(for: target, lastPresent: pacer.lastPresent, lastTarget: pacer.lastTarget,
                                        now: now, period: pacer.framePeriod) {
            if preparation.canStart(at: now, submissionAfter: retryAt) {
                earlyTickDeadline = retryAt
                defer { earlyTickDeadline = nil }
                pendingTickTarget = target
                onTick()
                return
            }
            // A frame can finish inside its budget yet submit too recently for this callback.
            // The same target is still usable once the minimum spacing has elapsed.
            let retry = DispatchWorkItem { [weak self, weak sender] in
                guard let self, let sender, self.displayLink === sender else { return }
                self.tickRetry = nil
                self.pendingTickTarget = target
                self.onTick()
            }
            tickRetry = retry
            DispatchQueue.main.asyncAfter(deadline: .now() + (retryAt - now), execute: retry)
            return
        }
        pendingTickTarget = target
        onTick()
    }

    static func retryTime(for target: Double, lastPresent: Double?, lastTarget: Double?,
                          now: Double, period: Double) -> Double? {
        guard let lastPresent else { return nil }
        let earliest = (lastPresent + period / 2).nextUp
        guard earliest > now, DisplayLinkPacer.permits(lastPresent: lastPresent, lastTarget: lastTarget,
            target: target, now: earliest, period: period) else { return nil }
        return earliest
    }
}

/// Preparation may run ahead of the submit guard when recent work is expected to fill
/// the interval. Finishing early still observes the original minimum spacing.
struct MacOSFramePreparation {
    private var began = 0.0
    private var lastDuration = 0.0
    private var earliestSubmission: Double?

    func canStart(at now: Double, submissionAfter deadline: Double) -> Bool {
        now + lastDuration >= deadline
    }

    mutating func begin(at time: Double, earliestSubmission: Double?) {
        began = time
        self.earliestSubmission = earliestSubmission
    }

    mutating func finished(at time: Double) -> Double? {
        lastDuration = max(0, time - began)
        guard let earliestSubmission, time < earliestSubmission else { return nil }
        return earliestSubmission
    }
}

/// Synchronizes global single-chord `ShortcutRegistry` entries with `MacOSGlobalHotKeyBackend`.
@MainActor
public final class MacOSHostShortcutBridge {
    private var backend: MacOSGlobalHotKeyBackend?
    private var registeredIds: [String] = []

    public init() {}

    public func sync(registry: ShortcutRegistry?) {
        clear()
        guard let registry else { return }
        let globals = registry.registeredEntries(in: .global)
        guard !globals.isEmpty else { return }
        guard let hk = try? MacOSGlobalHotKeyBackend() else { return }
        self.backend = hk
        for entry in globals where entry.sequence.chords.count == 1 {
            let chord = entry.sequence.chords[0]
            if case .success = hk.register(id: entry.id, chord: chord, handler: entry.handler) {
                registeredIds.append(entry.id)
            }
        }
    }

    public func clear() {
        if let backend {
            for id in registeredIds {
                backend.unregister(id: id)
            }
        }
        registeredIds.removeAll()
        backend = nil
    }
}

/// Shared host-view helpers for caret screen rect calculation and cursor application.
public struct MacOSUnsafeSendableBox<T>: @unchecked Sendable {
    public let value: T
    public init(_ value: T) { self.value = value }
}

@MainActor
public enum MacOSHostViewHelper {
    public static func caretScreenRect(caret: MotionRect?, in view: NSView) -> NSRect {
        guard let caret else { return .zero }
        let viewRect = NSRect(
            x: CGFloat(caret.x),
            y: CGFloat(caret.y),
            width: CGFloat(max(1, caret.width)),
            height: CGFloat(max(1, caret.height))
        )
        guard let window = view.window else { return viewRect }
        let winRect = view.convert(viewRect, to: nil)
        return window.convertToScreen(winRect)
    }

    public static func applyCursor(
        _ next: Cursor,
        previous: inout Cursor,
        in view: NSView
    ) {
        let isImage: Bool
        let effective: Cursor
        if case .image(let image) = next {
            isImage = MacOSCursorCache.shared.customCursor(for: image) != nil
            effective = isImage ? next : .default
        } else {
            isImage = false
            effective = next
        }
        if effective != previous || isImage {
            // NSWindow's disable/enable calls must balance even if a
            // custom cursor is reasserted on every pointer movement.
            if case .image = previous {
                if !isImage, let win = view.window {
                    win.enableCursorRects()
                    win.invalidateCursorRects(for: view)
                }
            } else if isImage {
                view.window?.disableCursorRects()
            }
            MacOSCursorCache.shared.apply(effective)
            previous = effective
        }
    }

    /// AppKit makes this superclass query on its own AX thread (#1040). Swift imports
    /// NSView's children as MainActor-isolated, so call that specific ObjC getter directly
    /// without entering a Rune override or synchronously dispatching to a busy main thread.
    nonisolated static func superclassAccessibilityChildren(of view: NSView) -> [Any]? {
        let selector = #selector(NSAccessibilityElement.accessibilityChildren)
        guard let method = class_getInstanceMethod(NSView.self, selector) else { return nil }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Unmanaged<NSArray>?
        let get = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        return get(view, selector)?.takeUnretainedValue() as? [Any]
    }

    nonisolated static func dispatchAccessibilityRequest(_ perform: @MainActor @escaping @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { perform() }
        } else {
            DispatchQueue.main.async { perform() }
        }
    }

    /// Runs an assistive `SetValue` request on the main actor, as `dispatchAccessibilityAction` does.
    public nonisolated static func dispatchAccessibilitySetValue(
        _ id: String,
        value: AccessibilityActionValue,
        perform: @MainActor @escaping @Sendable (String, AccessibilityActionValue) -> Void
    ) {
        dispatchAccessibilityRequest { perform(id, value) }
    }

    public nonisolated static func dispatchAccessibilityAction(
        _ id: String,
        action: AccessibilityAction,
        perform: @MainActor @escaping @Sendable (String, AccessibilityAction) -> Void
    ) {
        dispatchAccessibilityRequest { perform(id, action) }
    }
}

/// Manages `NSViewToolTipOwner` tooltip regions derived from `Runtime.helpRegionsList()`
/// snapping to device pixels and diffing incrementally (`platform/macos/help.rs`).
public final class MacOSToolTipOwner: NSObject, NSViewToolTipOwner {
    @MainActor
    private struct Region {
        let item: MacHelpRegions.Item
        let tag: NSView.ToolTipTag
        let token: Int
    }

    @MainActor
    private final class Registry {
        weak var view: NSView?
        var regions: [Region] = []

        func clear() {
            if let view { for region in regions { view.removeToolTip(region.tag) } }
            regions.removeAll(keepingCapacity: true)
            view = nil
        }

        isolated deinit { clear() }
    }

    @MainActor
    private let registry = Registry()
    @MainActor
    private var nextToken: Int = 1

    @MainActor
    public override init() {
        super.init()
    }

    /// Snaps `rect` (`[x0, y0, x1, y1]`) to the device pixel grid at `scale` (`help.rs::snap`).
    public static func snap(_ rect: [Float], scale: Float) -> [Float] {
        let s = max(1.0, scale)
        return rect.map { ($0 * s).rounded() / s }
    }

    /// Computes which existing `have` tooltip entries stay and which `want` entries are already covered (`help.rs::diff`).
    public static func diff(
        have: [([Float], String)],
        want: [([Float], String)]
    ) -> (stays: [Bool], covered: [Bool]) {
        func item(_ region: ([Float], String)) -> MacHelpRegions.Item {
            let r = region.0
            guard r.count == 4 else { return .init(rect: .init(repeating: .nan), text: region.1) }
            return .init(rect: SIMD4(r[0], r[1], r[2], r[3]), text: region.1)
        }
        let matches = MacHelpRegions.match(have: have.map(item), want: want.map(item))
        var covered = [Bool](repeating: false, count: want.count)
        for case let index? in matches { covered[index] = true }
        return (matches.map { $0 != nil }, covered)
    }

    @MainActor
    public func sync(regions newRegions: [(MotionRect, String)], on view: NSView, scale: Float? = nil) {
        let effectiveScale = max(1.0, scale ?? Float(view.window.map { MacOSWindowOrigin.backingScale(of: $0) }
            ?? NSScreen.main?.backingScaleFactor ?? 2.0))
        if registry.view !== view {
            registry.clear()
            registry.view = view
        }
        let old = registry.regions
        if MacHelpRegions.matchesInOrder(count: old.count, current: { old[$0].item },
                                         raw: newRegions, scale: effectiveScale) {
            return
        }
        let want = newRegions.compactMap { rect, text in
            MacHelpRegions.snapped(rect, text: text, zoom: 1, scale: effectiveScale)
        }
        let matches = MacHelpRegions.match(have: old.map(\.item), want: want)
        var ordered = [Region?](repeating: nil, count: want.count)
        for (region, index) in zip(old, matches) {
            if let index { ordered[index] = region }
            else { view.removeToolTip(region.tag) }
        }
        for i in want.indices where ordered[i] == nil {
            let r = want[i].rect
            let rect = NSRect(x: CGFloat(r.x), y: CGFloat(r.y),
                              width: CGFloat(r.z - r.x), height: CGFloat(r.w - r.y))
            let token = nextToken
            nextToken &+= 1
            let tag = view.addToolTip(rect, owner: self, userData: UnsafeMutableRawPointer(bitPattern: token))
            ordered[i] = Region(item: want[i], tag: tag, token: token)
        }
        registry.regions = ordered.compactMap { $0 }
    }

    @objc public func view(
        _ view: NSView,
        stringForToolTip tag: NSView.ToolTipTag,
        point: NSPoint,
        userData data: UnsafeMutableRawPointer?
    ) -> String {
        guard Thread.isMainThread, let raw = data else { return "" }
        let token = Int(bitPattern: raw)
        return MainActor.assumeIsolated {
            registry.regions.first { $0.token == token }?.item.text ?? ""
        }
    }
}

/// Drives AppKit outer-frame spring resize & centering from `WindowFrameRequest` (`window/stepping.rs`).
@MainActor
public final class MacOSWindowFrameDriver {
    var aspectRatio: MacOSAspectRatio?
    private var frameMove: WindowFrameMove?
    private var activeAnchor: ResizeAnchor = .topLeft
    weak var receiver: (any WindowFrameRuntime)?
    private(set) var limits: WindowSizeLimits?

    private static func topDown(_ frame: NSRect) -> [Float] {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? frame.maxY
        return [Float(frame.minX), Float(primaryHeight - frame.maxY), Float(frame.width), Float(frame.height)]
    }

    private func emit(_ outer: [Float], window: NSWindow, superseded: Bool) {
        guard let receiver, receiver.wantsFrameLandings else { return }
        let rect = window.contentRect(forFrameRect: Self.cocoaFrame(fromTopDown: outer, on: window))
        receiver.queueLanding(FrameLanded(frame: Self.topDown(rect), superseded: superseded))
    }

    func syncOptions(window: NSWindow, from runtime: AnyObject, anchor: (ResizeAnchor) -> Void) {
        guard let receiver = runtime as? any WindowFrameRuntime else { return }
        self.receiver = receiver
        if let requested = receiver.takeResizeAnchor() { anchor(requested) }
        if let requested = receiver.takeWindowSizeLimits() {
            setLimits(WindowSizeLimits(min: requested.min, max: requested.max), window: window)
        }
        if let ratio = receiver.takeWindowAspectRatio() {
            if let aspectRatio { aspectRatio.set(ratio) }
            else { MacOSAspectRatio.apply(ratio, to: window) }
        }
    }

    func setLimits(_ limits: WindowSizeLimits, window: NSWindow) {
        self.limits = limits
        RuneMacWindowConfig.applySizeLimits(limits, to: window)
    }

    public init() {}

    public var isMoving: Bool {
        WindowFrameMove.isMoving(frameMove)
    }

    public func takeJumpIfMatching(viewport: Vec2) -> Bool {
        WindowFrameMove.takeJump(&frameMove, viewport: (viewport.x, viewport.y))
    }

    /// An outer-frame or zoom request takes precedence over both a spring
    /// and a pending resize event from the previous programmatic jump.
    func supersedeFrameMove(window: NSWindow) {
        userStartedResizing(window: window)
        frameMove = nil
    }

    /// AppKit's live resize takes over at the window's current size.
    func userStartedResizing(window: NSWindow? = nil) {
        if let animation = WindowFrameMove.takeMoving(&frameMove), animation.notify, let window {
            emit(Self.currentTopDownFrame(of: window), window: window, superseded: true)
        }
    }

    public static func currentTopDownFrame(of window: NSWindow) -> [Float] {
        let f = window.frame
        let primaryH = Float(NSScreen.screens.first?.frame.height ?? window.screen?.frame.height ?? f.maxY)
        return [Float(f.minX), primaryH - Float(f.maxY), Float(f.width), Float(f.height)]
    }

    public static func visibleTopDownFrame(for window: NSWindow) -> [Float] {
        let screen = window.screen ?? NSScreen.main ?? NSScreen.screens.first
        let vis = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let primaryH = Float(NSScreen.screens.first?.frame.height ?? vis.maxY)
        return [Float(vis.minX), primaryH - Float(vis.maxY), Float(vis.width), Float(vis.height)]
    }

    public static func cocoaFrame(fromTopDown rect: [Float], on window: NSWindow) -> NSRect {
        let primaryH = CGFloat(NSScreen.screens.first?.frame.height ?? window.screen?.frame.height ?? 0)
        return NSRect(
            x: CGFloat(rect[0]),
            y: primaryH - CGFloat(rect[1]) - CGFloat(rect[3]),
            width: CGFloat(rect[2]),
            height: CGFloat(rect[3])
        )
    }

    public func applyRequest(
        _ req: WindowFrameRequest,
        window: NSWindow,
        now: Double,
        minSize: (Float, Float),
        maxSize: (Float, Float)?,
        scale: Float,
        painting: Bool = true,
        anchor: ResizeAnchor = .topLeft,
        stepViewport: (Vec2, Float) -> Void
    ) {
        // The active content aspect ratio (`NSWindow.contentAspectRatio`, set by `App.aspectRatio`
        // / `Tx.setWindowAspectRatio` / `WindowHandle.setAspectRatio`) also scales programmatic
        // resizes that overflow `maxSize` or the usable area proportionally (`2a85fdc73`).
        let ratioSize = window.contentAspectRatio
        let aspectRatio: (Float, Float)? = (ratioSize.width > 0 && ratioSize.height > 0
            && ratioSize.width.isFinite && ratioSize.height.isFinite)
            ? (Float(ratioSize.width), Float(ratioSize.height)) : nil
        var clampedContent: (Float, Float)?
        let outer: (Float, Float)? = req.size.map { reqSize in
            let clamped = WindowFrame.clampSizeWithAspect(reqSize, min: minSize, max: maxSize, aspectRatio: aspectRatio)
            clampedContent = clamped
            let frameSz = window.frameRect(
                forContentRect: NSRect(x: 0, y: 0, width: CGFloat(clamped.0), height: CGFloat(clamped.1))
            ).size
            return (Float(frameSz.width), Float(frameSz.height))
        }
        let minOuterSz = window.frameRect(
            forContentRect: NSRect(x: 0, y: 0, width: CGFloat(minSize.0), height: CGFloat(minSize.1))
        ).size
        let minOuter: (Float, Float) = (Float(minOuterSz.width), Float(minOuterSz.height))
        let current = Self.currentTopDownFrame(of: window)
        // Resizing again mid-flight keeps the edge the first resize keeps (`stepping.rs:165-168`).
        let base: [Float]
        if case .moving(let runningAnim, _, _) = frameMove {
            base = runningAnim.to
        } else {
            base = current
        }
        activeAnchor = anchor
        var visible = Self.visibleTopDownFrame(for: window)
        var outerOrigin: (Float, Float)?
        if let (x, y) = req.origin, !req.center {
            let oldContent = Self.topDown(window.contentRect(forFrameRect: Self.cocoaFrame(fromTopDown: base, on: window)))
            let content = [x, y, clampedContent?.0 ?? oldContent[2], clampedContent?.1 ?? oldContent[3]]
            let rect = Self.topDown(window.frameRect(forContentRect: Self.cocoaFrame(fromTopDown: content, on: window)))
            outerOrigin = (rect[0], rect[1])
            let screens = NSScreen.screens.map { (Self.topDown($0.frame), Self.topDown($0.visibleFrame)) }
            visible = WindowFrame.pickVisibleArea(rect: rect, screens: screens) ?? visible
        }
        let raw = WindowFrame.target(
                current: base,
                origin: outerOrigin,
                outer: outer,
                minOuter: minOuter,
                center: req.center,
                visible: visible,
                anchor: anchor,
                aspect: aspectRatio.map { ratio in
                    let chrome: (Float, Float)
                    if let content = clampedContent, let outer {
                        chrome = (Swift.max(outer.0 - content.0, 0), Swift.max(outer.1 - content.1, 0))
                    } else {
                        chrome = (0, 0)
                    }
                    return WindowAspectConstraint(ratio: ratio, chrome: chrome)
                }
            )
        let target = outerOrigin == nil
            ? WindowFrame.snapAnchored(raw, scale: scale, anchor: anchor)
            : WindowFrame.snapEdges(raw, scale: scale)
        if case .moving(let previous, _, _) = frameMove, previous.notify {
            let sampled = previous.snapRect(previous.sample(at: now).position, scale: scale, anchor: anchor)
            emit(sampled, window: window, superseded: true)
        }
        // Centering alone carries on with a resize already moving (`stepping.rs:172-176`).
        let activeSpring: Spring?
        if req.size == nil, req.origin == nil, case .moving(let runningAnim, _, _) = frameMove {
            activeSpring = runningAnim.spring
        } else {
            activeSpring = nil
        }
        let spring = req.spring ?? activeSpring
        if painting, let spring {
            let prev = WindowFrameMove.takeMoving(&frameMove)
            let anim = WindowFrameAnim.retarget(
                previous: prev,
                spring: spring,
                now: now,
                from: current,
                to: target
            ).withMeta(notify: req.notifies, explicitOrigin: outerOrigin != nil)
            frameMove = .moving(anim, origin: (current[0], current[1]))
        } else {
            let nsRect = Self.cocoaFrame(fromTopDown: target, on: window)
            let contentSz = window.contentRect(forFrameRect: nsRect).size
            frameMove = req.size != nil ? .jumped((Float(contentSz.width), Float(contentSz.height))) : nil
            window.setFrame(nsRect, display: true)
            stepViewport(Vec2(Float(max(1, contentSz.width)), Float(max(1, contentSz.height))), scale)
            if req.notifies { emit(target, window: window, superseded: false) }
        }
    }

    /// Advances an active spring resize one step; returns `true` while still moving.
    public func step(
        window: NSWindow,
        now: Double,
        scale: Float,
        resting: Bool = false,
        stepViewport: (Vec2, Float) -> Void
    ) -> Bool {
        guard case .moving(var anim, let originX, let originY) = frameMove else { return false }
        // First frame after an idle spell defers the move so the server doesn't show a stale strip (`stepping.rs:231-235`).
        if resting { return true }
        let current = Self.currentTopDownFrame(of: window)
        let dx = current[0] - originX
        let dy = current[1] - originY
        if abs(dx) > 0.5 || abs(dy) > 0.5 {
            anim.shift(dx: dx, dy: dy)
        }
        let (pos, _) = anim.sample(at: now)
        let snapped = anim.snapRect(pos, scale: scale, anchor: activeAnchor)
        let nsRect = Self.cocoaFrame(fromTopDown: snapped, on: window)
        let contentSz = window.contentRect(forFrameRect: nsRect).size
        window.setFrame(nsRect, display: true)
        stepViewport(Vec2(Float(max(1, contentSz.width)), Float(max(1, contentSz.height))), scale)
        if anim.isDone(at: now) {
            frameMove = nil
            if anim.notify { emit(snapped, window: window, superseded: false) }
            return false
        }
        frameMove = .moving(anim, origin: (snapped[0], snapped[1]))
        return true
    }

    /// Snaps a mid-flight window move to its target when painting stops (`stepping.rs:260-267`).
    public func landFrame(window: NSWindow) {
        guard let anim = WindowFrameMove.takeMoving(&frameMove) else { return }
        let nsRect = Self.cocoaFrame(fromTopDown: anim.to, on: window)
        window.setFrame(nsRect, display: true)
        if anim.notify { emit(anim.to, window: window, superseded: false) }
    }
}

/// A new window can fill two drawable slots before WindowServer shows it.
@MainActor
struct MacOSLaunchDrawables {
    private var state = LaunchDrawables.steady

    mutating func cap(_ layer: CAMetalLayer) {
        var latency = layer.maximumDrawableCount - 1
        state = LaunchDrawables.cap(&latency)
        if state.isCapped { layer.maximumDrawableCount = latency + 1 }
    }

    mutating func submitted(to layer: CAMetalLayer, visible: Bool, idle: Bool, at now: CFTimeInterval) {
        guard visible, let latency = state.settle(idle: idle, now: now) else { return }
        layer.maximumDrawableCount = latency + 1
    }
}

/// Pins a `CAMetalLayer`'s contents gravity, color space, present mode, and hidden-drawable
/// shrink/restore (`platform/macos/surface.rs`, `#1427`, `#2087`, `#2251`, `#2684`, `#2687`, `#2773`, `#2838`).
public enum MacOSMetalLayerSurface {
    /// Disables Core Animation implicit animations on resize/backing changes (`#1427`).
    @MainActor
    public static func disableImplicitAnimations(on layer: CALayer) {
        layer.actions = [
            "contentsScale": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "contents": NSNull(),
            "contentsGravity": NSNull(),
            "drawableSize": NSNull(),
        ]
    }

    /// Maps `ResizeAnchor` + flipped superlayer geometry to `CALayerContentsGravity` (`#2703`).
    public static func contentsGravity(for anchor: ResizeAnchor, geometryFlipped: Bool) -> CALayerContentsGravity {
        switch (anchor, geometryFlipped) {
        case (.topLeft, false), (.bottomLeft, true): return .topLeft
        case (.top, false), (.bottom, true): return .top
        case (.topRight, false), (.bottomRight, true): return .topRight
        case (.left, _): return .left
        case (.center, _): return .center
        case (.right, _): return .right
        case (.bottomLeft, false), (.topLeft, true): return .bottomLeft
        case (.bottom, false), (.top, true): return .bottom
        case (.bottomRight, false), (.topRight, true): return .bottomRight
        }
    }

    /// Configures `NSWindow.colorSpace` for sRGB, unmanaged native display, or extended wide color (`#2087`, `#2684`, `#2838`).
    @MainActor
    public static func applyWindowColorSpace(
        window: NSWindow,
        colorSpace: MacColorSpace,
        wideColor: Bool
    ) {
        if wideColor {
            window.colorSpace = .extendedSRGB
            return
        }
        switch colorSpace {
        case .srgb:
            window.colorSpace = .sRGB
        case .unmanaged:
            window.colorSpace = nil
        }
    }

    @MainActor
    public static func pinContentsTopLeft(_ layer: CAMetalLayer) {
        pinContents(layer, colorSpace: .srgb, wideColor: false, anchor: .topLeft)
    }

    /// Match the layer's physical format and transfer to the submitted frame.
    @MainActor
    @discardableResult
    static func applyWideColorLayer(_ layer: CAMetalLayer, srgbBlend: Bool, depth: WideColorDepth = .float16) -> Bool {
        MetalWindowColor(layer, wide: true, srgbBlend: srgbBlend, depth: depth).apply(to: layer)
    }

    @MainActor
    public static func pinContents(
        _ layer: CAMetalLayer,
        colorSpace: MacColorSpace = .srgb,
        wideColor: Bool = false,
        wideColorBlend: WideColorBlend = .linear,
        wideColorDepth: WideColorDepth = .float16,
        anchor: ResizeAnchor = .topLeft
    ) {
        disableImplicitAnimations(on: layer)
        let flipped = layer.contentsAreFlipped()
        layer.contentsGravity = contentsGravity(for: anchor, geometryFlipped: flipped)
        if wideColor {
            applyWideColorLayer(layer, srgbBlend: wideColorBlend == .srgb, depth: wideColorDepth)
        } else {
            layer.wantsExtendedDynamicRangeContent = false
            MetalSurfaceHDR.setEdrMetadata(nil, on: layer)
            switch colorSpace {
            case .srgb:
                if let srgb = CGColorSpace(name: CGColorSpace.sRGB) {
                    layer.colorspace = srgb
                }
            case .unmanaged:
                layer.colorspace = nil
            }
        }
    }

    /// Configures swapchain vsync (`displaySyncEnabled`) and frame latency (`maximumDrawableCount`, `#2251`, `#2773`).
    /// Upstream `platform/macos/surface.rs`: `frameLatency` is clamped to `1...2` where `1` -> 2 drawables and `2` (default) -> 3 drawables.
    @MainActor
    public static func configurePresent(
        _ layer: CAMetalLayer,
        vsync: Bool,
        frameLatency: UInt8
    ) {
        layer.displaySyncEnabled = vsync
        let count = Int(WindowPresentMode.frameLatency(requested: UInt32(frameLatency), macOS: true, fallback: 2)) + 1
        if layer.maximumDrawableCount != count {
            layer.maximumDrawableCount = count
        }
    }

    /// Shrinks a hidden Metal layer's drawable to 1×1 to reclaim compositor IOSurface memory (`#2687`).
    @MainActor
    public static func shrinkForHide(
        layer: CAMetalLayer,
        state: inout HiddenDrawableState
    ) {
        let effects = state.step(.hide)
        if effects.contains(.shrink) {
            layer.drawableSize = CGSize(width: 1, height: 1)
        }
    }

    /// Restores a previously shrunk Metal layer's drawable on wake/show (`#2687`).
    @MainActor
    @discardableResult
    public static func restoreOnWake(
        layer: CAMetalLayer,
        state: inout HiddenDrawableState,
        size: CGSize
    ) -> Bool {
        let effects = state.step(.wake)
        guard effects.contains(.restore) else { return false }
        layer.drawableSize = CGSize(width: max(1, size.width), height: max(1, size.height))
        return true
    }
}

/// Manages `NSWindow.contentAspectRatio` with clean clearing & live-resize restoration (`platform/macos/aspect_ratio.rs`, `#2878`).
@MainActor
public final class MacOSAspectRatio {
    private var desiredRatio: (Float, Float)?
    private nonisolated(unsafe) var tokens: [NSObjectProtocol] = []
    private weak var window: NSWindow?

    public init(window: NSWindow) {
        self.window = window
    }

    private func observeResize(_ window: NSWindow) {
        let center = NotificationCenter.default
        // A delegate can reset the mutually exclusive resize increments
        // before or after a drag. Reapply the latest Tx or handle request.
        for name in [NSWindow.willStartLiveResizeNotification, NSWindow.didEndLiveResizeNotification] {
            tokens.append(center.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let ratio = self.desiredRatio, let win = self.window else { return }
                    Self.apply(ratio, to: win)
                }
            })
        }
    }

    deinit {
        for tok in tokens {
            NotificationCenter.default.removeObserver(tok)
        }
    }

    /// Sets or clears the content aspect ratio `(width, height)`.
    public func set(_ ratio: (Float, Float)?) {
        let sanitized = sanitizeAspectRatio(ratio)
        desiredRatio = sanitized
        guard let window else { return }
        if sanitized != nil && tokens.isEmpty { observeResize(window) }
        Self.apply(sanitized, to: window)
    }

    /// Sets or clears the content aspect ratio from a scalar `width / height`.
    public func set(_ ratio: Float?) {
        set(ratio.map { ($0, 1.0) })
    }

    public static func apply(_ ratio: (Float, Float)?, to window: NSWindow) {
        if let (w, h) = sanitizeAspectRatio(ratio) {
            window.contentAspectRatio = NSSize(width: CGFloat(w), height: CGFloat(h))
        } else {
            // AppKit clears contentAspectRatio by restoring unit contentResizeIncrements.
            window.contentResizeIncrements = NSSize(width: 1.0, height: 1.0)
        }
    }

    public static func apply(_ ratio: Float?, to window: NSWindow) {
        apply(ratio.map { ($0, 1.0) }, to: window)
    }
}

/// Applies macOS represented document URL & dirty dot without filesystem `stat` (`platform/macos/document.rs`, `#2007`).
@MainActor
public enum MacOSDocumentBridge {
    public static func setRepresentedFile(_ path: String?, on window: NSWindow) {
        guard let normalized = normalizeRepresentedFile(path) else {
            window.representedURL = nil
            return
        }
        window.representedURL = URL(
            fileURLWithPath: normalized,
            isDirectory: representedPathIsDir(normalized)
        )
    }

    public static func setDocumentEdited(_ edited: Bool, on window: NSWindow) {
        window.isDocumentEdited = edited
    }
}

/// Applies app-wide and per-window `ColorScheme` appearance on macOS (`platform/macos/appearance.rs`, `#2200`).
@MainActor
public enum MacOSAppearanceBridge {
    private static let cache = MacSystemDarkCache()

    /// A forced NSApplication or NSWindow appearance is independent of the
    /// system preference reported by Cx. Seed the cache before overriding it.
    public static func systemDark(_ app: NSApplication = .shared) -> Bool {
        let live = app.appearance == nil
            ? app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]).map { $0 == .darkAqua }
            : nil
        let defaults = UserDefaults.standard
        let dark = resolveMacOSSystemDark(
            liveAppDark: live,
            defaultsStyle: defaults.string(forKey: "AppleInterfaceStyle"),
            switchesAutomatically: defaults.bool(forKey: "AppleInterfaceStyleSwitchesAutomatically"),
            cachedDark: cache.get()
        )
        return cache.refresh(dark).value
    }

    public static func appearance(for scheme: ColorScheme) -> NSAppearance? {
        switch scheme {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }

    public static func applyApp(_ scheme: ColorScheme, to app: NSApplication = .shared) {
        _ = systemDark(app)
        app.appearance = appearance(for: scheme)
        let isDark = app.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        AppIconRegistry.applyMacOSChoice(darkOverride: isDark)
    }

    public static func applyWindow(_ scheme: ColorScheme, to window: NSWindow) {
        window.appearance = appearance(for: scheme)
    }
}

/// Applies whole-window behind-window translucency materials (`WindowBackdrop`) on macOS.
@MainActor
public enum MacOSBackdropBridge {
    private static let backdropTag = 0x5255_4E45 // 'RUNE'

    public static let supportedBackdrops: Set<WindowBackdrop> = [.none, .blur, .acrylic, .mica, .micaAlt]

    public static func material(for backdrop: WindowBackdrop) -> NSVisualEffectView.Material? {
        switch backdrop {
        case .none: return nil
        case .blur: return .hudWindow
        case .acrylic: return .popover
        case .mica: return .underWindowBackground
        case .micaAlt: return .windowBackground
        }
    }

    @discardableResult
    public static func apply(_ backdrop: WindowBackdrop, to window: NSWindow) -> WindowBackdrop {
        guard let contentView = window.contentView else { return .none }
        let existing = contentView.subviews.first { ($0 as? NSVisualEffectView)?.identifier?.rawValue == "RuneWindowBackdrop" }
        guard let mat = material(for: backdrop) else {
            existing?.removeFromSuperview()
            return .none
        }
        window.isOpaque = false
        window.backgroundColor = .clear
        let effectView: NSVisualEffectView
        if let found = existing as? NSVisualEffectView {
            effectView = found
        } else {
            let v = NSVisualEffectView(frame: contentView.bounds)
            v.identifier = NSUserInterfaceItemIdentifier("RuneWindowBackdrop")
            v.autoresizingMask = [.width, .height]
            v.blendingMode = .behindWindow
            v.state = .followsWindowActiveState
            contentView.addSubview(v, positioned: .below, relativeTo: nil)
            effectView = v
        }
        effectView.material = mat
        return backdrop
    }
}

/// AppleEvent descriptor helpers for incoming macOS get-URL events (`open_url/incoming_tests.rs`).
public enum MacOSAppleEventHelper {
    public static func url(from descriptor: NSAppleEventDescriptor) -> String? {
        descriptor.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue
    }
}
#endif
