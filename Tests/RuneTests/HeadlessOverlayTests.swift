import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Overlays on a virtual desktop", .serialized)
struct HeadlessOverlayTests {
    private func main() -> App<Void> {
        App(size: Vec2(200, 120), state: ()) { _, _ in
            el().key("main-bg").sizeFull().bg(Color(r: 1, g: 0, b: 0, a: 1))
        }
    }

    private func hud(name: String = "hud") -> OverlaySpec<Void> {
        OverlaySpec(name: name, size: Vec2(120, 32), edge: .top, margin: 16, align: .center,
                    makeState: { () }) { _, _ in el().key("hud-root") }
    }

    @Test func overlayScenesShareTheExactWindowSceneRegistry() throws {
        let composed = "Caf\u{e9}", decomposed = "Cafe\u{301}"
        let spec = OverlaySpec(name: "chooser", size: Vec2(120, 32), makeState: { 0 }) { state, _ in
            el().key("choice-\(state)").sizeFull()
        }.scene(composed) { $0 = 11 }.scene(decomposed) { $0 = 22 }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let args = try ToolingArgs.parseChecked(["--window", "chooser", "--scene", composed,
                                                "--force-cpu", "--tree", url.path])
        _ = try HeadlessRunner.run(main().overlay(spec) { _ in }, args: args)
        let tree = try String(contentsOf: url, encoding: .utf8)
        #expect(tree.contains("choice-11"))
        #expect(!tree.contains("choice-22"))
    }

    @Test func literalAndQueuedChildrenFollowAllRegularWindows() throws {
        let app = main()
            .overlay(hud()) { _ in }
            .overlay(hud(name: "capture")) { _ in }
        let dynamic = app.handle().overlay {
            OverlaySpec(name: "dynamic", size: Vec2(80, 30), makeState: { 1 }) { _, _ in el() }
        }
        let flat = RuneMultiWindow.flattenWithOverlays([
            AppWindowSpec.fromApp("main", app).boxed(), AppWindowSpec.fromApp("settings", main()).boxed(),
        ])
        #expect(flat.map(\.key) == ["main", "settings", "hud", "capture", "dynamic"])
        #expect(flat.map(\.isHeadlessOverlay) == [false, false, true, true, true])
        #expect(dynamic.isConnected)
        try RuneMultiWindow.validate(flat)
    }

    @Test func edgeOnVirtualAreaAndUnderPointerUsePhysicalOrigins() throws {
        let handle = OverlayHandle<Void>(pending: ())
        handle.connect(ConfiguredOverlay(spec: hud()), to: .headlessPool)
        let host = HeadlessOverlay(handle)
        let desk = VirtualDesktop(displays: [
            VirtualDisplay(id: 1, frame: [0, 0, 800, 600], scale: 1, primary: true),
            VirtualDisplay(id: 2, frame: [800, 0, 1000, 700], scale: 1),
        ], pointer: (1200, 300))
        host.prepare(selected: true, area: Vec2(400, 300), wake: Waker {})
        host.resolve(desk, at: 0, scale: 2)
        #expect(host.frame == [140, 16, 120, 32])
        #expect(handle.availability == .available)
        let local = try #require(handle.screenToLocal((300, 42)))
        #expect(local.0 == 10 && local.1 == 5)
        let other = OverlayHandle<Void>(pending: ())
        var full = OverlayOptions(placement: .fullDisplay)
        full.display = .underPointer
        other.connect(hud().configured(full), to: .headlessPool)
        let secondary = HeadlessOverlay(other)
        secondary.prepare(selected: false, area: nil, wake: Waker {})
        secondary.resolve(desk, at: 0, scale: 1)
        #expect(secondary.frame == [800, 0, 1000, 700])
        #expect(!secondary.drawing)
    }

