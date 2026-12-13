import Foundation
import Testing
@testable import Rune
@testable import RuneEmbedWindow
@testable import RuneMenuRepeatProfile
@testable import RunePopupHost

@MainActor
@Suite("Standalone native host examples", .serialized)
struct NativeHostExampleTests {
    private typealias Popup = RunePopupHostApp
    private typealias Embed = RuneEmbedWindowApp
    private typealias Profile = RuneMenuRepeatProfileApp

    @Test func unboundPopupResolvesInsideItsWindowAndKeepsTheSelection() throws {
        let runtime = Popup.makeApp().makeRuntime(pixelScale: 1)
        _ = runtime.frame(at: 0)
        try click("Toggle menu", in: runtime, at: 0.05)
        let bounds = try #require(runtime.state.fallback)
        #expect(bounds == .fromXYWH(24, 102, 200, 148))
        #expect(runtime.state.status.hasPrefix("FallbackInWindow"))
        let status = try #require(runtime.element(byKey: "status")?.rect)
        #expect(status[1] >= bounds.bottom && status[1] + status[3] <= Popup.size.y)
        try click("Reposition", in: runtime, at: 0.3)
        let flipped = try #require(runtime.state.fallback)
        #expect(runtime.state.flipped)
        #expect(flipped.x >= 0 && flipped.y >= 0)
        #expect(flipped.right <= Popup.size.x && flipped.bottom <= Popup.size.y)
        try click("Copy", in: runtime, at: 0.6)
        #expect(runtime.state.status == "Picked (fallback): Copy")
        #expect(runtime.state.fallback == nil)
        #expect(runtime.element(byKey: "fallback") == nil)
    }

    private func click<State>(_ key: String, in runtime: Runtime<State>, at time: Double) throws {
        let rect = try #require(runtime.element(byKey: key)?.rect)
        let point = Vec2(rect[0] + rect[2] / 2, rect[1] + rect[3] / 2)
        runtime.pointerMove(to: point, at: time)
        runtime.pointerDown(at: point, at: time + 0.01)
        runtime.pointerUp(at: point, at: time + 0.02)
        _ = runtime.frame(at: time + 0.1)
    }

    @Test func popupKeysWrapAndActionsCarryTheirSource() throws {
        let id = PopupId(raw: 7)
        let queue = PopupActionQueue()
        let state = Popup.MenuState(sender: PopupActionSender(popupId: id, queue: queue))
        let runtime = Runtime(state: state, viewport: Vec2(200, 148), pixelScale: 1) { menu, _ in
            Popup.rootMenu(menu)
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.keyDown(KeyEvent(key: .arrowUp), at: 0.05))
        #expect(runtime.state.selected == 5)
        #expect(runtime.keyDown(KeyEvent(key: .arrowDown), at: 0.1))
        #expect(runtime.state.selected == 0)
        _ = runtime.keyDown(KeyEvent(key: .arrowUp), at: 0.15)
        _ = runtime.keyDown(KeyEvent(key: .arrowUp), at: 0.2)
        #expect(runtime.keyDown(KeyEvent(key: .arrowRight), at: 0.25))
        #expect(queue.drain() == [PopupAction(popupId: id, id: "open-submenu")])
        #expect(runtime.keyDown(KeyEvent(key: .enter), at: 0.3))
        #expect(queue.drain() == [PopupAction(popupId: id, id: "open-submenu")])
        _ = runtime.keyDown(KeyEvent(key: .arrowUp), at: 0.35)
        #expect(runtime.keyDown(KeyEvent(key: .text(" ")), at: 0.4))
        #expect(queue.drain() == [PopupAction(popupId: id, id: "pick", payload: "Duplicate")])
    }

    @Test func popupSurfaceFailureRetainsFallbackAndRestoresFocus() throws {
        var state = Popup.State()
        let id = PopupId(raw: 1)
        state.root = PopupHandle(id: id, parent: nil, grabAttached: true, scaleFactor: 2)
        state.handle(.fallbackRequired(id: id, reason: .surfaceFailed))
        state.handle(.dismissed(id: id, reason: .surfaceFailed))
        state.handle(.restoreParentFocus)
        #expect(state.fallback != nil && state.root == nil)
        #expect(state.focusRestores == 1)
        #expect(state.status == "Surface fallback: surfaceFailed")
        state.toggleRoot()
        #expect(state.fallback == nil)
        state.toggleNested()
        #expect(state.status == "Open root native popup first")
    }

