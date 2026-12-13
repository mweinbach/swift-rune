// crates/rune/src/window/host/{shared_tests,shared_compositor_tests}.rs
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Shared window hosts and frame reporting", .serialized)
struct SharedWindowFrameTests {
    private let size = Vec2(100, 60)
    private let desktop = VirtualDesktop(displays: [
        VirtualDisplay(id: 1, frame: [0, 0, 240, 120], scale: 1, primary: true),
    ])

    private func app() -> App<Int> {
        App(title: "Parent", size: size, state: 42) { _, _ in el().sizeFull().bg(.black) }
    }

    private func child(_ key: String = "inspector") -> SharedWindowSpec<Int> {
        SharedWindowSpec(key, title: key, size: size) { state, cx in
            el().key("\(cx.windowKey ?? "?")-\(state)").sizeFull().bg(.white)
                .child(el().size(10, 10).effect(70_000))
        }
    }

    private func entry(_ window: AnyWindowSpec?) throws -> TypedHostedWindowEntry<Int> {
        try #require(window?.nativeHostEntry as? TypedHostedWindowEntry<Int>)
    }

    @Test func inheritedCadenceAndPerWindowOverridesAreResolvedWhenThePrimaryStarts() throws {
        var app = app()
        app.sharedWindow(child())
        app.sharedWindow(child("partial").vsync(true).ambientFps(60))
        app.sharedWindow(child("clear").ambientFps(0).unfocusedFps(.infinity))
        app = app.vsync(false).ambientFps(30).unfocusedFps(15).wheelLine(48).wheelGlide(false)
        let main = app.headlessRuntime()
        let inherited = try entry(app.childWindows[0]).spec
        let partial = try entry(app.childWindows[1]).spec
        let clear = try entry(app.childWindows[2]).spec
        #expect(!inherited.vsync)
        #expect(inherited.ambientFpsValue == 30 && inherited.unfocusedFpsValue == 15)
        #expect(partial.vsync && partial.ambientFpsValue == 60 && partial.unfocusedFpsValue == 15)
        #expect(ambientPeriodFromFps(clear.ambientFpsValue) == nil)
        #expect(ambientPeriodFromFps(clear.unfocusedFpsValue) == nil)
        main.withWindow("inspector") { window in
            #expect(!window.wheelGlide)
            #expect(window.wheelLine == 48)
        }
    }

