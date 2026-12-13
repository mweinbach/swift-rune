import Foundation
import Testing
@testable import Rune
#if os(Linux)
import CRuneLinux
#endif

@Suite("Native popup state and serials")
struct PopupStateTests {
    let id = PopupId(raw: 5)
    let rect = MotionRect.fromXYWH(11, 22, 120, 60)

    @Test func serialWrapRejectionAndFocusGenerations() throws {
        var serials = PopupSerialTracker()
        let first = serials.record(seat: 2, serial: .max, kind: .pointer)
        let wrapped = serials.record(seat: 2, serial: 0, kind: .touch)
        #expect(serials.latest == wrapped)
        #expect(serials.isValid(first))
        serials.reject(first)
        #expect(!serials.isValid(first))
        #expect(serials.latest == wrapped)
        let other = serials.record(seat: 1, serial: .max, kind: .pointer)
        #expect(serials.isValid(other))
        #expect(!serials.isValid(first))
        serials.invalidate()
        #expect(!serials.isValid(other))
        #expect(!serials.isValid(wrapped))
        #expect(serials.latest == nil)
        let fresh = serials.record(seat: 2, serial: .max, kind: .keyboard)
        #expect(serials.latest == fresh)
        let otherSeat = serials.record(seat: 3, serial: 55, kind: .touch)
        serials.invalidateSeat(2)
        #expect(!serials.isValid(fresh))
        #expect(!serials.isValid(otherSeat))
        #expect(serials.latest == nil)
        let reused = serials.record(seat: 2, serial: .max, kind: .keyboard)
        #expect(serials.latest == reused)
        #expect(!serials.isValid(fresh))
        #expect(fresh.generation != first.generation)
    }

