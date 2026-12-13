import Testing
@testable import Rune

@MainActor
@Suite("Android page lifecycle and shared state")
struct AndroidPageLifecycleTests {
    private func app() -> App<Int> {
        App(title: "Root", size: Vec2(200, 100), state: 0) { _, _ in el().sizeFull() }
    }

    private func peer(_ key: String) -> SharedWindowSpec<Int> {
        SharedWindowSpec(key, title: key, size: Vec2(160, 90)) { _, _ in el().sizeFull() }
    }

    @Test func scaleAndVisibilityFollowTheActivePageAcrossReattachment() throws {
        let stack = AndroidPageStack()
        stack.setViewport(Vec2(200, 100), scale: 2.5)
        let root = stack.openPage(.fromApp("root", app()))
        let page = try #require(stack.topPage as? AndroidTypedPage<Int>)
        let runtime = try #require(page.underlyingRuntime)
        stack.setHostVisible(true)
        stack.stepTopFrame()
        #expect(root.scale() == 2.5)
        #expect(root.display() == nil)
        #expect(root.isVisible && root.isReady)
        #expect(!runtime.takeReleaseDamageCopy())

        let details = stack.openPage(.fromApp("details", app()))
        #expect(root.scale() == nil)
        #expect(!root.isVisible)
        #expect(runtime.takeReleaseDamageCopy())
        #expect(!runtime.takeReleaseDamageCopy())
        #expect(details.scale() == 2.5)
        stack.setViewport(Vec2(300, 300), scale: 3)
        #expect(details.scale() == 3)
        stack.setHostVisible(false)
        #expect(details.scale() == 3)
        #expect(!details.isVisible)
        details.close()
        stack.pump()
        #expect(details.scale() == nil)
        #expect(root.scale() == 3)
        #expect(!root.isVisible)
        stack.setHostVisible(true)
        #expect(root.isVisible)
        stack.shutdown()
        #expect(root.scale() == nil)
        #expect(!root.isReady)
    }

    @Test func appHandlePromotesAfterFirstDrawAndUpdatesReachCoveredPages() throws {
        let stack = AndroidPageStack()
        let primary = app()
        let appHandle = primary.handle()
        let root = stack.openPage(.fromApp("root", primary))
        stack.setHostVisible(true)
        stack.stepTopFrame()
        let rootPage = try #require(stack.topPage as? AndroidTypedPage<Int>)
        let rootRuntime = try #require(rootPage.underlyingRuntime)
        rootRuntime.update { value, _ in value = 10 }

        let details = appHandle.openSharedWindow(peer("details"))
        #expect(stack.pump())
        stack.stepTopFrame()
        #expect(stack.visibleKeys == ["root", "details"])
        #expect(details.isReady)
        #expect(!root.isVisible)
        let detailsPage = try #require(stack.topPage as? AndroidTypedPage<Int>)
        let detailsRuntime = try #require(detailsPage.underlyingRuntime)
        #expect(detailsRuntime.state == 10)
        detailsRuntime.update { value, _ in value += 1 }
        stack.pump()
        #expect(rootRuntime.state == 11)
        appHandle.update { value, _ in value *= 2 }
        stack.pump()
        #expect(detailsRuntime.state == 22)

        let next = peer("next")
        detailsRuntime.update { _, tx in tx.openSharedWindow(next) }
        stack.pump()
        #expect(stack.visibleKeys == ["root", "details", "next"])
        let nextPage = try #require(stack.topPage as? AndroidTypedPage<Int>)
        #expect(nextPage.underlyingRuntime?.state == 22)
        stack.shutdown()
    }

    @Test func userCloseAsksOnceAndExplicitCloseTakesPriority() throws {
        let stack = AndroidPageStack()
        let primary = app()
        _ = stack.openPage(.fromApp("root", primary))
        var vetoes = 0
        var closes = 0
        let child = app().onCloseRequest { _, _ in
            vetoes += 1
            return .defer
        }.onClose { _, _ in
            closes += 1
            return true
        }
        _ = stack.openPage(.fromApp("editor", child))
        let page = try #require(stack.topPage as? AndroidTypedPage<Int>)
        let runtime = try #require(page.underlyingRuntime)
        runtime.update { _, tx in tx.requestUserClose() }
        stack.pump()
        #expect(stack.visibleKeys == ["root", "editor"])
        #expect(vetoes == 1 && closes == 0)
        runtime.update { _, tx in
            tx.requestUserClose()
            tx.closeWindow()
        }
        stack.pump()
        #expect(stack.visibleKeys == ["root"])
        #expect(!runtime.takeUserCloseRequest())
        #expect(vetoes == 1 && closes == 1)
        stack.shutdown()
    }
}
