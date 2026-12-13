import Testing
@testable import Rune

@Suite("Android pressure and page reclamation") @MainActor
struct AndroidMemoryTests {
    @Test func levelsHaveIndependentReleaseAndWarningThresholds() {
        for level in [Int32.min, -1, 0, 1, 4] { #expect(AndroidTrimMemoryAction.classify(level) == nil) }
        let levels: [(Int32, AndroidTrimMemoryAction)] = [
            (5, .soft), (9, .soft), (10, .rest), (14, .rest), (15, .pressure), (19, .pressure),
            (20, .uiHidden), (39, .uiHidden), (40, .pressure), (60, .pressure), (80, .pressure),
            (Int32.max, .pressure)
        ]
        for (level, expected) in levels {
            let action = AndroidTrimMemoryAction.classify(level)
            #expect(action == expected)
            #expect(action?.releaseAll == (level >= 15))
            #expect(action?.invokeOnRest == (level >= 10))
            #expect(action?.invokeMemoryWarning == (expected == .pressure))
        }
    }

    @Test func machineRoutesWhileStoppedAndRejectsDestroyedReceivers() {
        var state = AndroidMachineState()
        func step(_ event: AndroidMachineEvent) -> [AndroidMachineEffect] {
            AndroidMachine.step(&state, event: event).array
        }
        _ = step(.started)
        _ = step(.surfaceCreated(widthPx: 320, heightPx: 480, scale: 1, dark: false))
        _ = step(.resumed)
        #expect(step(.trimMemory(4)).isEmpty)
        #expect(step(.trimMemory(5)) == [.trimMemory(.soft)])
        #expect(step(.trimMemory(10)) == [.trimMemory(.rest)])
        _ = step(.paused)
        _ = step(.stopped)
        #expect(step(.trimMemory(20)) == [.trimMemory(.uiHidden)])
        _ = step(.surfaceDestroyed)
        #expect(step(.trimMemory(80)) == [.trimMemory(.pressure)])
        _ = step(.destroy)
        #expect(step(.trimMemory(80)).isEmpty)
    }

    @Test func softTrimKeepsRecentDesktopLayoutsWithoutDroppingVisibleImages() throws {
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        let app = App(title: "memory", size: Vec2(300, 2000), state: true) { expanded, _ in
            var rows: El<Bool> = col().sizeFull()
            rows = rows.child(el().size(10, 10).pixels(.fromRGBA(width: 1, height: 1, rgba: [80, 70, 60, 255])))
            for row in 0..<(expanded ? 80 : 1) {
                rows = rows.child(text("android-soft-trim-row-" + String(row)).size(290, 22))
            }
            return rows
        }
        pages.openPage(.fromApp("memory", app))
        pages.setViewport(Vec2(300, 2000), scale: 1)
        _ = pages.stepTopFrame()
        let rt = try #require((pages.topPage as? AndroidTypedPage<Bool>)?.underlyingRuntime)
        #expect(rt.textSystem.cachedLayoutCount >= 80)
        rt.update { expanded, _ in expanded = false }
        _ = pages.stepTopFrame()
        // During removal the final commit can still reference exiting rows.
        // Commit the single-row layout once after the exits retire.
        #expect(rt.nodeTextLayouts.count == 1 && rt.exitingTextLayouts.isEmpty)
        rt.markNeedsCommit()
        _ = pages.stepTopFrame()
        #expect(rt.textSystem.cachedLayoutCount >= 80)
        #expect(!pages.trimMemory(.soft))
        #if os(WASI) || arch(wasm32) || os(Android) || os(iOS)
        #expect(rt.textSystem.cachedLayoutCount <= 4)
        #else
        #expect(rt.textSystem.cachedLayoutCount >= 80)
        #endif
        #expect(rt.imagePacker.pageCount > 0)
        _ = pages.trimMemory(.rest)
        #expect(rt.textSystem.cachedLayoutCount <= 4)
    }

    @Test func hooksOrderAndVisibleImageRebuild() throws {
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        let app = App(title: "one", size: Vec2(100, 120), state: [String]()) { _, _ in
            el().size(50, 50).pixels(.fromRGBA(width: 1, height: 1, rgba: [25, 220, 110, 255]))
        }.onRest { state, _ in state.append("rest"); return false }
         .onMemoryWarning { state, _ in state.append("pressure"); return true }
        pages.openPage(.fromApp("one", app))
        pages.setViewport(Vec2(100, 120), scale: 1)
        _ = pages.stepTopFrame()
        let rt = try #require((pages.topPage as? AndroidTypedPage<[String]>)?.underlyingRuntime)
        #expect(rt.imagePacker.pageCount > 0)
        pages.trimMemory(.soft)
        #expect(rt.state.isEmpty)
        pages.trimMemory(.rest)
        #expect(rt.state == ["rest"])
        #expect(rt.imagePacker.pageCount > 0)
        #expect(pages.trimMemory(.pressure))
        #expect(rt.state == ["rest", "rest", "pressure"])
        #expect(rt.imagePacker.pageCount == 0)
        _ = pages.stepTopFrame()
        #expect(rt.imagePacker.pageCount > 0)
        pages.trimMemory(.uiHidden)
        #expect(rt.state == ["rest", "rest", "pressure", "rest"])
    }

    @Test func visitsCoveredPagesWithoutCreatingHiddenPages() throws {
        let pages = AndroidPageStack()
        defer { pages.shutdown() }
        #expect(!pages.trimMemory(.pressure))
        func page(_ title: String) -> AppWindowSpec<Int> {
            let app = App(title: title, size: Vec2(200, 100), state: 0) { _, _ in el() }
            return AppWindowSpec.fromApp(title, app)
                .onRest { n, _ in n += 1; return false }
                .onMemoryWarning { n, _ in n += 10; return false }
        }
        let dormant = AndroidTypedPage(spec: page("never"), handle: WindowHandle(key: "never"), secondary: true)
        #expect(!dormant.trimMemory(.pressure))
        #expect(dormant.underlyingRuntime == nil)
        pages.openPage(page("root"))
        let root = try #require(pages.topPage as? AndroidTypedPage<Int>)
        pages.openPage(page("front"))
        let front = try #require(pages.topPage as? AndroidTypedPage<Int>)
        pages.trimMemory(.pressure)
        #expect(root.underlyingRuntime?.state == 11)
        #expect(front.underlyingRuntime?.state == 11)
    }
}
