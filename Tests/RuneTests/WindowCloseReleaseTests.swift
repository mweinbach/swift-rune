import Testing
@testable import Rune

@Suite("Release graphics on close")
struct WindowCloseReleaseTests {
    private let desktop = VirtualDesktop.single(scale: 1)

    private func app() -> App<Int> {
        App(title: "Reuse", size: Vec2(200, 80), state: 7) { state, _ in
            text("View \(state)").key("label").sizeFull().font(TextStyle(size: 18))
        }.keepRunning()
    }

    @Test func windowSpecPreservesAppPolicyWithPerWindowOverride() {
        let prototype = app().releaseGpuWhenClosed()
        let inherited = AppWindowSpec(app: prototype)
        let overridden = inherited.releaseGpuWhenClosed(false)
        #expect(!AppWindowSpec(app: app()).releasesGpuWhenClosed)
        #expect(inherited.releasesGpuWhenClosed)
        #expect(!overridden.releasesGpuWhenClosed)
        #expect(overridden.releaseGpuWhenClosed().releasesGpuWhenClosed)
        #expect(prototype.releasesGpuWhenClosed)
    }

    @Test(arguments: [true, false])
    func reusableDesktopWindow(_ release: Bool) throws {
        let spec = AppWindowSpec(app: app(), key: "Reuse").releaseGpuWhenClosed(release)
        let window = DesktopWindow(key: spec.key, spec: spec, scale: 1)
        window.start(desktop: desktop)
        window.advance(dt: 0)
        let runtime = window.runtime
        let count = runtime.textSystem.cachedLayoutCount
        let bytes = runtime.textSystem.glyphAtlas.allocatedBackingBytes
        #expect(count > 0 && bytes > 0)
        runtime.update { state, _ in state = 11 }
        window.close()
        #expect(!window.life.isShown)
        #expect(runtime.state == 11)
        #expect(runtime.textSystem.cachedLayoutCount == (release ? 0 : count))
        #expect(runtime.textSystem.glyphAtlas.allocatedBackingBytes == (release ? 0 : bytes))
        #expect(window.show())
        window.advance(dt: 0.1)
        #expect(runtime.state == 11)
        #expect(runtime.textSystem.cachedLayoutCount > 0)
        #expect(runtime.textSystem.glyphAtlas.allocatedBackingBytes > 0)
        let shown = try #require(runtime.element(byKey: "label"))
        #expect(shown.text == "View 11")
    }

    @Test func headlessPoolCloseAndReopen() throws {
        let application = app().releaseGpuWhenClosed()
        let window = HeadlessHostedWindow(
            spec: AppWindowSpec(app: application), handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: ToolingArgs(), selected: true,
                applyScene: true, scale: 1, dark: false, wake: HeadlessWakeSignal()))
        window.startOnDesktop(desktop)
        window.step(dt: 0, desktop: desktop, realT: 0)
        let runtime = window.runtime
        #expect(runtime.textSystem.cachedLayoutCount > 0)
        window.closeRequested()
        #expect(!window.life.isShown)
        #expect(runtime.textSystem.cachedLayoutCount == 0)
        #expect(runtime.state == 7)
        application.handle().show()
        _ = window.drainRequests(desktop: desktop, t: 1, isCapture: false)
        #expect(window.life.isShown)
        window.step(dt: 1, desktop: desktop, realT: 1)
        #expect(runtime.textSystem.cachedLayoutCount > 0)
        #expect(runtime.element(byKey: "label")?.text == "View 7")
    }
}

@Suite("Graphics lifetime across explicit window hides")
struct WindowGraphicsLifetimeTests {
    @Test func nestedDrawDefersReleaseUntilTheOuterFrameEnds() {
        var graphics = HiddenWindowGraphics()
        graphics.beginFrame()
        graphics.beginFrame()
        let hiddenDuringInner = graphics.hide()
        let innerEnded = graphics.endFrame()
        let hiddenDuringOuter = graphics.hide()
        let outerEnded = graphics.endFrame()
        #expect(!hiddenDuringInner && !innerEnded && !hiddenDuringOuter && outerEnded)
        let firstRelease = graphics.hide()
        let redundantRelease = graphics.hide()
        #expect(firstRelease && graphics.released && !redundantRelease)
        graphics.show()
        #expect(!graphics.released)
        let secondRelease = graphics.hide()
        #expect(secondRelease)
    }

    @Test func closingManyTimesDoesNotSpendTheDeviceLossBudget() {
        var recovery = WindowDeviceRecovery()
        for i in 0..<12 {
            let t = Double(i)
            let result = recovery.step(at: t, policy: .automatic, software: false, reopening: true) { mode in
                #expect(mode == .hardware)
            }
            #expect(result == .ready)
            #expect(recovery.attempts.failures(at: t) == 0)
            recovery.presented()
        }
        _ = recovery.step(at: 15, policy: .automatic, software: false) { _ in }
        recovery.presented()
        _ = recovery.step(at: 16, policy: .automatic, software: false, reopening: true) { _ in }
        #expect(recovery.attempts.failures(at: 16) == 1)
    }

    @Test func failedReopenUsesNormalBackoffWithoutRetryingImmediately() {
        struct Unavailable: Error {}
        var recovery = WindowDeviceRecovery()
        var calls = 0
        let result = recovery.step(at: 0, policy: .automatic, software: false, reopening: true) { _ in
            calls += 1
            throw Unavailable()
        }
        #expect(calls == 1 && result == .retry(at: 0.1))
        let early = recovery.step(at: 0.05, policy: .automatic, software: false, reopening: true) { _ in calls += 1 }
        #expect(early == result && calls == 1)
        let retry = recovery.step(at: 0.1, policy: .automatic, software: false, reopening: true) { _ in calls += 1 }
        #expect(retry == .ready && calls == 2)
    }

    #if os(macOS) || os(Windows) || os(Linux)
    @Test func reopeningReannouncesWindowWithoutRepeatingCreation() {
        var calls: [String] = []
        let app = App<Int>(state: 0) { _, _ in El<Int>() }
            .onWindow { _ in calls.append("window") }
            .onWindowReleased { _ in calls.append("release") }
        let spec = AppWindowSpec(app: app, onCreated: { _ in calls.append("created") })
        let entry = TypedHostedWindowEntry(spec: spec, handle: WindowHandle(key: "main"), secondary: false)
        entry.fireOnCreated()
        entry.fireOnWindowReleased()
        entry.fireOnWindowReleased()
        entry.fireOnCreated()
        entry.fireOnWindowReleased()
        #expect(calls == ["created", "window", "release", "window", "release"])
    }
    #endif
}