    @Test func embeddedInputUsesLogicalPointsAndIndependentWheelUnits() throws {
        let spec = Embed.spec()
        let config = EmbedHostConfig(initialSize: spec.size)
        #if canImport(Metal) && canImport(QuartzCore)
        let host = try LayerHost(spec: spec, scale: 2, config: config)
        #else
        let host = LayerHost(spec: spec, scale: 2, config: config)
        #endif
        let driver = Embed.Driver(host, scale: 2)
        _ = host.runtime.frame(at: 0)
        let button = try #require(host.runtime.element(byKey: "button")?.rect)
        #expect(button[2] == 240 && button[3] == 56)
        let point = Vec2(button[0] + 120, button[1] + 28)
        driver.move(pixels: Vec2(point.x * 2, point.y * 2), at: 0.01)
        #expect(driver.cursor == point)
        driver.press(true, at: 0.02)
        driver.press(false, at: 0.03)
        driver.wheel(2, pixels: false, at: 0.04)
        driver.wheel(-17, pixels: true, at: 0.05)
        _ = host.runtime.frame(at: 0.1)
        #expect(host.runtime.state == Embed.State(presses: 1, scroll: 55.5))
        driver.resize(pixels: Vec2(900, 600), scale: 1.5)
        _ = host.runtime.frame(at: 0.2)
        #expect(host.runtime.viewport == Vec2(600, 400))
        #expect(host.runtime.pixelScale == 1.5)
    }

    @Test func heldOptionDownPrefersAppKeysToTheGoMenu() throws {
        let app = Profile.makeApp()
        let item = try #require(app.menuItems.first)
        #expect(item.title == "Next session" && item.location == .named("Go"))
        #expect(item.keyEquivalent == "alt+down" && item.keysFirst)
        let runtime = app.makeRuntime(pixelScale: 1)
        _ = runtime.frame(at: 0)
        let event = KeyEvent(key: .arrowDown, mods: Mods(alt: true))
        for index in 0..<Profile.sampleCount {
            #expect(runtime.keyDown(event, isRepeat: index > 0, at: Double(index + 1) / 100))
        }
        #expect(runtime.state == Profile.State(keys: 30, repeats: 29, menu: 0))
        _ = runtime.keyDown(KeyEvent(key: .arrowDown), at: 0.4)
        #expect(runtime.state.keys == 30)
    }

    #if os(Linux)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func embeddedWindowPresentsAndContinuesAfterInput() throws {
        var frames = 0
        try Embed.runLinux { driver in
            frames += 1
            #expect(driver.ui.hasSurface)
            #expect(driver.ui.lastPresentationError == nil)
            if frames == 1 {
                let button = try #require(driver.ui.runtime.element(byKey: "button")?.rect)
                driver.move(to: Vec2(button[0] + 20, button[1] + 20), at: 0.001)
                driver.press(true, at: 0.002)
                driver.press(false, at: 0.003)
                driver.wheel(1, pixels: false, at: 0.004)
                return false
            }
            #expect(driver.ui.runtime.state == Embed.State(presses: 1, scroll: 32))
            return true
        }
        #expect(frames == 2)
    }
    #endif

    #if os(Linux) || os(Windows) || os(macOS)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func nativePopupActionOpensThenDismissesItsSubmenu() throws {
        let app = Popup.makeApp()
        let handle = app.handle()
        var picked = false
        let watcher = DispatchWorkItem { handle.quit() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: watcher)
        defer { watcher.cancel() }
        let window = AppWindowSpec.fromApp("popup", app).onReady { parent in
            handle.update { state, tx in
                defer { handle.quit() }
                #expect(state.host.parentWindow === parent)
                state.toggleRoot()
                guard let root = state.root, let sender = state.host.actionSender(root.id) else {
                    Issue.record("Root popup did not open: \(state.status)")
                    return
                }
                _ = state.poll(&tx)
                sender.emit("open-submenu")
                let changed = state.poll(&tx)
                #expect(changed)
                guard let child = state.nested, let childSender = state.host.actionSender(child.id) else {
                    Issue.record("Nested popup did not open: \(state.status)")
                    return
                }
                #expect(child.parent == root.id)
                _ = state.poll(&tx)
                childSender.emit("pick-sub", payload: "Export SVG")
                _ = state.poll(&tx)
                _ = state.poll(&tx)
                #expect(!state.host.hasLivePopups)
                picked = state.status == "Picked submenu: Export SVG"
            }
        }
        try RuneMultiWindow.runWindows([window.boxed()], arguments: [])
        #expect(picked)
    }
    #endif
}
