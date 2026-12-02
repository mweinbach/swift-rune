import Foundation
import Testing
@testable import Rune

@Suite("Phase 1 Hot Reload Core", .serialized)
struct HotReloadCoreTests {
    private struct DemoState: Codable, Equatable, Sendable {
        var count: Int = 0
        var title: String = "v1"
    }

    @Test("HotFileWatcher detects direct writes, atomic rename saves, and nested files")
    func hotFileWatcherAtomicRenameAndSubdir() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("rune-hot-watcher-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let target = dir.appendingPathComponent("design.json")
        try Data("{\"v\":1}".utf8).write(to: target)

        final class Collector: @unchecked Sendable {
            let lock = NSLock()
            var events: [HotFileEvent] = []
            func append(_ batch: [HotFileEvent]) {
                lock.lock()
                events.append(contentsOf: batch)
                lock.unlock()
            }
            func snapshot() -> [HotFileEvent] {
                lock.lock()
                defer { lock.unlock() }
                return events
            }
        }

        let collector = Collector()
        let woke = Collector()
        let waker = Waker {
            woke.append([HotFileEvent(url: target, kind: .modified)])
        }

        let watcher = try HotFileWatcher(
            roots: [dir],
            extensions: ["json"],
            debounceMs: 20,
            waker: waker
        ) { batch in
            collector.append(batch)
        }
        watcher.start()
        defer { watcher.stop() }

        // Brief settle for FSEvents/inotify stream startup
        try await Task.sleep(for: .milliseconds(80))

        // Simulate atomic editor save: write sibling temp file and rename over target
        let temp = dir.appendingPathComponent("design.tmp")
        try Data("{\"v\":2}".utf8).write(to: temp)
        _ = try FileManager.default.replaceItemAt(target, withItemAt: temp)

        // Also create a nested directory + new file
        let nestedDir = dir.appendingPathComponent("tokens", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDir, withIntermediateDirectories: true)
        let nestedFile = nestedDir.appendingPathComponent("colors.json")
        try Data("{\"accent\":\"#ff0000\"}".utf8).write(to: nestedFile)

        // Wait up to 2s for debounced events
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            let seen = Set(collector.snapshot().map { $0.url.lastPathComponent })
            if seen.contains("design.json") && seen.contains("colors.json") {
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }

        let seenNames = Set(collector.snapshot().map { $0.url.lastPathComponent })
        #expect(seenNames.contains("design.json"))
        #expect(seenNames.contains("colors.json"))
        #expect(!woke.snapshot().isEmpty)
    }

    @Test("Runtime.hotSwap flushes memos/layout caches while preserving state and scroll offsets")
    func runtimeHotSwapFlushesCachesAndPreservesState() {
        var buildVersion = 1
        let rt = Runtime<DemoState>(
            state: DemoState(count: 42, title: "kept"),
            viewport: Vec2(400, 300),
            pixelScale: 2.0,
            systemDark: true
        ) { state, _ in
            col()
                .key("root")
                .w(400)
                .h(300)
                .child(
                    memo("card", state.count) {
                        col()
                            .key("scroller")
                            .w(400)
                            .h(120)
                            .scrollY()
                            .child(
                                text("v\(buildVersion)-\(state.count)")
                                    .key("label")
                                    .h(600)
                            )
                    }
                )
        }

        _ = rt.frame(at: 0.0)
        let scrollerPath = rt.element(byKey: "card")?.path
        #expect(scrollerPath != nil)
        #expect(rt.element(byKey: "label")?.text == "v1-42")

        // Simulate user scrolling and memo cache retention
        if let scrollerPath {
            rt.scrollOffsets[scrollerPath] = Vec2(0, 140)
        }
        _ = rt.frame(at: 0.1)

        // Swap view closure (same memo key & deps `state.count == 42`)
        buildVersion = 2
        rt.hotSwap(view: { state, _ in
            col()
                .key("root")
                .w(400)
                .h(300)
                .child(
                    memo("card", state.count) {
                        col()
                            .key("scroller")
                            .w(400)
                            .h(120)
                            .scrollY()
                            .child(
                                text("v2-reloaded-\(state.count)")
                                    .key("label")
                                    .h(600)
                            )
                    }
                )
        }, at: 0.2)

        _ = rt.frame(at: 0.2)
        #expect(rt.state.count == 42)
        #expect(rt.state.title == "kept")
        #expect(rt.element(byKey: "label")?.text == "v2-reloaded-42")
        if let scrollerPath {
            #expect(rt.scrollOffsets[scrollerPath]?.y == 140)
        }
    }

