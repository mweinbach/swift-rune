import Foundation
import Testing
@testable import Rune

@Suite("Embedded native surfaces and display-link recovery")
struct EmbeddedSurfaceTests {
    private struct State {
        var polls = 0
        var presses = 0
        var opened = 0
        var choices: [String?] = []
        var answers: [String] = []
    }

    private func makeHost(poll: Bool = false) throws -> LayerHost<State> {
        var spec = AppSpec(size: Vec2(80, 60), state: State()) { state, _ in
            el().key("anchor").sizeFull().bg(state.presses == 0 ? .black : .white)
        }
        spec.onKey = { state, event, _ in
            guard event.key == .enter else { return false }
            state.presses += 1
            return true
        }
        if poll { spec.poll = { state, _, _ in state.polls += 1; return false } }
        let config = EmbedHostConfig(initialSize: spec.size)
        #if canImport(Metal) && canImport(QuartzCore)
        return try LayerHost(spec: spec, scale: 1, config: config)
        #else
        return LayerHost(spec: spec, scale: 1, config: config)
        #endif
    }

    @Test func presenterChangesInstallTheCurrentOutlinePolicyBeforeRendering() throws {
        let host = try makeHost()
        let phone = DisplayGpuAdapter(backend: .openGLES, device: "Adreno (TM) 750")
        let desktop = DisplayGpuAdapter(backend: .openGL, device: "Radeon RX")
        final class Presenter {}
        let first = Presenter(), second = Presenter()
        for (target, adapter) in [(first, phone), (second, desktop)] {
            let expected = GpuPresentPolicy.outlineGlidingForAdapter(adapter.tierCandidate)
            host.runtime.setOutlineGliding(!expected)
            let result = host.evaluateFrame(at: 0.1, presenter: target, forceRedraw: false, adapter: adapter) { _ in
                #expect(host.runtime.outlineGliding() == expected)
                #expect(host.runtime.renderTier() == .hardwareGpu)
                return .presented
            }
            #expect(result.drew)
        }
        host.detachSurface()
        #expect(host.runtime.renderTier() == nil)
    }

