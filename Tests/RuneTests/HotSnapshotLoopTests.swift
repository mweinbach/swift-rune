// crates/rune/src/hot_tests.rs
import Foundation
#if canImport(Dispatch)
import Dispatch
#endif
import Testing
@testable import Rune

@Suite("Live patch sessions and persistent headless snapshots", .serialized)
struct HotSnapshotLoopTests {
    private final class Events: @unchecked Sendable {
        var a = 0
        var b = 0
        var generation: UInt64 = 0
    }

    @Test func eachPatchReachesEveryWindowOnceAndClosedWindowsLeave() {
        let hub = HotPatchHub()
        let events = Events()
        let first = hub.connect(wake: Waker {
            events.a += 1
            events.generation = hub.generation
        })
        var second: HotPatchSession? = hub.connect(wake: Waker { events.b += 1 })
        #expect(!first.pending)
        hub.patched()
        #expect(first.pending)
        #expect(second?.pending == true)
        #expect(first.changed())
        #expect(!first.changed())
        #expect(second?.changed() == true)
        #expect(second?.changed() == false)
        #expect(events.generation == 1)
        second = nil
        hub.patched()
        #expect(events.a == 2)
        #expect(events.b == 1)
        #expect(events.generation == 2)
        #expect(first.changed())
        let late = hub.connect(wake: Waker())
        #expect(!late.pending)
        hub.patched()
        #expect(late.changed())
        #expect(first.changed())
    }

    @Test func aPendingPatchKeepsHiddenWindowStaleUntilRebuild() {
        let hub = HotPatchHub()
        let events = Events()
        let rt = Runtime(state: 7, viewport: Vec2(100, 100), pixelScale: 1) { state, _ in
            el().key("state-\(state)-\(events.a)").size(10, 10)
        }
        rt.hotSetupHook = { _ in events.a += 1 }
        rt.enableHotPatches(from: hub)
        _ = rt.frame(at: 0)
        #expect(!rt.hasPendingCommit && !rt.isStale)
        hub.patched()
        #expect(rt.hasPendingCommit && rt.isStale)
        #expect(rt.pollHidden(at: 0))
        rt.poll = { _, _, _ in false }
        #expect(rt.pollHidden(at: 0))
        #expect(rt.hotGeneration == 0)
        _ = rt.frame(at: 0)
        #expect(rt.hotGeneration == 1)
        #expect(rt.find("state-7-1") != nil)
        #expect(!rt.hasPendingCommit && !rt.isStale)
        #expect(!rt.pollHidden(at: 0))
        _ = rt.frame(at: 1)
        #expect(events.a == 1)
        hub.patched()
        hub.patched()
        _ = rt.frame(at: 1.1)
        #expect(events.a == 2)
        #expect(rt.hotGeneration == 3)
        rt.disableHotPatches()
        hub.patched()
        #expect(!rt.isStale)
    }