    @Test func grabRequiresMappedGrabChainAndFreshSeat() throws {
        var spec = PopupSpec(.below(rect, size: Vec2(60, 24)), parent: id)
        var serials = PopupSerialTracker()
        spec.grab = .requireGrab
        #expect(throws: PopupFallbackReason.missingSerial) {
            try serials.resolve(spec, parentGrabbed: true, topmost: id)
        }
        let serial = serials.record(seat: 1, serial: 99, kind: .keyboard)
        spec.triggerSerial = serial
        #expect(try serials.resolve(spec, parentGrabbed: true, topmost: id) == serial)
        #expect(throws: PopupFallbackReason.parentNotGrabbed) {
            try serials.resolve(spec, parentGrabbed: false, topmost: id)
        }
        #expect(throws: PopupFallbackReason.grabNotTopmost) {
            try serials.resolve(spec, parentGrabbed: true, topmost: PopupId(raw: 9))
        }
        serials.reject(serial)
        #expect(throws: PopupFallbackReason.staleSerial) {
            try serials.resolve(spec, parentGrabbed: true, topmost: id)
        }
        spec.grab = .preferGrab
        #expect(try serials.resolve(spec, parentGrabbed: true, topmost: id) == nil)
    }

    @Test func configureIsInvisibleUntilMatchingSubmissionAndToken() {
        var state = PopupState(id: id, parent: nil, scale: .nan, grab: nil)
        #expect(state.phase == .pendingConfigure)
        #expect(state.scaleFactor == 1)
        state.configure(rect: rect, scale: 1.5, serial: 7)
        #expect(state.phase == .pendingCommit)
        #expect(!state.isMapped)
        #expect(state.commit(serial: 6) == nil)
        #expect(state.commit(serial: 7) == .placed(id: id, rect: rect, scaleFactor: 1.5, configureSerial: 7))
        #expect(state.isMapped)
        #expect(state.commit(serial: 7) == nil)
        state.requestReposition(token: 31)
        state.requestReposition(token: 32)
        state.rejectReposition()
        #expect(state.repositionToken == 31)
        state.acknowledge(token: 32)
        let reactive = rect.translated(Vec2(4, 0))
        state.configure(rect: reactive, scale: 2, serial: 8)
        #expect(state.rect == rect)
        #expect(state.commit(serial: 8) == .placed(id: id, rect: reactive, scaleFactor: 2, configureSerial: 8))
        #expect(state.phase == .repositioning)
        state.acknowledge(token: 31)
        state.configure(rect: rect, scale: 2, serial: 9)
        #expect(state.commit(serial: 9) == .repositioned(id: id, token: 31, rect: rect,
                                                         scaleFactor: 2, configureSerial: 9))
        #expect(state.phase == .mapped)
        #expect(state.repositionToken == nil)
    }

    @Test func earlyDoneRejectsGrabAndWaitsForChildren() {
        let grab = PopupSerial(seat: 1, serial: 0, generation: 5, kind: .pointer)
        var state = PopupState(id: id, parent: nil, scale: 1, grab: grab)
        state.configure(rect: rect, scale: 1, serial: 14)
        state.beginDismiss(.compositorDone, children: 2)
        #expect(!state.isOpen)
        #expect(state.triggerSerial == grab)
        #expect(state.phase == .dismissing(.grabRejected, children: 2))
        #expect(state.commit(serial: 14) == nil)
        #expect(state.destroyed() == nil)
        state.childDismissed()
        #expect(state.destroyed() == nil)
        state.childDismissed()
        #expect(state.destroyed() == .grabRejected)
        #expect(state.destroyed() == nil)
    }

    @Test func transientAcquireRetryIsBoundedAndResetsOnProgress() throws {
        var retry = PopupFrameRetry.idle
        var time = 10.0
        for interval in [0.008, 0.016, 0.032, 0.064, 0.128, 0.25, 0.25, 0.25] {
            let scheduled = retry.deadline(at: time, retryable: true)
            let due = try #require(scheduled)
            #expect(abs(due - time - interval) < 1e-10)
            #expect(retry.deadline(at: time + 0.001, retryable: true) == due)
            time = due
        }
        #expect(retry.deadline(at: time, retryable: true) == nil)
        #expect(retry == .exhausted)
        #expect(retry.deadline(at: time + 10, retryable: false) == nil)
        #expect(retry == .idle)
        #expect(retry.deadline(at: .infinity, retryable: true) == nil)
    }

    @Test func mixedDpiWorkAreaPreservesParentLocalRect() {
        let placement = PopupPlacement.below(.fromXYWH(0, 0, 20, 10), size: Vec2(256, 90), gap: 4)
        let geometry = PopupDesktopGeometry(placement, parent: .init(-1080, -900), workMin: .init(-1440, -1200),
                                            workMax: .init(0, 0), scale: 1.5)
        #expect(geometry.origin == SIMD2(-1080, -879))
        #expect(geometry.size == SIMD2(384, 135))
        #expect(geometry.rect == .fromXYWH(0, 14, 256, 90))
        let probe = PopupDesktopGeometry.probe(parent: .init(.min, .max),
                                                anchor: .fromXYWH(-1e16, 1e16, 2, 2), scale: 2)
        #expect(probe == SIMD2<Int32>(.min, .max))
    }
}

@MainActor
private final class TestPopup: PopupNativeSurface {
    let runtimeObject: AnyObject
    let grabAttached: Bool
    var hasKeyboardFocus: Bool
    var needsFrame = false
    var needsRetry = false
    var configuration: PopupConfiguration
    var failure: PopupFallbackReason?
    var closed = false
    var restores = 0
    let display: () -> Void

    init<State>(_ spec: PopupSpec, grab: PopupSerial?, content: AppSpec<State>) {
        let size = spec.placement.size
        let rect = spec.placement.resolveInBounds(.fromXYWH(0, 0, 1600, 900)).rect
        configuration = PopupConfiguration(rect: rect, scale: 2, serial: 1)
        grabAttached = grab != nil
        hasKeyboardFocus = grab != nil
        let runtime = Runtime(state: content.makeState(), viewport: size, pixelScale: 2, view: content.view)
        runtimeObject = runtime
        display = { _ = runtime.frame(at: 0) }
    }

