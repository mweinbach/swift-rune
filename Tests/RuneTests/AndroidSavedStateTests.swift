import Testing
@testable import Rune

@MainActor @Suite("Android saved Activity pages")
struct AndroidSavedStateTests {
    private func page(_ key: String, value: Int = 0) -> AppWindowSpec<Int> {
        let app = App(title: key, size: Vec2(200, 100), state: value) { _, _ in el().sizeFull() }
            .savedState({ [UInt8($0)] }, { state, bytes in state = Int(bytes[0]) })
        return AppWindowSpec.fromApp(key, app)
    }

    @Test func restartRestoresStackAndHiddenPageBeforeFirstView() throws {
        let stack = AndroidPageStack()
        defer { stack.shutdown() }
        stack.openPage(page("root", value: 3))
        stack.openPage(page("second", value: 5))
        let snapshot = try #require(stack.saveState())
        stack.shutdown()
        stack.setInitial([page("root").boxed(), page("second").boxed(), page("hidden").boxed()],
                         savedState: snapshot)
        #expect(stack.visibleKeys == ["root", "second"])
        let page = try #require(stack.topPage as? AndroidTypedPage<Int>)
        #expect(page.underlyingRuntime?.state == 5)
        stack.stepTopFrame()
        let rendered = try #require(stack.saveState())
        let restored = try #require(SavedStateBundle.decode(rendered))
        #expect(restored.bytes(for: "root") == [3])
        #expect(restored.bytes(for: "second") == [5])
        #expect(restored.bytes(for: "hidden") == [0])
    }

    @Test func pageOpenedAfterRestoreConsumesItsOwnBufferedEntry() throws {
        let stack = AndroidPageStack()
        defer { stack.shutdown() }
        let bundle = try SavedStateBundle(
            visibleStack: ["root", "dynamic"], entries: [("root", [4]), ("dynamic", [17])]).encode()
        stack.setInitial([page("root").boxed()], savedState: bundle)
        #expect(stack.visibleKeys == ["root"])
        stack.openPage(page("dynamic"))
        #expect(stack.visibleKeys == ["root", "dynamic"])
        let top = try #require(stack.topPage as? AndroidTypedPage<Int>)
        #expect(top.underlyingRuntime?.state == 17)
    }

    @Test func liveDeliveryAcceptsRawRootOnceAndRejectsMalformedInput() throws {
        let stack = AndroidPageStack()
        defer { stack.shutdown() }
        stack.openPage(page("primary"))
        stack.stepTopFrame()
        #expect(!stack.restoreSavedState([]))
        #expect(!stack.restoreSavedState(Array("RNSS0001".utf8)))
        #expect(stack.restoreSavedState([19]))
        let top = try #require(stack.topPage as? AndroidTypedPage<Int>)
        #expect(top.underlyingRuntime?.state == 19)
        _ = stack.restoreSavedState([44])
        #expect(top.underlyingRuntime?.state == 19)
    }

    @Test func aggregateLimitStopsLaterSavers() {
        let stack = AndroidPageStack()
        defer { stack.shutdown() }
        stack.openPage(page("empty").onSaveState { _ in [] })
        #expect(stack.saveState() == nil)
        stack.shutdown()
        stack.openPage(page("too-large").onSaveState { _ in [UInt8](repeating: 5, count: SavedState.maxBytes + 1) })
        #expect(stack.saveState() == nil)
        stack.shutdown()
        var calls: [String] = []
        for key in ["one", "two", "three"] {
            stack.openPage(page(key).onSaveState { _ in
                calls.append(key)
                return [UInt8](repeating: 0xEE, count: SavedState.maxBytes / 2)
            })
        }
        #expect(stack.saveState() == nil)
        #expect(calls == ["one", "two"])
    }
}