    @Test func incompleteInvalidAndRepeatedCommandsDoNotStealTheNextTap() throws {
        let rt = Runtime(state: 0, viewport: Vec2(100, 100), pixelScale: 1) { _, _ in
            el().key("button").sizeFull().onPress { $0 += 1 }
        }
        _ = rt.frame(at: 0)
        var cursor = HotControlCursor()
        #expect(cursor.consume(Data("{".utf8)) == nil)
        for malformed in [
            #"{"tap":"missing"}"#, #"{"tap":1}"#, #"{"scroll":null}"#,
            #"{"scroll":"down"}"#, #"{"scroll":[1,2]}"#, #"{"scroll":[1,2,3,4]}"#,
            #"{"scroll":[1,"bad",3]}"#, #"{"scroll":[1,2,1e100]}"#,
            #"{"scroll":[1,2,true],"pause":1,"quit":1,"step":false}"#
        ] {
            let parsed = cursor.consume(Data(malformed.utf8))
            let action = try #require(parsed)
            #expect(!action.quit && !cursor.paused)
            #expect(action.scroll == nil && action.step == nil)
            action.send(to: rt)
            _ = rt.frame(at: 0)
        }
        #expect(rt.state == 0)
        let input = Data(#"{"tap":"button","scroll":[10,10,20],"pause":true,"step":11,"id":7}"#.utf8)
        let parsed = cursor.consume(input)
        let action = try #require(parsed)
        #expect(cursor.paused)
        #expect(cursor.request as? Int == 7)
        #expect(action.step == 10)
        #expect(action.scroll?.2 == 20)
        action.send(to: rt)
        _ = rt.frame(at: 0)
        #expect(rt.state == 1)
        #expect(cursor.consume(input) == nil)
        #expect(cursor.consume(Data(#"{"id":7,"pause":true,"step":11,"scroll":[10,10,20],"tap":"button"}"#.utf8)) == nil)
        #expect(cursor.consume(Data(#"{"id":8,"step":-1}"#.utf8))?.step == 0)
        #expect(cursor.consume(Data(#"{"quit":true}"#.utf8))?.quit == true)
    }

    @Test func snapshotIsAHeadlessToolAndDiscoveryListsScenesInRegistrationOrder() throws {
        let args = try ToolingArgs.parseChecked(["--snap-on-patch", "out.png", "--window", "settings"])
        #expect(args.isHeadlessRequested)
        #expect(args.snapOnPatch == "out.png")
        #expect(args.windowName == "settings")
        for flag in ["--snap-on-patch", "--hot-control"] {
            #expect(throws: ToolingError.self) { try ToolingArgs.parseChecked([flag]) }
        }
        let app = App(size: Vec2(100, 60), state: ()) { _, _ in
            Issue.record("Listing scenes must not mount the view")
            return el()
        }
        .scene("zeta") { _, _ in }
        .scene("a/b") { _, _ in }
        .scene("zeta") { _, _ in }
        let discovery = try ToolingArgs.parseChecked(["--list-scenes", "--json"])
        #expect(discovery.json)
        let names = try HeadlessRunner.run(app, args: discovery).treeJSON
        #expect(try JSONDecoder().decode([String].self, from: names) == ["zeta", "a/b"])
    }

    #if !os(WASI)
    private func temporaryDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-hot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func guardedParkWritesAndReportsOccupiedDirectoriesSafely() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("park")
        var env = ["RUNE_HOT_PARK": target.path]
        let args = try ToolingArgs.parseChecked(["--hot"])
        #expect(throws: HotIOError.self) {
            try HotPatchHub.parkIfRequested(args, environment: env, executable: "/tmp/app")
        }
        env["RUNE_DEV_GUARDED"] = "1"
        #expect(try HotPatchHub.parkIfRequested(args, environment: env, executable: "/tmp/app"))
        #expect(try String(contentsOf: target, encoding: .utf8) == "/tmp/app")
        env["RUNE_HOT_PARK"] = dir.path
        do {
            _ = try HotPatchHub.parkIfRequested(args, environment: env, executable: "/tmp/new")
            Issue.record("An occupied directory is not a valid park file")
        } catch let error as HotIOError {
            #expect(error.message.contains(dir.path))
        }
        #expect(try String(contentsOf: target, encoding: .utf8) == "/tmp/app")
    }

    #if canImport(Dispatch)
    @Test func pausedStepsUseOneStateAndOneFixedTimePerRequest() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let control = dir.appendingPathComponent("control.json")
        let png = dir.appendingPathComponent("counter.png")
        let quit = Data(#"{"quit":true}"#.utf8)
        try Data(#"{"pause":true,"id":7,"step":0.25,"tap":"button"}"#.utf8).write(to: control)
        // Keep the test bounded even if a broken command fails to tap a key.
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            if finished.wait(timeout: .now() + 10) == .timedOut {
                try? quit.write(to: control, options: .atomic)
            }
        }
        defer { finished.signal() }
        let app = App(size: Vec2(90, 40), state: 0) { state, _ in
            if state > 0 {
                let command = state == 1 ? Data(#"{"id":8,"step":0.125,"tap":"button"}"#.utf8) : quit
                do { try command.write(to: control, options: .atomic) }
                catch { Issue.record("Could not advance snapshot request \(error)") }
            }
            return el().key("button").sizeFull().onPress { $0 += 1 }
                .child(el().key("count-\(state)").size(4, 4))
        }
        let args = try ToolingArgs.parseChecked(["--hot", "--snap-on-patch", png.path, "--hot-control", control.path,
                                                 "--scale", "1", "--force-cpu"])
        let last = try HeadlessRunner.run(app, args: args)
        let data = try Data(contentsOf: dir.appendingPathComponent("counter.json"))
        #expect(last.treeJSON == data)
        let tree = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let metadata = try #require(tree["hot"] as? [String: Any])
        #expect(metadata["request"] as? Int == 8)
        #expect(tree["t"] as? Double == 0.375)
        let elements = try #require(tree["elements"] as? [[String: Any]])
        #expect(elements.compactMap { $0["key"] as? String }.contains("count-2"))
    }
    #endif

    @Test @MainActor func tryRunSnapsTheSelectedSecondaryWindowAtItsOwnSize() throws {
        let dir = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let control = dir.appendingPathComponent("control.json")
        let png = dir.appendingPathComponent("settings.png")
        try Data(#"{"quit":true}"#.utf8).write(to: control)
        var app = App(size: Vec2(120, 90), state: UInt8(0)) { _, _ in el().key("main-root").size(10, 10) }
        let secondary = App(size: Vec2(60, 40), state: UInt16(0)) { _, _ in
            el().key("settings-root").size(10, 10)
        }
        _ = app.window(AppWindowSpec.fromApp("settings", secondary))
        try app.args(["--hot", "--snap-on-patch", png.path, "--hot-control", control.path,
                      "--window", "settings", "--scale", "1", "--force-cpu"]).tryRun()
        let bytes = try Data(contentsOf: png)
        #expect(Array(bytes.dropFirst(16).prefix(8)) == [0, 0, 0, 60, 0, 0, 0, 40])
        let json = try Data(contentsOf: dir.appendingPathComponent("settings.json"))
        let tree = try #require(JSONSerialization.jsonObject(with: json) as? [String: Any])
        let elements = try #require(tree["elements"] as? [[String: Any]])
        #expect(elements.compactMap { $0["key"] as? String } == ["settings-root"])
        let metadata = try #require(tree["hot"] as? [String: Any])
        #expect(metadata["generation"] as? UInt64 == HotPatchHub.shared.generation)
        #expect(metadata["request"] is NSNull)
        #expect(metadata["pid"] as? Int32 == ProcessInfo.processInfo.processIdentifier)
        #expect((metadata["pixels_ns"] as? UInt64 ?? 0) > 0)
    }
    #endif
}