    func show() throws { try render() }
    func render() throws {
        if let failure { throw failure }
        needsFrame = false
        display()
    }
    func requestFrame() { needsFrame = true }
    func setVirtualFocus(_ focused: Bool) { hasKeyboardFocus = focused }
    func restoreOwnerFocus() { restores += 1 }
    func reposition(_ placement: PopupPlacement, token: UInt32) throws -> PopupConfiguration? {
        if let failure { throw failure }
        configuration.serial &+= 1
        configuration.rect = placement.resolveInBounds(.fromXYWH(0, 0, 1600, 900)).rect
        return configuration
    }
    func updateEnvironment(dark: Bool?, srgbBlend: Bool?) { requestFrame() }
    func close() { closed = true }
}

@MainActor
private final class TestPopupFactory: PopupSurfaceFactory {
    var failure: PopupFallbackReason?
    func make<State>(host: PopupHost, id: PopupId, spec: PopupSpec, grab: PopupSerial?,
                     content: AppSpec<State>) throws -> any PopupNativeSurface {
        let popup = TestPopup(spec, grab: grab, content: content)
        popup.failure = failure
        return popup
    }
}

@Suite("Retained native popup host")
@MainActor
struct PopupHostTests {
    private let placement = PopupPlacement.atPoint(Vec2(10, 12), size: Vec2(80, 60))

    private func makeHost() -> PopupHost {
        PopupHost(parent: WindowHandle(key: "owner"), factory: TestPopupFactory())
    }

    @Test func unboundHostCanBeAttachedAndCleared() {
        let host = PopupHost()
        #expect(host.parentWindow == nil)
        #expect(!host.isNativeSupported)
        #expect(host.open(PopupSpec(placement)) == .fallbackInWindow(.parentWindowUnavailable))
        let handle = WindowHandle(key: "window")
        host.bindWindow(handle)
        #expect(host.parentWindow === handle)
        host.setWaker(Waker())
        host.clearWaker()
    }

    @Test func retainedRuntimeReceivesActualGeometryAndQueuesActions() throws {
        let host = makeHost()
        var observed: PopupContext?
        let outcome = host.openInteractive(PopupSpec(placement)) { context in
            observed = context
            return el().size(context.rect.width, context.rect.height)
        }
        let id = try #require(outcome.handle?.id)
        let context = try #require(observed)
        #expect(context.rect == host.configuredRect(id))
        #expect(context.scaleFactor == 2)
        #expect(context.popupId == id)
        let sender = try #require(host.actionSender(id))
        context.emit("first")
        for i in 0..<256 { sender.emit("select", payload: String(i)) }
        #expect(host.hasPendingActions)
        let actions = host.drainActions()
        #expect(actions.count == 256)
        #expect(actions.first == PopupAction(popupId: id, id: "select", payload: "0"))
        #expect(actions.last == PopupAction(popupId: id, id: "select", payload: "255"))
        #expect(!host.hasPendingActions)
        host.dismiss(id)
        #expect(host.actionSender(id) == nil)
        sender.emit("late")
        #expect(host.drainActions() == [PopupAction(popupId: id, id: "late")])
    }

    @Test func typedStateIsUpdatedOnlyOnMatchingRuntime() throws {
        let host = makeHost()
        var observed = -1
        let result = host.openStateful(PopupSpec(placement), makeState: { _ in 3 }) { count, _ in
            observed = count
            return el()
        }
        let id = try #require(result.handle?.id)
        #expect(observed == 3)
        #expect(!host.updatePopupState(id) { (value: inout Bool) in value = true })
        #expect(host.updatePopupState(id) { (value: inout Int) in value += 7 })
        #expect(host.hasPendingFrames)
        try host.renderPopup(id)
        #expect(observed == 10)
        #expect(!host.hasPendingFrames)
        host.handleParentClosed()
        #expect(!host.hasLivePopups)
        #expect(!host.updatePopupState(id) { (value: inout Int) in value += 1 })
    }