    @Test func promotionPreservesPacingAndKeyedScope() throws {
        var turns: [String] = []
        let app = app().vsync(false).ambientFps(40).unfocusedFps(20)
            .turnScopeWithKey(enter: { _, key in turns.append(">\(key!)") },
                              leave: { _, key in turns.append("<\(key!)") })
        let primary = app.makeRuntime()
        primary.setWindowKey("main")
        primary.update { _, tx in tx.openSharedWindow(child().unfocusedFps(0.25)) }
        let peer = try entry(primary.takePendingSharedWindows().first)
        #expect(!peer.spec.vsync)
        #expect(peer.spec.ambientFpsValue == 40)
        #expect(ambientPeriodFromFps(peer.spec.unfocusedFpsValue) == 1)
        let runtime = try #require(peer.createRuntime(pixelScale: 1, systemDark: false,
                                                      reducedMotion: false, waker: Waker()) as? Runtime<Int>)
        runtime.frame(at: 0)
        #expect(runtime.find("inspector-42") != nil)
        #expect(turns == [">main", "<main", ">inspector", "<inspector"])
        #expect(FrameReports.forSpec(peer.spec) == nil)
    }

    private final class Record {
        var encoded: [FrameEncoded] = []
        var stages: [FrameStageEvent] = []
        var views: [Int] = []

        func observe(_ child: SharedWindowSpec<Int>) -> SharedWindowSpec<Int> {
            child.onFrameEncoded { self.encoded.append($0) }
                .onFrameStage { self.stages.append($0) }
                .onFrameDrawn { window in
                    #expect(window.windowKey == "inspector")
                    #expect(window.find("inspector-\(window.state)") != nil)
                    self.views.append(window.state)
                }
        }

        func verify() {
            #expect(encoded.map(\.seq) == [0, 1])
            #expect(encoded.allSatisfy { $0.window == "inspector" && $0.outcome == .drawn })
            #expect(Set(stages.compactMap(\.seq)) == [0, 1])
            #expect(stages.allSatisfy { $0.window == "inspector" })
            #expect(views == [42, 99])
        }
    }

    private func hosted(_ entry: TypedHostedWindowEntry<Int>) -> HeadlessHostedWindow<Int> {
        HeadlessHostedWindow(spec: entry.spec, handle: entry.handle, secondary: false,
                             config: HeadlessPoolWindowConfig(args: ToolingArgs(), selected: true,
                                 applyScene: true, scale: 1, dark: false, wake: HeadlessWakeSignal()))
    }

    @Test func headlessPoolAndVirtualDesktopTagTheirOwnFrames() throws {
        for useDesktop in [false, true] {
            let record = Record()
            var app = app()
            app.sharedWindow(record.observe(child()))
            let primary = app.makeRuntime()
            primary.linkPrimarySharedState(owner: app.handle().shared, waker: Waker())
            let peer = try entry(app.childWindows.first)
            if useDesktop {
                let window = DesktopWindow(key: peer.spec.key, spec: peer.spec, scale: 1, isMain: false)
                window.advance(dt: 0)
                primary.update { state, _ in state = 99 }
                window.advance(dt: 0.016)
                window.close()
            } else {
                let window = hosted(peer)
                window.step(dt: 0, desktop: desktop, realT: 0)
                primary.update { state, _ in state = 99 }
                window.step(dt: 0.016, desktop: desktop, realT: 0.016)
                window.close()
            }
            record.verify()
            #expect(primary.state == 99)
        }
    }

    private final class Paint: Compositor {
        typealias State = Int
        var marks: [UInt32] = []
        var keys: [String?] = []
        var devices: [DeviceKey] = []
        var releases = 0
        var models: [Int] = []
        var error: (any Error)?

        func render(frame: CompositorFrame<Int>) {
            devices.append(frame.deviceKey)
            keys.append(frame.windowKey)
            models.append(frame.runtime.state)
            do {
                try frame.drawUI(withEffects: { self.marks.append($0.site.mark) })
            } catch {
                self.error = error
            }
        }

        func releaseGpu() { releases += 1 }
    }

    #if canImport(Metal) || canImport(CRuneOffscreenGL)
    @Test func compositorsShareTheDeviceWhileRetainingWindowLocalEffectPasses() throws {
        let left = Paint(), right = Paint()
        var app = app()
        app.sharedWindow(child("a").compositor(left))
        app.sharedWindow(child("b").compositor(right).keepRunning())
        let primary = app.makeRuntime()
        primary.linkPrimarySharedState(owner: app.handle().shared, waker: Waker())
        let a = try hosted(entry(app.childWindows[0]))
        let b = try hosted(entry(app.childWindows[1]))
        var args = ToolingArgs()
        args.requireGPU = true
        let renderer = try #require(try OffscreenGPURenderer.selected(for: args))
        a.bindCapture(renderer)
        b.bindCapture(renderer)
        for window in [a, b] {
            window.step(dt: 0, desktop: desktop, realT: 0)
            let pixels = try window.capture()
            #expect(pixels.pixel(x: 50, y: 30) == SIMD4<UInt8>(255, 255, 255, 255))
        }
        if let error = left.error ?? right.error { throw error }
        #expect(left.marks == [70_000] && right.marks == [70_000])
        #expect(left.keys == ["a"] && right.keys == ["b"])
        #expect(left.devices.count == 1 && left.devices == right.devices)
        a.close()
        #expect(left.releases == 1 && right.releases == 0)
        primary.update { state, _ in state = 77 }
        b.step(dt: 0.016, desktop: desktop, realT: 0.016)
        #expect(right.models == [42, 77])
        b.close()
        #expect(right.releases == 0)
        #expect(left.releases == 1)
    }
    #endif
}