    @Test func hidingAnOverlayRefusesOutstandingDialogsExactlyOnce() throws {
        let screen = VirtualDesktop.single(scale: 1)
        for desktop in [false, true] {
            var observer: OverlayHandle<Void>?
            let app = main().overlay(hud()) { observer = $0 }
            let members = RuneMultiWindow.flattenWithOverlays([AppWindowSpec.fromApp("main", app).boxed()])
            let handle = try #require(observer)
            let runtime: Runtime<Void>
            let drain: (Double) -> Void
            if desktop {
                let raw = members[1].makeHostEntry().makeDesktopMember(scale: 1, dark: true, isMain: false)
                let member = try #require(raw as? DesktopWindow<Void>)
                member.start(desktop: screen)
                runtime = member.runtime
                drain = { _ = member.drain(desktop: screen, t: $0) }
            } else {
                let raw = try members[1].intoHeadless(HeadlessPoolWindowConfig(
                    args: ToolingArgs(), selected: false, applyScene: false, scale: 1, dark: false,
                    wake: HeadlessWakeSignal()
                ))
                let window = try #require(raw as? HeadlessHostedWindow<Void>)
                window.startOnDesktop(screen)
                runtime = window.runtime
                drain = { _ = window.drainRequests(desktop: screen, t: $0, isCapture: false) }
            }
            handle.show()
            drain(0)
            var replies: [FileDialogResult] = []
            runtime.update { _, tx in
                tx.openFile(FileDialogOptions()) { (_: inout Void, reply, _) in replies.append(reply) }
            }
            drain(0.01)
            #expect(replies.isEmpty)
            handle.fadeOut(0)
            drain(0.02)
            drain(0.03)
            #expect(replies == [.failure(FileDialogError("cannot open a file dialog while the overlay is hidden"))])
        }
    }

    @Test func appearingAndDisappearingNeverBlendTheBackdropTwice() {
        let handle = OverlayHandle<Void>(pending: ())
        handle.connect(ConfiguredOverlay(spec: hud()), to: .headlessPool)
        let host = HeadlessOverlay(handle)
        host.prepare(selected: false, area: nil, wake: Waker {})
        handle.setInput(.all)
        handle.show()
        let desk = VirtualDesktop.single(scale: 1)
        let shown = host.drain(desk, at: 0, scale: 1)
        #expect(shown.front && host.drawing && !host.clickThrough)
        handle.fadeOut(0.2)
        let hidden = host.drain(desk, at: 1, scale: 1)
        #expect(hidden.releaseKeys && host.drawing && host.clickThrough)
        host.tick(at: 1.1)
        let source = Frame(width: 1, height: 1, rgba: [120, 200, 80, 160])
        #expect(host.faded(source).rgba == [120, 200, 80, 80])
        host.tick(at: 1.2)
        #expect(host.faded(source).rgba == [0, 0, 0, 0])
        #expect(!host.drawing)
    }
}