    @Test func macPopupCommandsTypeaheadAndPhysicalFallback() {
        func key(_ code: UInt16, _ text: String? = nil, _ base: String? = nil, cmd: Bool = false) -> MacPopupKeyboard {
            MacPopupKeyboard(code: code, characters: text, unmodified: base, mods: Mods(cmd: cmd, logo: cmd))
        }
        let cases: [(UInt16, Key, PhysicalKeyCode)] = [
            (126, .arrowUp, .arrowUp), (125, .arrowDown, .arrowDown), (124, .arrowRight, .arrowRight),
            (123, .arrowLeft, .arrowLeft), (36, .enter, .enter), (76, .enter, .numpadEnter),
            (49, .space, .space), (53, .escape, .escape), (48, .tab, .tab)
        ]
        for (code, named, physical) in cases {
            let event = key(code, "\u{f701}")
            #expect(event.key == named)
            #expect(event.physical == physical)
            #expect(!event.passToApplication)
        }
        #expect(key(49, "\u{a0}").key == .text("\u{a0}"))
        #expect(key(0, "Ä", "a").key == .text("Ä"))
        #expect(key(0, "\u{1}", "a").key == .text("a"))
        #expect(key(0, nil, "A", cmd: true).key == .command("a"))
        #expect(key(0, "q", "a\u{301}", cmd: true).key == .command("a"))
        #expect(key(0, "q", "Ä", cmd: true).key == .command("Ä"))
        #expect(key(65535, "q", "ab", cmd: true).key == .text("q"))
        #expect(key(2).key == .text("d"))
        #expect(key(65535, "\u{f715}").passToApplication)
        #expect(!key(65535, "한글").passToApplication)
        for code: UInt16 in [12, 4, 46, 50, 48] {
            #expect(key(code, cmd: true).passToApplication)
            #expect(!key(code).passToApplication)
        }
        for code: UInt16 in [0, 6, 7, 8, 9] {
            #expect(!key(code, cmd: true).passToApplication)
        }
    }

