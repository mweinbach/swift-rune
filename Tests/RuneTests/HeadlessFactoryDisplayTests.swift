// crates/rune/src/tooling/headless.rs and virtual_desktop/displays.rs
import Foundation
import RuneRef
import Testing
@testable import Rune

@MainActor
@Suite("Legacy headless window factories", .serialized)
struct HeadlessFactoryDisplayTests {
    @Test func displayAndArgumentFactoriesReuseScriptedMonitorsAndPublishTheReport() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let input = directory.appendingPathComponent("input.json")
        let tree = directory.appendingPathComponent("tree.json")
        let original = HeadlessRun.current
        let extra = ToolingProcessArgs.extraArgs()
        defer {
            if let original { HeadlessRun.publish(original) } else { HeadlessRun.clearCurrent() }
            ToolingProcessArgs.setProcessExtra(extra)
        }
        let source = #"""
            {"displays":[{"id":21,"frame":[-300,40,300,480],"scale":2,"primary":true},
                         {"id":34,"frame":[0,0,960,540],"scale":1}],
             "events":[{"type":"mark","name":"captured","t":0}]}
            """#
        let args = ["--tree", tree.path, "--script", input.path, "--cpu", "--custom-launch-argument"]
        var calls = 0
        func windows(_ available: [DisplayInfo]) -> [AnyWindowSpec] {
            calls += 1
            #expect(available == displays())
            #expect(available == systemDisplays())
            #expect(available.map(\.id) == [.fromRaw(21), .fromRaw(34)])
            #expect(available.first?.position.0 == -600)
            #expect(available.first?.size.1 == 960)
            #expect(ToolingProcessArgs.extraArgs() == ["--custom-launch-argument"])
            // Launch must replay the validated input without reopening the file.
            try? FileManager.default.removeItem(at: input)
            let app = App<Void>(title: "main", size: Vec2(40, 40), state: ()) { _, _ in el().key("mounted") }
            return [AppWindowSpec.fromApp("main", app).boxed()]
        }
        for i in 0..<3 {
            try Data(source.utf8).write(to: input)
            HeadlessRun.clearCurrent()
            if i == 0 {
                try runWindows(arguments: args, windows)
            } else if i == 1 {
                try runWindowsWithArgs(arguments: args, windows)
            } else {
                try runWindowsWithArgs(arguments: args) { (parsed: ToolingArgs) in
                    #expect(parsed.scriptArg == input.path)
                    return windows(displays())
                }
            }
            let report = try #require(HeadlessRun.current)
            #expect(report.scriptPath == input.path)
            #expect(report.events.count == 1)
            #expect(calls == i + 1)
            try FileManager.default.removeItem(at: tree)
        }
    }

    @Test func windowsOpenedByTheFactoryParticipateBeforeTheSceneAndDesktopStart() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let desktop = directory.appendingPathComponent("desktop.png")
        let tree = directory.appendingPathComponent("tree.json")
        try Frame(width: 64, height: 64, rgba: Array(repeating: 255, count: 64 * 64 * 4)).writePNG(to: desktop)
        let app = App(title: "queued", size: Vec2(20, 20), state: 0) { state, _ in
            el().sizeFull().key("queued-\(state)")
        }.scene("active") { state, _ in state = 9 }
        for background in [[], ["--desktop", desktop.path]] {
            let args = ["--tree", tree.path, "--scene", "active", "--window", "queued", "--force-cpu"] + background
            _ = try tryRunWindowsWithArgsReport(arguments: args) { (_: ToolingArgs) in
                _ = RuneMultiWindow.openWindow(.fromApp("queued", app))
                return []
            }
            let data = try Data(contentsOf: tree)
            #expect(String(decoding: data, as: UTF8.self).contains("queued-9"))
            try FileManager.default.removeItem(at: tree)
        }
    }

    @Test func factoryQueueIsLocalAndAnEmptyFactoryCanOnlyListWindows() throws {
        let app = App(title: "caller", state: ()) { _, _ in el() }
        try RuneMultiWindow.withOpenedScope {
            let original = RuneMultiWindow.openWindow(.fromApp("caller", app))
            #expect(throws: (any Error).self) {
                try tryRunWindowsWithArgs(arguments: ["--duration", "0.1", "--force-cpu"]) { (_: ToolingArgs) in [] }
            }
            try tryRunWindowsWithArgs(arguments: ["--list-windows"]) { (_: ToolingArgs) in [] }
            let windows = RuneMultiWindow.takeOpened()
            #expect(windows.count == 1)
            #expect(windows.first?.handle === original)
        }
    }

    @Test func singleStaticWindowUsesItsOwnOutputAndDimensions() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let own = directory.appendingPathComponent("own.json")
        let inherited = directory.appendingPathComponent("inherited.json")
        let app = App<Void>(title: "window", size: Vec2(40, 40), state: ()) { _, _ in el().sizeFull() }
        let spec = AppWindowSpec.fromApp("window", app).args([
            "--force-cpu", "--size", "20x14", "--scale", "1", "--tree", own.path,
        ])
        let output = try RuneMultiWindow.runHeadless([spec.boxed()], args: .parse([
            "--tree", inherited.path, "--size", "36x24", "--scale", "2", "--force-cpu",
        ]))
        defer { HeadlessRun.clearCurrent() }
        #expect(output.finalFrame.width == 20 && output.finalFrame.height == 14)
        #expect(FileManager.default.fileExists(atPath: own.path))
        #expect(!FileManager.default.fileExists(atPath: inherited.path))
    }

    @Test func malformedInputDoesNotEnterTheFactory() {
        let extra = ToolingProcessArgs.extraArgs()
        defer { ToolingProcessArgs.setProcessExtra(extra) }
        var calls = 0
        #expect(throws: (any Error).self) {
            try runWindows(arguments: ["--tree", "unused", "--script", #"{"displays":[],"events":[]}"#]) { _ in
                calls += 1
                return []
            }
        }
        #expect(calls == 0)
    }
}
