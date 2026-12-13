import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Android activity window ownership", .serialized)
struct AndroidActivityPageTests {
    @Test func preparedRuntimeKeepsItsStateAndLeavesRootVetoWithActivity() throws {
        var launches = 0
        var exits = 0
        var rootHandle: WindowHandle?
        let app = App(title: "Main", size: Vec2(200, 100), state: 3) { _, _ in el().sizeFull() }
            .wideColorDepth(.compact)
            .setup { _ in launches += 1 }
            .onWindow { rootHandle = $0 }
            .onClose { _, _ in exits += 1; return true }
        let rt = app.makeRuntime(pixelScale: 2)
        rt.update { state, _ in state = 20 }
        let stack = AndroidPageStack(waker: rt.waker, env: AndroidStackEnv(
            viewport: rt.viewport, scale: rt.pixelScale, hostVisible: true))
        let exit = AndroidActivityExit()
        stack.mountActivity(app, root: rt, exit: exit)
        let page = try #require(stack.topPage as? AndroidTypedPage<Int>)
        #expect(page.underlyingRuntime === rt)
        #expect(rt.state == 20 && launches == 1)
        #expect(rt.wideColorDepth() == .compact)
        let handle = try #require(rootHandle)
        #expect(handle.key == "main")
        #expect(handle.scale() == 2)
        let child = App(title: "Other", size: Vec2(100, 60), state: "child") { _, _ in el().sizeFull() }
        let other = stack.openPage(.fromApp("other", child))
        let detail = try #require(stack.topPage as? AndroidTypedPage<String>)
        #expect(detail.underlyingRuntime?.state == "child")
        #expect(detail.underlyingRuntime?.wideColorDepth() == .float16)
        #expect(!exit.take().close)
        other.close()
        stack.pump()
        #expect(other.isClosed && !exit.close)
        #expect(stack.topPage === page)
        #expect(rt.wideColorDepth() == .compact)
        let compact = stack.openPage(.fromApp("wide", child.wideColorDepth(.compact)))
        let extra = try #require(stack.topPage as? AndroidTypedPage<String>)
        #expect(extra.underlyingRuntime?.wideColorDepth() == .compact)
        compact.close()
        stack.pump()
        #expect(stack.topPage === page)
        rt.update { _, tx in tx.requestUserClose() }
        stack.pump()
        #expect(rt.takeUserCloseRequest())
        app.handle().close()
        stack.pump()
        #expect(exit.take().close)
        #expect(!exit.close)
        app.handle().quit()
        stack.pump()
        #expect(exit.take().quit)
        _ = rt.dispatchClose(at: 2)
        exit.rootCloseDelivered = true
        stack.shutdown()
        #expect(exits == 1)
        #expect(handle.isClosed && !handle.isReady)
    }

    @Test func cutoutAndKeyboardInsetsFollowTheStackWithoutResizing() throws {
        let settings = AndroidHostSettings()
        let app = App(title: "Window", size: Vec2(360, 720), state: 0) { _, _ in el().sizeFull() }
        let runtime = app.makeRuntime(pixelScale: 2)
        let stack = AndroidPageStack(waker: runtime.waker, env: AndroidStackEnv(viewport: Vec2(360, 720), scale: 2))
        stack.mountActivity(app, root: runtime, exit: AndroidActivityExit())
        defer { stack.shutdown() }

        let insets = Data(#"{"safe":[48,0,24,0],"density":2,"ime":544}"#.utf8)
        #expect(settings.apply("windowInsets", data: insets, to: runtime, pages: stack) == true)
        #expect(runtime.keyboardInset() == 272)
        #expect(stack.topPage?.runtimeSafeArea == SIMD4<Float>(24, 0, 12, 0))
        #expect(settings.apply("windowInsets", data: insets, to: runtime, pages: stack) == false)
        let detail = App(title: "Details", size: Vec2(200, 100), state: "loaded") { _, _ in el().sizeFull() }
        let handle = stack.openPage(.fromApp("detail", detail))
        let next = try #require((stack.topPage as? AndroidTypedPage<String>)?.underlyingRuntime)
        #expect(next.keyboardInset() == 272)
        #expect(next.viewport == Vec2(360, 720))
        let closed = Data(#"{"safe":[48,0,24,0],"density":2,"ime":0}"#.utf8)
        #expect(settings.apply("windowInsets", data: closed, to: next, pages: stack) == true)
        let invalid = Data(#"{"safe":[10,12],"density":0,"ime":200}"#.utf8)
        #expect(settings.apply("windowInsets", data: invalid, to: next, pages: stack) == false)
        handle.close()
        stack.pump()
        #expect(runtime.keyboardInset() == 0)
        #expect(runtime.viewport == Vec2(360, 720))
        #expect(stack.topPage?.runtimeSafeArea == SIMD4<Float>(24, 0, 12, 0))
    }

    #if (os(macOS) || os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL) && canImport(CRuneGL)
    @Test func heterogeneousPagesDrawAndReturnToTheRightRenderer() throws {
        let context = try OffscreenGLContext()
        defer { context.close() }
        let main = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { main.close() }
        let second = try PortableGLRenderer(resolve: OffscreenGLContext.resolve, isGLES: OffscreenGLContext.isGLES)
        defer { second.close() }
        var ready: [String] = []
        let app = App(title: "Main", size: Vec2(64, 48), state: 0) { _, _ in
            el().sizeFull().bg(Color(r: 1, g: 0, b: 0))
        }.onReady { ready.append($0.key) }
        let child = App(title: "New", size: Vec2(64, 48), state: "green") { _, _ in
            el().sizeFull().bg(Color(r: 0, g: 1, b: 0))
        }.onReady { ready.append($0.key) }

        let runtime = app.makeRuntime(pixelScale: 1)
        let stack = AndroidPageStack(waker: runtime.waker, env: AndroidStackEnv(
            viewport: Vec2(64, 48), scale: 1, hostVisible: true, hostFocused: true))
        stack.mountActivity(app, root: runtime, exit: AndroidActivityExit())
        defer { stack.shutdown() }
        let root = try #require(stack.topPage as? AndroidTypedPage<Int>)
        let first = try context.withFramebuffer(width: 64, height: 48) {
            _ = try root.render(on: main, at: 0)
        }
        #expect(Array(first.rgba.prefix(4)) == [255, 0, 0, 255])
        #expect(ready == ["main"])
        let other = stack.openPage(.fromApp("green", child))
        let detail = try #require(stack.topPage as? AndroidTypedPage<String>)
        let green = try context.withFramebuffer(width: 64, height: 48) {
            _ = try detail.render(on: second, at: 0.1)
        }
        #expect(Array(green.rgba.prefix(4)) == [0, 255, 0, 255])
        #expect(ready == ["main", "green"])
        other.close()
        stack.pump()
        #expect(stack.topPage === root)
        let again = try context.withFramebuffer(width: 64, height: 48) {
            _ = try root.render(on: main, at: 0.2)
        }
        #expect(again.rgba == first.rgba)
        #expect(ready == ["main", "green"])
    }
    #endif
}