    @Test func macPopupVirtualFocusRoutesKeysToTheLivePanelRuntime() throws {
        let host = makeHost()
        var options = PopupSpec(placement)
        options.grab = .requireGrab
        host.recordInputSerial(seat: 1, serial: 14, kind: .keyboard)
        let result = host.openStateful(options, makeState: { _ in [Key]() }) { _, _ in
            el().key("filter").size(70, 40).focusable().onKey { keys, event, _ in
                keys.append(event.key)
                return true
            }
        }
        let id = try #require(result.handle?.id)
        let rt = try #require(host.keyboardTarget?.runtimeObject as? Runtime<[Key]>)
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.1))
        for (index, code) in ([125, 126, 36, 49, 0] as [UInt16]).enumerated() {
            let panelKey = MacPopupKeyboard(code: code, characters: nil, unmodified: nil, mods: Mods())
            let key = try #require(panelKey.key)
            let accepted = rt.keyDown(KeyEvent(key: key, mods: panelKey.mods), at: 0.2 + Double(index) / 10)
            #expect(accepted)
        }
        #expect(rt.state == [.arrowDown, .arrowUp, .enter, .space, .text("a")])
        #expect(host.handleEscape())
        #expect(host.takeNotifications().contains(.dismissed(id: id, reason: .escape)))
    }

    @Test func macUngrabbedClickFocusAndPassivePopupDoNotRequireAKeyWindow() throws {
        let host = makeHost()
        var options = PopupSpec(placement)
        options.passive = true
        let tooltip = try #require(host.open(options).handle?.id)
        #expect(host.keyboardTarget == nil)
        #expect(!host.handleEscape())
        host.dismiss(tooltip)
        options.passive = false
        let first = try #require(host.open(options).handle?.id)
        #expect(host.keyboardTarget == nil)
        host.pointerButton(first, seat: 1, serial: 80, pressed: true, point: .zero)
        #expect(host.state(first)?.holdsKeyboardFocus == true)
        host.pointerButton(first, seat: 1, serial: 81, pressed: false, point: .zero)
        #expect(host.keyboardTarget === host.surface(first))
        #expect(host.handleEscape())
        #expect(host.keyboardTarget == nil)
        #expect(host.takeParentFocusRestore())
        let second = try #require(host.open(options).handle?.id)
        #expect(host.keyboardTarget == nil)
        #expect(host.handleEscape())
        #expect(host.state(second) == nil)
    }

    @Test func parentPressHitsDeepestPopupAndRestoresFocusOnce() throws {
        let host = makeHost()
        var spec = PopupSpec(placement)
        spec.grab = .requireGrab
        host.recordInputSerial(seat: 1, serial: 42, kind: .pointer)
        let root = try #require(host.open(spec).handle?.id)
        spec.parent = root
        let child = try #require(host.open(spec).handle?.id)
        #expect(host.rootRelativeRect(child) == .fromXYWH(20, 24, 80, 60))
        #expect(host.children(of: root) == [child])
        #expect(host.ownsKeyboardFocus)
        #expect(host.state(root)?.holdsKeyboardFocus == false)
        host.handleParentFocusChanged(false)
        #expect(host.liveIds == [root, child])
        host.handleParentPointerPress(at: Vec2(21, 25))
        #expect(host.liveIds == [root, child])
        host.handleParentPointerPress(at: Vec2(11, 13))
        #expect(host.liveIds == [root])
        #expect(host.state(root)?.holdsKeyboardFocus == true)
        #expect(!host.takeParentFocusRestore())
        #expect(host.handleEscape())
        #expect(!host.handleEscape())
        #expect(host.takeParentFocusRestore())
        #expect(!host.takeParentFocusRestore())
        let events = host.takeNotifications()
        #expect(events.contains(.dismissed(id: child, reason: .outsideClick)))
        #expect(events.contains(.dismissed(id: root, reason: .escape)))
        #expect(events.last == .restoreParentFocus)
    }

    @Test func descendantCallbacksRunAfterNativeCloseAndCanReopen() throws {
        let host = makeHost()
        let root = try #require(host.open(PopupSpec(placement)).handle?.id)
        let child = try #require(host.open(PopupSpec(placement, parent: root)).handle?.id)
        let oldRoot = try #require(host.surface(root) as? TestPopup)
        let oldChild = try #require(host.surface(child) as? TestPopup)
        var events: [PopupId] = []
        host.onDismiss = { [weak host] id, _ in
            #expect(oldRoot.closed && oldChild.closed)
            events.append(id)
            host?.dismiss(root)
            if id == root { _ = host?.open(PopupSpec(placement)) }
        }
        host.dismiss(root)
        #expect(events == [child, root])
        #expect(host.liveIds.count == 1)
        #expect(host.liveIds.first != root)
        host.onDismiss = nil
        host.bindWindow(WindowHandle(key: "next"))
        #expect(!host.hasLivePopups)
    }

    @Test func failuresPreserveLastCommittedGeometryAndNotifyBeforeClose() throws {
        let host = makeHost()
        let id = try #require(host.open(PopupSpec(placement)).handle?.id)
        let surface = try #require(host.surface(id) as? TestPopup)
        let old = host.configuredRect(id)
        surface.failure = .repositionUnsupported
        #expect(throws: PopupFallbackReason.repositionUnsupported) {
            try host.reposition(id, placement: .atPoint(.zero, size: Vec2(50, 30)))
        }
        #expect(host.configuredRect(id) == old)
        #expect(host.state(id)?.repositionToken == nil)
        #expect(host.takeNotifications().last == .repositionUnsupported(id: id))
        surface.failure = .surfaceFailed
        #expect(throws: PopupFallbackReason.surfaceFailed) { try host.renderPopup(id) }
        #expect(host.takeNotifications() == [.fallbackRequired(id: id, reason: .surfaceFailed),
                                             .dismissed(id: id, reason: .surfaceFailed)])
        #expect(surface.closed)
        #expect(!host.hasLivePopups)
    }

    @Test func boundedNotificationsProtectDismissalsAndRepositionTokens() throws {
        let host = makeHost()
        let id = try #require(host.open(PopupSpec(placement)).handle?.id)
        let token = try host.reposition(id, placement: .atPoint(.zero, size: Vec2(70, 50)))
        for _ in 0..<400 { host.pointerButton(id, seat: 1, serial: 10, pressed: false, point: .zero) }
        host.dismiss(id)
        let events = host.takeNotifications()
        #expect(events.count == PopupHost.maxNotifications)
        #expect(events.first == .repositioned(id: id, token: token, rect: .fromXYWH(0, 0, 70, 50),
                                             scaleFactor: 2, configureSerial: 2))
        #expect(events.last == .dismissed(id: id, reason: .programmatic))
    }
}