    @Test("Non-destructive hot error overlay preserves exact underlying element paths and NodeIds")
    func hotErrorOverlayPreservesUnderlyingPaths() {
        let rt = Runtime<DemoState>(
            state: DemoState(count: 7, title: "ok"),
            viewport: Vec2(500, 400),
            pixelScale: 2.0,
            systemDark: true
        ) { state, _ in
            col()
                .key("app_root")
                .w(500)
                .h(400)
                .child(text("Header").key("header"))
                .child(text("Count \(state.count)").key("counter"))
        }

        _ = rt.frame(at: 0.0)
        let headerBefore = rt.element(byKey: "header")
        let counterBefore = rt.element(byKey: "counter")
        #expect(headerBefore != nil)
        #expect(counterBefore != nil)

        // Show failure overlay
        rt.setHotOverlayStatus(.failed([
            HotBuildError(source: "swift", file: "Design.swift", line: 42, message: "cannot find 'foo' in scope")
        ]), at: 0.1)
        _ = rt.frame(at: 0.1)

        #expect(rt.element(byKey: "__rune_hot_overlay") != nil)
        #expect(rt.element(byKey: "header")?.path == headerBefore?.path)
        #expect(rt.element(byKey: "counter")?.path == counterBefore?.path)

        // Clear overlay
        rt.clearHotOverlay(at: 0.2)
        _ = rt.frame(at: 0.2)
        #expect(rt.element(byKey: "__rune_hot_overlay") == nil)
        #expect(rt.element(byKey: "header")?.path == headerBefore?.path)
        #expect(rt.element(byKey: "counter")?.path == counterBefore?.path)
    }

    @Test("RuntimeUISnapshot restores scroll offsets via authored-key fallback after reparenting")
    func uiSnapshotAuthoredKeyFallback() {
        let rt = Runtime<DemoState>(
            state: DemoState(),
            viewport: Vec2(400, 300),
            pixelScale: 2.0,
            systemDark: true
        ) { _, _ in
            col().key("root").w(400).h(300).child(
                col().key("feed").w(400).h(200).scrollY().child(el().h(900))
            )
        }
        _ = rt.frame(at: 0.0)
        let oldFeedPath = rt.element(byKey: "feed")!.path
        rt.scrollOffsets[oldFeedPath] = Vec2(0, 220)

        let snap = rt.captureUISnapshot()
        #expect(snap.scrollOffsetsByKey["feed"]?.y == 220)

        // Reparent `feed` inside a new wrapper container (changes path!)
        rt.hotSwap(
            view: { _, _ in
                col().key("root").w(400).h(300).child(
                    col().key("new_wrapper").w(400).h(250).child(
                        col().key("feed").w(400).h(200).scrollY().child(el().h(900))
                    )
                )
            },
            options: HotSwapOptions(settleMode: .keepScroll, reset: [.scroll, .memos]),
            at: 0.1
        )
        _ = rt.frame(at: 0.1)
        let newFeedPath = rt.element(byKey: "feed")!.path
        #expect(newFeedPath != oldFeedPath)

        rt.restoreUISnapshot(snap, at: 0.2)
        _ = rt.frame(at: 0.2)
        #expect(rt.scrollOffsets[newFeedPath]?.y == 220)
    }

