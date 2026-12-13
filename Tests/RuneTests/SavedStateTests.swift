import Testing
@testable import Rune

@MainActor @Suite("Process state restoration")
struct SavedStateTests {
    private func app() -> App<Int> {
        App(title: "main", size: Vec2(300, 200), state: 0) { _, _ in el().sizeFull() }
    }

    @Test func coldRestartRestoresBeforeSetupAndFirstView() throws {
        let source = app().onSaveState { [UInt8($0)] }.intoSavedStateRuntime()
        source.state = 53
        let snapshot = try #require(source.saveState())
        var trace: [String] = []
        let restored = App(title: "restart", size: Vec2(300, 200), state: 1) { state, _ in
            trace.append("view \(state)")
            return el().sizeFull()
        }.withSavedState(snapshot).savedState({ [UInt8($0)] }, { state, bytes in
            trace.append("restore \(state)")
            state = Int(bytes[0])
        }).setup { state, _ in
            trace.append("setup \(state)")
        }.intoSavedStateRuntime()
        _ = restored.runtime.frame(at: 0)
        #expect(Array(trace.prefix(3)) == ["restore 1", "setup 53", "view 53"])
        #expect(restored.saveState() == snapshot)
    }

    @Test func stagedKeysRemainIsolatedAndLateHandlerFlushesOnce() throws {
        let staged = try SavedStateBundle(
            visibleStack: ["main", "prefs"], entries: [("main", [1]), ("prefs", [2])]).encode()
        let root = SavedStateScope.withBytes(staged) {
            let root = app()
            #expect(root.initialSavedState() == [1])
            let prefs = AppWindowSpec.fromApp("prefs", app())
            #expect(prefs.initialSavedState() == [2])
            #expect(AppWindowSpec.fromApp(app(), key: "prefs").initialSavedState() == prefs.initialSavedState())
            #expect(AppWindowSpec(app: app(), key: "prefs").initialSavedState() == prefs.initialSavedState())
            #expect(AppWindowSpec.fromApp("missing", app()).initialSavedState() == nil)
            #expect(AppWindowSpec.fromApp("prefs", app().withSavedState([7])).initialSavedState() == [7])
            SavedStateScope.withBytes([9]) { #expect(app().initialSavedState() == [9]) }
            #expect(app().initialSavedState() == [1])
            return root
        }
        #expect(app().initialSavedState() == nil)
        let live = root.intoSavedStateRuntime()
        #expect(live.state == 0)
        #expect(live.setOnRestoreState { state, data in state = Int(data[0]) })
        #expect(live.state == 1)
        #expect(!live.setOnRestoreState { state, data in state = 10 + Int(data[0]) })
        #expect(live.restoreSavedState([2]))
        #expect(live.state == 12)
    }

    @Test func emptyAndOversizedBytesNeverReachRestore() {
        let huge = [UInt8](repeating: 0xEE, count: SavedState.maxBytes + 1)
        var calls = 0
        let host = app().withSavedState(huge).onRestoreState { _, _ in calls += 1 }
            .onSaveState { $0 == 0 ? [] : huge }.intoSavedStateRuntime()
        #expect(!host.restoreSavedState([]))
        #expect(!host.restoreSavedState(huge))
        #expect(host.saveState() == nil)
        host.state = 1
        #expect(host.saveState() == nil)
        #expect(calls == 0)
        let late = app().intoSavedStateRuntime()
        #expect(!late.restoreSavedState([4]))
        #expect(late.setOnRestoreState { state, bytes in state = Int(bytes[0]) })
        #expect(late.state == 4)
    }
}