// crates/rune/src/runtime/shared_state/tests.rs
extension SharedWindowFrameTests {
    @Test func throwingBorrowPreservesTheSharedModelAndTheWindowTree() throws {
        enum TestError: Error { case abort }
        var app = app()
        app.sharedWindow(child())
        let primary = app.headlessRuntime()
        let identity = try #require(primary.withWindow("inspector") { window in
            window.frame(at: 0)
            return ObjectIdentifier(window)
        })
        let revision = primary.sharedState?.revision
        let commits = primary.withWindow("inspector") { $0.viewCommitCount }
        primary.withWindow("inspector") { window in
            #expect(window.state == 42)
            window.frame(at: 0.001)
        }
        #expect(primary.sharedState?.revision == revision)
        #expect(primary.withWindow("inspector") { $0.viewCommitCount } == commits)
        do {
            _ = try primary.withWindow("inspector") { window -> Void in
                #expect(window.find("inspector-42") != nil)
                window.state = 99
                throw TestError.abort
            }
            Issue.record("missing error")
        } catch TestError.abort {}
        #expect(primary.state == 99)
        let found = primary.withWindow("inspector") { window in
            #expect(ObjectIdentifier(window) == identity)
            #expect(window.find("inspector-42") != nil)
            window.frame(at: 0.01)
            return window.find("inspector-99") != nil
        }
        #expect(found == true)
    }

    #if !os(WASI)
    @Test func borrowingDoesNotRewindAnActiveRecorder() throws {
        var app = app()
        app.sharedWindow(child())
        let primary = app.headlessRuntime()
        #expect(primary.sharedWindowKeys() == ["inspector"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("borrow-\(UUID()).wav")
        let recorder = Recorder.toFile(url).fake(.silence())
        let savedClock = HeadlessClock.current()
        defer {
            recorder.cancel()
            try? FileManager.default.removeItem(at: url)
            if let savedClock { HeadlessClock.set(savedClock) } else { HeadlessClock.clear() }
        }
        HeadlessClock.set(4)
        recorder.start()
        Recorder.headlessFrame(clock: 4)
        #expect(abs(recorder.elapsed()) < 1e-6)
        #expect(primary.withWindow("inspector") { $0.state } == 42)
        #expect(HeadlessClock.current() == 4)
        HeadlessClock.set(5)
        Recorder.headlessFrame(clock: 5)
        #expect(abs(recorder.elapsed() - 1) < 1e-6)
    }
    #endif

    @Test func desktopBalancesKeyedReopenAndCloseHooksAndRescalesPixels() throws {
        var keys: [String?] = []
        let builder = app()
            .turnScope(enter: { $0 += 10 }, leave: { $0 -= 10 })
            .onReopen { state, _, tx in
                #expect(state == 52)
                keys.append(tx.windowKey)
                return true
            }
            .onFrameDrawn { runtime in #expect(runtime.state == 52) }
            .onClose { state, tx in
                #expect(state == 52)
                keys.append(tx.windowKey)
                return true
            }
        let window = DesktopWindow(key: "detail", app: builder, scale: 1)
        window.advance(dt: 0)
        #expect(window.runtime.state == 42)
        #expect(window.runReopenHook(hasVisibleWindows: true))
        for scale: Float in [1, 2, 2, 1] {
            let frame = try #require(window.renderFrame(scale: scale))
            #expect(frame.width == Int(100 * scale))
            #expect(frame.height == Int(60 * scale))
        }
        window.close()
        #expect(keys == ["detail", "detail"])
        #expect(window.runtime.state == 42)
    }

    @MainActor @Test func browserInspectorSeesTheScopedStateAfterRendering() throws {
        var values: [Int] = []
        let host = WebAppHost(app: app()
            .turnScopeWithKey(enter: { state, key in
                #expect(key == "main")
                state += 10
            }, leave: { state, _ in state -= 10 })
            .onFrameDrawn { runtime in values.append(runtime.state) })
        _ = try host.renderFrame(at: 0)
        #expect(values == [52])
        #expect(host.runtime.state == 42)
    }

    private final class Lifetime: Compositor {
        typealias State = Int
        var drawsOwnContent = false
        var isAnimating = false
        var features = CompositorFeatures()
        var releases = 0
        func render(frame: CompositorFrame<Int>) { frame.drawUI() }
        func releaseGpu() { releases += 1 }
    }

    @Test func finishedHostedWindowDropsItsCompositorBeforeThePoolIsReleased() throws {
        weak var retained: Lifetime?
        func makeWindow() throws -> (Runtime<Int>, HeadlessHostedWindow<Int>) {
            let compositor = Lifetime()
            retained = compositor
            var app = app()
            app.sharedWindow(child().compositor(compositor))
            let primary = app.makeRuntime()
            primary.linkPrimarySharedState(owner: app.handle().shared, waker: Waker())
            return (primary, try hosted(entry(app.childWindows.first)))
        }
        let (primary, window) = try makeWindow()
        window.step(dt: 0, desktop: desktop, realT: 0)
        #expect(retained != nil)
        window.close()
        #expect(window.finished)
        #expect(retained == nil)
        primary.update { state, _ in state = 77 }
        #expect(primary.state == 77)
    }
}