extension HeadlessOverlayTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rune-headless-overlay-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func stageSizingSetupAndSceneStateAreAppliedToTheOverlaysOwnRuntime() throws {
        var handle: OverlayHandle<String>?
        let choices: [(String, (inout String) -> Void)] = [("idle", { $0 = "idle" }), ("capture-drag", { $0 = "dragging" })]
        func capture() -> OverlaySpec<String> {
            OverlaySpec(name: "capture", size: Vec2(80, 60), makeState: { "initial" }) { value, cx in
                el().key((cx.windowKey ?? "none") + "-" + value).sizeFull()
            }
        }
        let full = OverlayOptions(placement: .fullDisplay)
        let child = capture().scenes(choices).configured(full).setup { state, _ in state += "-ready" }
        let app = main().overlay(child) { handle = $0 }
        let args = try ToolingArgs.parseChecked(["--window", "capture", "--scene", "capture-drag",
                                                "--size", "320x200", "--scale", "1", "--force-cpu"])
        let output = try HeadlessRunner.run(app, args: args)
        let overlay = try #require(handle)
        #expect(overlay.runtime.state == "dragging-ready")
        #expect(overlay.runtime.windowKey == "capture")
        #expect(overlay.runtime.viewport == Vec2(320, 200))
        #expect(overlay.runtime.windowEffects.transparent)
        #expect(overlay.runtime.find("capture-dragging-ready") != nil)
        #expect(output.finalFrame.width == 320 && output.finalFrame.height == 200)
        #expect(output.finalFrame.pixel(x: 100, y: 100).w == 0)
        var missing = args
        missing.sceneName = "missing"
        let other = main().overlay(capture().configured(full).scenes(choices)) { _ in }
        #expect(throws: ToolingError.self) { try HeadlessRunner.run(other, args: missing) }
    }

    private final class Flag: @unchecked Sendable {
        private var count = 0
        private let lock = NSLock()
        func increment() { lock.withLock { count += 1 } }
        var value: Int { lock.withLock { count } }
    }

    @Test func regionHitTestingKeyboardAndFadeLifecycleRespectDesktopBands() throws {
        var regions: OverlayHandle<Void>?
        var prompt: OverlayHandle<Void>?
        var regionOptions = OverlayOptions(placement: .rect(.fromXYWH(0, 0, 200, 100)))
        regionOptions.keyPolicy = .none
        regionOptions.input = .regions
        let region = OverlaySpec(name: "regions", size: Vec2(200, 100), options: regionOptions,
                                 makeState: { () }) { _, _ in
            el().sizeFull().child(el().key("pill").pin(top: 10, left: 10).size(50, 20).hit())
        }
        var top = OverlayOptions()
        top.input = .all
        top.level = .aboveOverlays
        top.keyPolicy = .nonActivating
        let app = main().overlay(region) { regions = $0 }.overlay(hud(name: "prompt").configured(top)) { prompt = $0 }
        let flat = RuneMultiWindow.flattenWithOverlays([AppWindowSpec.fromApp("main", app).boxed()])
        let members = flat.enumerated().map { i, item in
            item.makeHostEntry().makeDesktopMember(scale: 1, dark: true, isMain: i == 0)
        }
        let screen = VirtualDesktop.single(scale: 1)
        for member in members { member.start(desktop: screen) }
        let desk = VirtualDesk(members: members)
        let reg = members[1]
        let high = members[2]
        #expect(members[0].zRank < reg.zRank && reg.zRank < high.zRank)
        #expect(!reg.hasShadow && reg.cornerRadius == 0 && !high.hasShadow && high.cornerRadius == 0)
        #expect(!reg.visible && reg.clickThrough && !reg.canKey)
        let regionHandle = try #require(regions)
        regionHandle.show()
        let ch = reg.drain(desktop: screen, t: 0)
        #expect(ch.front && !ch.keys)
        #expect(reg.visible && !reg.clickThrough && !reg.canKey)
        reg.advance(dt: 0)
        #expect(reg.hitLocal(Vec2(20, 15)))
        #expect(!reg.hitLocal(Vec2(150, 80)))
        #expect(desk.hit(at: (20, 15)) == 1)
        #expect(desk.hit(at: (150, 80)) != 1)
        let ran = Flag()
        regionHandle.afterHidden { ran.increment() }
        regionHandle.fadeOut(0.2)
        _ = reg.drain(desktop: screen, t: 0)
        #expect(reg.visible && reg.clickThrough)
        reg.advance(dt: 0.1)
        #expect(reg.visible && ran.value == 0)
        reg.advance(dt: 0.1)
        #expect(!reg.visible && ran.value == 1)
        let topHandle = try #require(prompt)
        topHandle.show()
        _ = high.drain(desktop: screen, t: 0)
        #expect(high.canKey)
        topHandle.requestKeys()
        #expect(high.drain(desktop: screen, t: 0).keys)
        topHandle.releaseKeys()
        #expect(high.drain(desktop: screen, t: 0).releaseKeys)
        topHandle.close()
        _ = high.drain(desktop: screen, t: 0)
        #expect(high.isFinished && !high.visible)
    }

    @Test func scriptDragReachesTransparentChildAndDynamicDuplicateIsRejected() throws {
        var live: OverlayHandle<[String]>?
        var input = OverlayOptions(placement: .fullDisplay)
        input.input = .all
        let view = OverlaySpec(name: "capture", size: Vec2(200, 150), options: input,
                               makeState: { [String]() }) { paths, _ in
            el().key(paths.isEmpty ? "cap-idle" : "cap-dragged").sizeFull()
                .onDrag { paths, _, tx in paths.append(tx.windowKey ?? "none") }
        }
        let app = main().overlay(view) { live = $0; $0.show() }
        let args = try ToolingArgs.parseChecked(["--size", "200x150", "--scale", "1", "--force-cpu"])
        let screen = VirtualDesktop.single(scale: 1)
        let wake = HeadlessWakeSignal()
        let flat = RuneMultiWindow.flattenWithOverlays([AppWindowSpec.fromApp("main", app).boxed()])
        let hosted = try flat.enumerated().compactMap { i, w in
            try w.intoHeadless(.init(args: args, selected: i == 0, applyScene: i == 0,
                                     scale: 1, dark: true, wake: wake))
        }
        let pool = HeadlessWindowPool(windows: hosted, args: args, desktop: screen, scale: 1, dark: true, wake: wake)
        pool.drainAll(args: args, desktop: screen, t: 0, currentFrame: 0)
        for w in pool.windows { w.step(dt: 0, desktop: screen, realT: 0) }
        let duplicate = app.handle().overlay {
            OverlaySpec(name: "capture", size: Vec2(40, 40), makeState: { () }) { _, _ in el() }
        }
        pool.drainAll(args: args, desktop: screen, t: 0, currentFrame: 0)
        #expect(pool.windows.count == 2)
        #expect(duplicate.availability == .unavailable)
        #expect(duplicate.failure != nil)
        let script = #"[{"t":0,"window":"capture","type":"drag","at":[10,10],"dx":80,"dy":50,"dur":0.05}]"#
        let steps = try HeadlessRunner.parseScript(jsonData: Data(script.utf8))
        for step in steps {
            if case let .selectWindow(key) = step.action {
                _ = try pool.selectWindow(key)
                continue
            }
            let (idx, point) = try pool.resolveScriptTarget(step)
            #expect(pool.windows[idx].key == "capture")
            pool.windows[idx].scriptInput(step, at: point, scale: 1)
        }
        let state = try #require(live?.runtime.state)
        #expect(!state.isEmpty && state.allSatisfy { $0 == "capture" })
    }

    @Test func sceneSnapshotPreservesTransparentMarginsAndTraceKeys() throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let snap = dir.appendingPathComponent("snap.png")
        let trace = dir.appendingPathComponent("trace.jsonl")
        let tree = dir.appendingPathComponent("tree.json")
        let green = Color(r: 0, g: 1, b: 0, a: 1)
        let cap = OverlaySpec(name: "capture", size: Vec2(20, 20), makeState: { false }) { active, _ in
            el().key("cap-root").sizeFull().child(
                el().key(active ? "selection-box" : "idle-box").pin(top: 10, left: 10)
                    .size(40, 30).bg(active ? green : .black)
            )
        }.configured(OverlayOptions(placement: .fullDisplay)).scene("capture-drag") { $0 = true }
        let args = try ToolingArgs.parseChecked(["--window", "capture", "--scene", "capture-drag", "--size", "120x80",
                                                "--scale", "1", "--snap", snap.path, "--tree", tree.path,
                                                "--trace", trace.path])
        _ = try HeadlessRunner.run(main().overlay(cap) { _ in }, args: args)
        let image = try Frame.fromPNG(data: Data(contentsOf: snap))
        #expect(image.width == 120 && image.height == 80)
        let inside = image.pixel(x: 25, y: 25)
        #expect(inside.y > 200 && inside.x < 30 && inside.w == 255)
        #expect(image.pixel(x: 100, y: 60).w == 0)
        #expect(try String(contentsOf: trace, encoding: .utf8).contains("selection-box"))
        #expect(try String(contentsOf: tree, encoding: .utf8).contains("selection-box"))
    }

    @Test(arguments: [false, true])
    func desktopFadeOverTheUnderlyingWindowUsesScriptTime(srgbBlend: Bool) throws {
        let dir = try directory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let backdrop = dir.appendingPathComponent("bg.png")
        try Frame(width: 100, height: 100, rgba: Array(repeating: 255, count: 40_000)).writePNG(to: backdrop)
        var options = WindowOptions()
        options.position = (0, 0)
        options.borderless = true
        var overlay: OverlayHandle<Void>?
        let app = App<Void>(size: Vec2(100, 100), state: ()) { _, _ in
            el().key("trigger").sizeFull().bg(Color(r: 1, g: 0, b: 0, a: 1)).onPress { _ in overlay?.fadeOut(0.2) }
        }.windowOptions(options).overlay(OverlaySpec(name: "cover", size: Vec2(100, 100),
            options: OverlayOptions(placement: .fullDisplay, srgbBlend: srgbBlend), makeState: { () }) { _, _ in
                el().key("cover-blue").sizeFull().bg(Color(r: 0, g: 0, b: 1, a: 1))
            }) { overlay = $0; $0.show() }
        // The fade begins on release. Place it precisely on frame three
        // so frame nine is halfway through the 200 ms transition.
        let script = #"[{"t":0.05,"type":"tap","hold":0,"x":50,"y":50}]"#
        let args = try ToolingArgs.parseChecked(["--desktop", backdrop.path, "--size", "100x100",
                                                "--scale", "1", "--fps", "60", "--script", script,
                                                "--frames", "18", "--out", dir.path])
        _ = try HeadlessRunner.run(app, args: args)
        func pixel(_ i: Int) throws -> SIMD4<UInt8> {
            let url = dir.appendingPathComponent(String(format: "frame_%04d.png", i))
            return try Frame.fromPNG(data: Data(contentsOf: url)).pixel(x: 50, y: 50)
        }
        let shown = try pixel(0), mid = try pixel(9), done = try pixel(16)
        #expect(shown.z > 220 && shown.x < 20)
        #expect(mid.x > 40 && mid.z > 40)
        let half = srgbBlend ? 128 : 188
        #expect(abs(Int(mid.x) - half) <= 2 && abs(Int(mid.z) - half) <= 2)
        #expect(done.x > 220 && done.z < 20)
    }

    @Test func desktopUsesStraightCaptureAlphaBeforeApplyingPresenceOpacity() {
        func composite(alpha: UInt8, opacity: Float) -> SIMD4<UInt8> {
            DesktopComposite.compositeFrame(
                backdropRGBA: [255, 0, 0, 255], width: 1, height: 1, scale: 1,
                windows: [([0, 0, 255, alpha], 1, 1, (0, 0), 0, false, false)],
                opacities: [opacity]
            ).pixel(x: 0, y: 0)
        }
        #expect(composite(alpha: 0, opacity: 1) == SIMD4<UInt8>(255, 0, 0, 255))
        let half = composite(alpha: 128, opacity: 1)
        #expect(abs(Int(half.x) - 187) <= 1 && abs(Int(half.z) - 188) <= 1)
        let quarter = composite(alpha: 128, opacity: 0.5)
        #expect(abs(Int(quarter.x) - 225) <= 1 && abs(Int(quarter.z) - 137) <= 1)
        #expect(quarter.y == 0 && quarter.w == 255)
    }
}
