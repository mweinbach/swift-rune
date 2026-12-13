#if DEBUG && (os(macOS) || os(Linux) || os(Windows))
import Foundation
import Testing
import RuneRef
@testable import Rune

@Suite("Desktop dev-state window groups", .serialized)
@MainActor
struct WindowDevStateTests {
    @Test func byteDistinctWindowsRestoreTheirOwnMostRecentPayload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("state.bin")
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = "caf\u{e9}"
        let second = "cafe\u{301}"
        let environment = [DevState.stateFileEnv: file.path]
        let entries: WindowDevState.Entries = [(first, [1]), (second, [2]), (first, [3])]
        #expect(DevState.writeSnapshotFile(at: file, entries: entries))
        let group = try #require(WindowDevState(environment: environment))
        #expect(group.take(first) == [3])
        #expect(group.take(second) == [2])
        #expect(group.take(first) == nil)

        var payload: [UInt8] = []
        let hooks = DevStateHooks<[UInt8]>(save: { $0 }, restore: { $0 = $1 })
        #expect(DevState.writeSnapshotFile(at: file, entries: entries))
        #expect(DevState.writeSnapshotFile(at: file, entries: [(second, [4]), (first, [5])]))
        let path = DevStateDesktopHandoff.begin(hooks: hooks, windowKey: second,
                                                state: &payload, environment: environment)
        #expect(path == file)
        #expect(payload == [4])
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    @Test func aDirectoryIsNeverConsumedAsAStateFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sentinel = directory.appendingPathComponent("unrelated")
        try Data([1]).write(to: sentinel)
        #expect(DevState.takeSnapshotFile(at: directory).isEmpty)
        #expect(!DevState.writeSnapshotFile(at: directory, entries: []))
        #expect(!DevState.writeSnapshotFile(at: directory, entries: [("main", [9])]))
        #expect(try Data(contentsOf: sentinel) == Data([1]))
    }

    @Test func lengthsBeyondTheHostIntRangeAreRejectedBeforeSlicing() throws {
        let valid = try #require(DevState.encodeDesktopBundle([("a", [0])]))
        for offset in [8, 44, 48, 53] {
            var sample = valid
            sample.replaceSubrange(offset ..< offset + 4, with: [255, 255, 255, 255])
            let digest = Blake3.hash(Array(sample[44...]))
            sample.replaceSubrange(12 ..< 44, with: digest)
            #expect(DevState.decodeDesktopBundle(sample) == nil)
        }
    }

    @Test func keyedWindowsRestoreAfterSceneBeforeSetupAndView() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("state.bin")
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(DevState.writeSnapshotFile(at: file, entries: [("main", [44]), ("tools", [57])]))
        let group = try #require(WindowDevState(environment: [DevState.stateFileEnv: file.path]))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        var calls = [String]()
        var app = App<Int>("State", init: {
            calls.append("init")
            return 0
        }) { state, _ in
            calls.append("view=\(state)")
            return row()
        }.scene("pressed") { state, _ in
            calls.append("scene")
            state = 1
        }.devState(save: { [UInt8(clamping: $0)] }) { state, data in
            calls.append("restore=\(state)")
            state = Int(data.first ?? 0)
        }.setup { _ in calls.append("setup") }
        app.initialDevSnapshot = group.take("main")
        #expect(group.take("main") == nil)
        let runtime = app.makeRuntime(sceneName: "pressed")
        _ = runtime.frame(at: 0)
        #expect(calls.prefix(4).elementsEqual(["init", "scene", "restore=1", "setup"]))
        #expect(calls.contains("view=44"))
        #expect(runtime.state == 44)

        calls.removeAll()
        let spec = AppWindowSpec(app: app, key: "tools")
        let entry = TypedHostedWindowEntry(spec: spec, handle: WindowHandle(key: "tools"), secondary: true)
        #expect(entry.hasDevState)
        entry.initialDevSnapshot = group.take("tools")
        let other = entry.createRuntime(pixelScale: 1, systemDark: false, reducedMotion: false, waker: Waker())
        #expect(entry.initialDevSnapshot == nil)
        #expect(entry.saveDevState(runtimeObj: other) == [57])
        #expect(calls.prefix(2).elementsEqual(["init", "restore=0"]))
        group.start(wake: {})
        #expect(!group.drain { [] })
        group.finish { [("main", [45]), ("tools", [58])] }
        group.finish { Issue.record("duplicate state collection"); return [] }
        #expect(DevState.takeSnapshotFile(at: file) == ["main": [45], "tools": [58]])
    }

    @Test func noPathAndFailedLaunchDoNotCollectState() throws {
        #expect(WindowDevState(environment: [:]) == nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = directory.appendingPathComponent("state.bin")
        defer { try? FileManager.default.removeItem(at: directory) }
        let group = try #require(WindowDevState(environment: [DevState.stateFileEnv: file.path]))
        group.start(wake: {})
        group.finish(clean: false) { Issue.record("failed launch must not save"); return [] }
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }
}
#endif
