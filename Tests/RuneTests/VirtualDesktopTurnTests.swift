// crates/rune/src/tooling/virtual_desktop/tests.rs
import Foundation
import RuneRef
import Testing
@testable import Rune

@Suite("Virtual desktop frame order", .serialized)
struct VirtualDesktopTurnTests {
    private func run<State>(
        _ app: App<State>, flags: [String], script: String? = nil
    ) throws -> (HeadlessRunner.Output, HeadlessRun) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-turns-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let desktop = dir.appendingPathComponent("paper.png")
        try Frame(width: 64, height: 64, rgba: Array(repeating: 255, count: 64 * 64 * 4)).writePNG(to: desktop)
        var argv = ["--desktop", desktop.path, "--scale", "1", "--fps", "60",
                    "--snap", dir.appendingPathComponent("shot.png").path] + flags
        if let script {
            let file = dir.appendingPathComponent("script.json")
            try Data(script.utf8).write(to: file)
            argv += ["--script", file.path]
        }
        var args = try ToolingArgs.parseChecked(argv)
        args.forceCPU = true
        defer { HeadlessRun.clearCurrent() }
        let output = try RuneMultiWindow.runHeadless([AppWindowSpec.fromApp("main", app).boxed()], args: args)
        return (output, try #require(headlessRun()))
    }

    private func window(_ name: String = "Main") -> App<Void> {
        App(title: name, size: Vec2(20, 20), state: ()) { _, _ in el().sizeFull().bg(.white) }
            .windowOptions(WindowOptions(hasShadow: false, borderless: true, position: (5, 7)))
    }

    @Test func evenASingleSnapshotChecksTheWholeDesktopCrop() throws {
        do {
            _ = try run(window(), flags: ["--frames", "1", "--crop", "48,48,32,32"])
            Issue.record("Expected a crop outside the desktop to be rejected")
        } catch {
            let message = String(describing: error)
            #expect(message.contains("--crop"))
            #expect(message.contains("outside the 64x64 frame"))
        }
    }

    @Test(arguments: ["single", "pool", "desktop"])
    func fileDialogRepliesDoNotAcquireASimulatedArrival(host: String) throws {
        final class Recorder { var stamps: [Double?] = [] }
        let log = Recorder()
        let app = App<Int>(title: "clock", size: Vec2(20, 20), state: 0) { _, _ in
            el().sizeFull().key("open").role(.button).onPress { _, tx in
                log.stamps.append(tx.inputTime())
                tx.openFile(FileDialogOptions()) { (state: inout Int, _: FileDialogResult, reply: inout Tx) in
                    state += 1
                    log.stamps.append(reply.inputTime())
                }
            }
        }.windowOptions(WindowOptions(hasShadow: false, borderless: true, position: (5, 7)))
        let script = #"""
            [
              {"type":"click","key":"open","t":0.01,"hold":0.02},
              {"type":"file-dialog","path":"/tmp/example.txt","t":0.1}
            ]
            """#
        if host == "desktop" {
            _ = try run(app, flags: ["--at", "0.2"], script: script)
        } else {
            let args = try ToolingArgs.parseChecked(["--at", "0.2", "--force-cpu", "--scale", "1", "--script", script])
            defer { HeadlessRun.clearCurrent() }
            if host == "single" { _ = try HeadlessRunner.run(app, args: args) }
            else { _ = try RuneMultiWindow.runHeadless([AppWindowSpec.fromApp("main", app).boxed()], args: args) }
        }
        #expect(log.stamps == [nil, nil])
    }

    @Test func aWindowOpenedOnReadyReceivesItsOwnReadyOnTheFollowingTurn() throws {
        final class Recorder {
            var events: [String] = []
            var childFramesAtReady: [HeadlessWindowFrame] = []
        }
        let log = Recorder()
        let child = window("Child").onReady { handle in
            log.events.append(handle.key)
            log.childFramesAtReady = headlessRun()?.windows.filter { $0.key == handle.key } ?? []
        }
        let main = window().onReady { handle in
            log.events.append(handle.key)
            RuneMultiWindow.openWindow(.fromApp("child", child))
        }
        let (output, report) = try run(main, flags: ["--realtime", "--at", "0.05"])
        #expect(output.windowKeys == ["main", "child"])
        #expect(log.events == ["main", "child"])
        let childFrame = try #require(log.childFramesAtReady.first)
        #expect(abs(childFrame.t - 1.0 / 60) < 0.000_001)
        #expect(report.windowsAt(0).map(\.key) == ["main"])
        #expect(report.windowsAt(0.05).map(\.key) == ["main", "child"])
    }

    @Test func resizeDeltaTracksItsOriginAndIdleFramesDoNotRepeat() throws {
        let (_, report) = try run(window(), flags: ["--at", "0.20"], script: #"""
            [
              {"type":"resize","t":0,"w":26,"h":28},
              {"type":"resize","t":0.05,"dw":10,"dh":-6,"dur":0.10}
            ]
            """#)
        let changes = report.windows.filter { $0.key == "main" }
        #expect(changes.first?.frame == [5, 7, 20, 20])
        #expect(report.windowsAt(0).first?.frame == [5, 7, 26, 28])
        #expect(report.windowsAt(0.20).first?.frame == [5, 7, 36, 22])
        #expect(changes.count > 3)
        for (a, b) in zip(changes, changes.dropFirst()) {
            #expect(a.frame != b.frame || a.focused != b.focused || a.visible != b.visible)
            #expect(a.frame[2] <= b.frame[2])
        }
    }

    @Test func applicationDeliveriesFailExplicitlyWithoutASingleWindow() throws {
        for (kind, script) in [
            ("open_url", #"[{"type":"open_url","url":"example://open"}]"#),
            ("service", #"[{"service":{"message":"readSelection","text":"hello"}}]"#)
        ] {
            do {
                _ = try run(window(), flags: ["--frames", "1"], script: script)
                Issue.record("Expected an explicit dispatch error for \(kind)")
            } catch {
                let message = String(describing: error)
                #expect(message.contains(kind))
                #expect(message.contains("without a desktop"))
            }
        }
    }
}