    @Test("tx.invalidateMemoPrefixes invalidates Runtime.memo (not only MemoCache.shared)")
    func txInvalidateMemoPrefixesEvictsRuntimeMemo() {
        var buildCount = 0
        let rt = Runtime<DemoState>(
            state: DemoState(count: 1, title: "a"),
            viewport: Vec2(300, 200),
            pixelScale: 2.0,
            systemDark: true
        ) { state, _ in
            col().w(300).h(200).child(
                memo("design/card", state.count) {
                    buildCount += 1
                    return text("built-\(buildCount)").key("btn").onClick { _, tx in
                        tx.invalidateMemosByPrefix("design/")
                    }
                }
            )
        }

        _ = rt.frame(at: 0.0)
        #expect(buildCount == 1)

        // Trigger commit with prefix invalidation while state.count stays unchanged
        var tx = Tx()
        tx.invalidateMemosByPrefix("design/")
        rt.applyTx(tx, at: 0.1)
        rt.markNeedsCommit(settle: false)
        _ = rt.frame(at: 0.1)
        #expect(buildCount == 2)
    }

    @Test("Live theme update bumps themeRevision, exposes cx.theme(), and invalidates memoized views")
    func liveThemeUpdatesCxAndMemos() throws {
        var memoBuilds = 0
        let rt = Runtime<DemoState>(
            state: DemoState(),
            viewport: Vec2(300, 200),
            pixelScale: 2.0,
            systemDark: true
        ) { _, cx in
            let accentHex = cx.theme()?["accent"].map { "\($0.r)" } ?? "none"
            return col().w(300).h(200).child(
                memo("themed", 0) {
                    memoBuilds += 1
                    return text(accentHex).key("swatch")
                }
            )
        }

        _ = rt.frame(at: 0.0)
        #expect(memoBuilds == 1)
        #expect(rt.element(byKey: "themed")?.text == "none")

        let json = """
        {
          "dark": { "accent": "#ff0000" },
          "light": { "accent": "#0000ff" }
        }
        """
        let theme = try JsonTheme.fromJSON(json, dark: true)
        rt.setTheme(theme, at: 0.1)
        _ = rt.frame(at: 0.1)

        #expect(memoBuilds == 2)
        #expect(rt.currentThemeRevision == 1)
        #expect(rt.element(byKey: "themed")?.text != "none")
    }

    @Test("ToolingFlags includes hot-reload flags and parses --hot options")
    func toolingHotFlagsAndParsing() {
        let hotFlags = ToolingArgs.flags().filter { $0.feature == "hot" }
        let names = Set(hotFlags.map(\.name))
        #expect(names.contains("--hot"))
        #expect(names.contains("--hot-theme"))
        #expect(names.contains("--hot-knobs"))
        #expect(names.contains("--hot-shaders"))
        #expect(names.contains("--hot-script"))
        #expect(names.contains("--hot-snapshot-out"))
        #expect(names.contains("--hot-diff"))

        let parsed = ToolingArgs.parse([
            "--hot", "Sources/Design",
            "--hot-theme", "theme.json",
            "--hot-knobs", "knobs.json",
            "--hot-shaders", "Shaders",
            "--hot-script", "flow.json",
            "--hot-snapshot-out", "/tmp/snap.png",
            "--hot-diff", "golden",
        ])
        #expect(parsed.hotEnabled)
        #expect(parsed.hotPath == "Sources/Design")
        #expect(parsed.hotThemePath == "theme.json")
        #expect(parsed.hotKnobsPath == "knobs.json")
        #expect(parsed.hotShadersDir == "Shaders")
        #expect(parsed.hotScriptPath == "flow.json")
        #expect(parsed.hotSnapshotOutPath == "/tmp/snap.png")
        #expect(parsed.hotDiffBaseline == "golden")
    }
}