    @Test func desktopHandlesMustMatchTheOperatingSystemAndProtocol() throws {
        let connection = try #require(OpaquePointer(bitPattern: 0x101))
        let ptr = UnsafeMutableRawPointer(connection)
        let displays: [EmbedDisplayHandle] = [
            .windows, .xlib(display: connection), .xcb(connection: connection), .wayland(display: connection),
        ]
        let windows: [EmbedWindowHandle] = [
            .win32(hwnd: ptr), .xlib(window: 1), .xcb(window: 2), .wayland(surface: connection),
        ]
        let kinds: [EmbedNativeTarget.Kind] = [.win32, .xlib, .xcb, .wayland]
        for platform in [EmbedDesktopPlatform.windows, .unix] {
            for (d, display) in displays.enumerated() {
                for (w, window) in windows.enumerated() {
                    if d == w && (platform == .windows) == (d == 0) {
                        let valid = try EmbedNativeTarget(platform: platform, display: display, window: window)
                        #expect(valid.kind == kinds[d])
                    } else {
                        #expect(throws: EmbedSurfaceError.self) {
                            _ = try EmbedNativeTarget(platform: platform, display: display, window: window)
                        }
                    }
                }
            }
        }
        let win = try EmbedNativeTarget(platform: .windows, display: .windows,
                                        window: .win32(hwnd: ptr, hinstance: ptr))
        #expect(win.window == 0x101)
        #expect(throws: EmbedSurfaceError.self) {
            _ = try EmbedNativeTarget(platform: .windows, display: .windows, window: .win32(hwnd: nil))
        }
        let invalid: [(EmbedDisplayHandle, EmbedWindowHandle)] = [
            (.xlib(display: nil), windows[1]), (displays[1], .xlib(window: 0)),
            (.xcb(connection: nil), windows[2]), (displays[2], .xcb(window: 0)),
            (.wayland(display: nil), windows[3]), (displays[3], .wayland(surface: nil)),
        ]
        for (display, window) in invalid {
            #expect(throws: EmbedSurfaceError.self) {
                _ = try EmbedNativeTarget(platform: .unix, display: display, window: window)
            }
        }
        #expect(throws: EmbedSurfaceError.self) { _ = try EmbedNativeTarget(nativeWindow: nil) }
        #expect(try EmbedNativeTarget(nativeWindow: ptr).kind == .android)
    }

    #if canImport(CRuneGL) && (os(Windows) || os(Linux))
    @Test func invalidDesktopPairDoesNotInitializeTheAppOrDetachTheHost() throws {
        var starts = 0
        let spec = AppSpec(state: 0, setup: { _ in starts += 1 }) { _, _ in el() }
        #expect(throws: EmbedSurfaceError.self) {
            _ = try LayerHost.fromWindowHandle(display: .windows, window: .xlib(window: 0), spec: spec,
                                               state: 1, viewport: Vec2(60, 30), scale: 1)
        }
        #expect(starts == 0)
        let host = try makeHost()
        #expect(throws: EmbedSurfaceError.self) {
            try host.attachWindowHandle(display: .xcb(connection: nil), window: .xcb(window: 5),
                                        viewport: Vec2(60, 30), scale: 1)
        }
        #expect(host.frame(at: 0).drew)
    }
    #endif

    @Test func viewportRoundsAtDeviceScaleAndSanitizesUnsafeDimensions() {
        let size = EmbedViewport(Vec2(17.3, 5000), scale: 2, maxDimension: 4096)
        #expect(!size.suspended)
        #expect(size.width == 35 && size.height == 4096)
        #expect(size.logical == Vec2(17.5, 2048))
        for scale in [Float.infinity, .nan, -.infinity, -1, 0, 0.5] {
            let scaled = EmbedViewport(Vec2(8, 16), scale: scale, maxDimension: 16)
            #expect(scaled.scale == 1 && scaled.logical == Vec2(8, 16))
        }
        for bad in [Float.nan, .infinity, -.infinity, -5, 0] {
            let size = EmbedViewport(Vec2(40, bad), scale: 2, maxDimension: 128)
            #expect(size.suspended && size.height == 1 && size.width == 80)
            #expect(size.logical == Vec2(40, 0.5))
        }
        let tiny = EmbedViewport(Vec2(0.001, 0.001), scale: 2, maxDimension: 0)
        #expect(!tiny.suspended && tiny.width == 1 && tiny.height == 1)
        let overflow = EmbedViewport(Vec2(.greatestFiniteMagnitude, 1), scale: 3, maxDimension: 4096)
        #expect(overflow.width == 4096)
    }

    @Test func deviceCacheReusesCompatibleDevicesAndSurvivesConstructionFailures() throws {
        final class Device {
            var lost = false
            var onDrop: (() -> Void)?
            deinit { onDrop?() }
        }
        let cache = EmbedDeviceCache<Device>()
        var serial = 0
        func acquire(_ supported: Bool = true, fail: Bool = false) throws -> (Device, Int) {
            try cache.acquire(lost: { $0.lost }, reuse: { _ in supported ? 0 : nil }) {
                if fail { throw EmbedSurfaceError("attach failed") }
                serial += 1
                return (Device(), serial)
            }
        }
        var first: Device? = try acquire().0
        #expect(try acquire().0 === first)
        #expect(throws: EmbedSurfaceError.self) { _ = try acquire(false, fail: true) }
        #expect(try acquire().0 === first)
        let next = try acquire(false).0
        #expect(next !== first)
        next.lost = true
        #expect(throws: EmbedSurfaceError.self) { _ = try acquire(fail: true) }
        next.lost = false
        let restored = try acquire().0
        #expect(restored !== next && serial == 3)
        weak var last: Device?
        do {
            let active = try acquire(false).0
            last = active
            active.onDrop = { _ = try? acquire() }
            withExtendedLifetime(active) {}
        }
        #expect(last == nil)
        first = nil
    }

    @Test func idleAndSuspendedLayersSkipAcquisitionAndKeepState() throws {
        let host = try makeHost()
        #expect(host.frame(at: 0).drew)
        #expect(!host.frame(at: 0.1).drew)
        host.resize(viewport: Vec2(0, 92))
        host.update { state, _ in state.presses = 5 }
        var acquires = 0
        func attempt() -> EmbedFrame {
            host.evaluateFrame(at: 0.2, presenter: host, forceRedraw: true) { _ in
                acquires += 1
                return .presented
            }
        }
        #expect(!attempt().drew)
        #expect(acquires == 0)
        #expect(host.runtime.viewport == Vec2(80, 60))
        host.resize(viewport: Vec2(44.4, 20), scale: 2)
        #expect(host.runtime.viewport == Vec2(44.5, 20) && host.runtime.pixelScale == 2)
        #expect(attempt().drew)
        host.detachSurface()
        host.detachSurface()
        host.resize(viewport: Vec2(88, 30))
        #expect(!host.hasSurface)
        #expect(!attempt().drew)
        #expect(acquires == 1 && host.runtime.state.presses == 5)
    }

    @Test func surfaceTimeoutAndOutdatedShareOneRetryBudget() throws {
        let host = try makeHost()
        host.frame(at: 0)
        func miss(_ reason: EmbedSurfaceMissed) -> EmbedFrame {
            host.evaluateFrame(at: 0.1, presenter: host, forceRedraw: true) { _ in .missed(reason) }
        }
        for i in 1..<EmbedSurfaceHealth.maxLostRetries {
            let frame = miss(i.isMultiple(of: 2) ? .outdated : .timeout)
            #expect(!frame.drew && frame.animating)
            #expect(host.surfaceHealth == .retrying(failures: i))
        }
        #expect(!miss(.timeout).animating)
        #expect(!miss(.outdated).animating)
        #expect(host.surfaceHealth == .gaveUp)
        host.resize(viewport: host.runtime.viewport)
        #expect(host.surfaceHealth == .ready)
        #expect(miss(.timeout).animating)
        #expect(host.frame(at: 0.2).drew && host.surfaceHealth == .ready)
        #expect(!miss(.occluded).animating && host.surfaceHealth == .ready)
        #expect(!miss(.unconfigured).animating && host.surfaceHealth == .gaveUp)
    }

    @Test func timeoutDrainsPendingKeysAndRetryPresentsTheirResult() throws {
        let host = try makeHost(poll: true)
        host.frame(at: 0)
        let start = host.runtime.state.polls
        host.update { _, tx in tx.sendKey(KeyEvent(key: .enter)) }
        let missed = host.evaluateFrame(at: 0.01, presenter: host, forceRedraw: false) { _ in .missed(.timeout) }
        #expect(!missed.drew && missed.animating)
        // The missed frame polls once before input and once after the handler.
        // A successful retry runs a fresh poll without replaying the key.
        #expect(host.runtime.state.polls == start + 2)
        #expect(host.runtime.state.presses == 1)
        #expect(host.frame(at: 0.02).drew)
        #expect(host.runtime.state.presses == 1 && host.runtime.state.polls == start + 3)
        #expect(host.surfaceHealth == .ready)
    }

    @Test func reacquisitionFailureAfterBlendChangeDoesNotPollTwice() throws {
        let host = try makeHost(poll: true)
        host.frame(at: 0)
        let start = host.runtime.state.polls
        host.update { _, tx in tx.setSrgbBlend(false) }
        let missed = host.evaluateFrame(at: 0.1, presenter: host, forceRedraw: true) { _ in
            _ = host.runtime.frame(at: 0.1)
            return .missed(.timeout, stepped: true)
        }
        #expect(!missed.drew && missed.animating)
        #expect(host.runtime.state.polls == start + 1)
        #expect(!host.runtime.srgbBlend)
        #expect(host.frame(at: 0.2).drew)
        #expect(host.runtime.state.polls == start + 2 && host.surfaceHealth == .ready)
    }

    @Test func popupFallbackReceivesRequestsOnceAndClearingItCancelsFutureMenus() throws {
        let host = try makeHost()
        let rt = host.runtime
        rt.setInWindowPopupMenus()
        rt.setOnPopupMenu { state, _, _ in state.opened += 1 }
        host.frame(at: 0)
        func request() {
            host.update { _, tx in
                tx.popupMenu(PopupMenu().item("copy", "Copy"), at: "anchor") { (state: inout State, picked, _) in
                    state.choices.append(picked)
                }
            }
        }
        request()
        host.frame(at: 0.1)
        host.frame(at: 0.2)
        #expect(rt.state.opened == 1 && rt.state.choices.isEmpty)
        host.update { _, tx in tx.resolvePopupMenu("copy") }
        host.frame(at: 0.3)
        #expect(rt.state.choices == ["copy"])
        rt.setOnPopupMenu(nil)
        request()
        host.frame(at: 0.4)
        #expect(rt.state.opened == 1 && rt.state.choices == ["copy", nil])
    }

    @Test func discardedShellWorkKeepsHapticsTimersAndExplicitClipboard() throws {
        let host = try makeHost()
        let memory = Clipboard.memory()
        host.runtime.useClipboard(memory)
        host.withSystemClipboard()
        #expect(host.runtime.boundClipboard === memory)
        host.frame(at: 0)
        host.runtime.update(at: 0) { _, tx in
            tx.wakeAfter(3)
            tx.haptic(.selection)
            tx.haptic(.selection)
            tx.requestUserClose()
            tx.setWindowOpacity(0.2)
            tx.closeWindow()
            tx.toggleMaximized()
            tx.quit()
        }
        // Anchor the wake to this update. Otherwise relative delays start
        // at the first frame that promotes them into the timer queue.
        host.runtime.schedulePendingWakes(from: 0)
        let result = host.frame(at: 0.1)
        #expect(!host.runtime.quitRequested && !host.runtime.closeWindowRequested)
        #expect(!host.runtime.takeUserCloseRequest())
        #expect(!host.runtime.toggleMaximizedRequested && host.runtime.takeWindowOpacityRequest() == nil)
        #expect(host.takeHaptics() == [.selection])
        #expect(host.takeHaptics().isEmpty)
        #expect(abs((result.wakeAfterSecs ?? 0) - 2.9) < 0.001)
        host.trimMemory(all: true)
        #expect(host.frame(at: 0.2).drew)
    }

    @Test func fileDialogIsRefusedOnceAndTheAnswerIsDeliveredOnTheNextStep() throws {
        let host = try makeHost()
        host.frame(at: 0)
        host.update { _, tx in
            tx.openFile(FileDialogOptions()) { (state: inout State, result, _) in
                if case .failure(let error) = result { state.answers.append(error.description) }
            }
        }
        #expect(host.frame(at: 0.1).animating)
        #expect(host.runtime.state.answers.isEmpty)
        host.frame(at: 0.2)
        host.frame(at: 0.3)
        #expect(host.runtime.state.answers == ["native file dialogs are unsupported in embedded views"])
    }
}