#if os(Linux) || os(Windows) || os(macOS)
@Suite("Native popup windows", .serialized)
@MainActor
struct NativePopupWindowTests {
    #if os(Linux)
    @Test func waylandPositionerPreservesV3HintsAndPointAnchors() {
        var placement = PopupPlacement.atPoint(Vec2(40, 26), size: Vec2(51.5, 19.49))
        placement.anchor = .topRight
        placement.gravity = .bottomLeft
        placement.reactive = true
        placement.constraints = [.resizeX, .flipY]
        placement.parentSize = Vec2(300, 140)
        placement.parentConfigureSerial = 0
        let positioner = LinuxPopupGeometry.positioner(placement, scale: 1.25)
        #expect(positioner.anchor == 7)
        #expect(positioner.gravity == 6)
        #expect(positioner.anchorWidth == 0 && positioner.anchorHeight == 0)
        #expect(positioner.width == 52 && positioner.height == 19)
        #expect(positioner.constraints == 24)
        #expect(positioner.scale == 1.25)
        #expect(positioner.parentWidth == 300 && positioner.parentHeight == 140)
        #expect(positioner.reactive && positioner.hasParentSerial && positioner.parentSerial == 0)
    }
    #endif

    // Runs on the normal SDL/AppKit/Win32 event loop, including a compositor configure
    // roundtrip when the runner uses Wayland. Do not require a display on headless CI.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func nestedPopupRepositionsThenReleasesWithItsParent() throws {
        let app = App(title: "Popup owner", size: Vec2(520, 350), state: 0) { _, _ in
            el().sizeFull().bg(.black)
        }.windowOptions(WindowOptions(borderless: true))
        let appHandle = app.handle()
        let host = PopupHost()
        let size = Vec2(120, 76)
        var contexts: [PopupContext] = []
        var active: PopupId?
        var token: UInt32?
        var done = false
        var failure: PopupFallbackReason?
        var stillVisible: PopupId?
        let window = AppWindowSpec.fromApp("owner", app).onReady { parent in
            host.bindWindow(parent)
            #expect(host.isNativeSupported)
            let root = host.openInteractive(PopupSpec(.below(.fromXYWH(40, 40, 30, 20), size: size))) { context in
                contexts.append(context)
                return el().sizeFull().bg(.white)
            }
            guard let id = root.handle?.id else {
                failure = root.fallbackReason
                appHandle.quit()
                return
            }
            active = id
            #expect(host.state(id)?.isMapped == true)
            var spec = PopupSpec(.rightOf(.fromXYWH(10, 15, 25, 14), size: Vec2(56, 30)), parent: id)
            spec.passive = true
            let child = host.openWith(spec) { _, _ in el().sizeFull().bg(.white) }
            guard let childID = child.handle?.id else {
                failure = child.fallbackReason
                appHandle.quit()
                return
            }
            #expect(host.children(of: id) == [childID])
            #expect(host.rootRelativeRect(childID) != nil)
            host.dismiss(childID)
            do {
                token = try host.reposition(id, placement: .below(.fromXYWH(60, 50, 30, 20), size: size))
            } catch {
                Issue.record(error)
                appHandle.quit()
            }
            appHandle.update { state, _ in state += 1 }
        }.onFrameDrawn { _ in
            guard let id = active, let token, !done else { return }
            for event in host.pollEvents() {
                if case .repositioned(let eventID, let value, let rect, _, _) = event,
                   eventID == id, value == token {
                    #expect(rect == host.configuredRect(id))
                    #expect(contexts.last?.rect == rect)
                    #expect(contexts.count >= 2)
                    done = true
                    stillVisible = host.liveIds.first
                    appHandle.quit()
                    return
                }
            }
            appHandle.update { state, _ in state += 1 }
        }
        let watchdog = DispatchWorkItem { appHandle.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 12, execute: watchdog)
        defer { watchdog.cancel() }
        try RuneMultiWindow.runWindows([window.boxed()], arguments: [])
        #expect(failure == nil)
        #expect(done)
        #expect(stillVisible != nil && stillVisible == active)
        #expect(!host.hasLivePopups)
    }
}
#endif
