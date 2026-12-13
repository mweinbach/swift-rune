import Foundation
import Testing
import RunePreview
@testable import RuneCLI

@Suite("Offline and live story preview commands")
struct PreviewCLITests {
    func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rune-preview-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func parseRepeatedWidthsAndRejectConflictingSources() throws {
        let command = try PreviewCommand(["--story", "Hello", "--width", "960,480", "--width=480",
                                          "--theme=light", "--scale=2.25", "--requires-jspi", "false",
                                          "--height=720", "--scene=home"])
        #expect(command.widths == [480, 960])
        #expect(!command.requiresJSPI)
        let file = URL(fileURLWithPath: "output.html")
        #expect(command.exportFlags(width: 480, file: file) == [
            "--scene", "home", "--html", file.path, "--size", "480x720", "--scale", "2.25", "--theme", "light",
        ])
        for args in [["--width", "0"], ["--width", "-8"], ["--scale", "nan"], ["--scale", "17"],
                     ["--requires-jspi=yes"], ["--theme", "sepia"], ["--verify", "."], ["--height", "0"],
                     ["--handoff-displacement", "-1"], ["--app-bin", "app", "--variant", "light"]] {
            do {
                _ = try PreviewCommand(["--story", "demo"] + args)
                Issue.record("Accepted invalid options \(args)")
            } catch let error as CLIError {
                #expect(error.code == 2)
            }
        }
    }

    @Test func rebuildAndCompareVerifiedBundles() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        let head = root.appendingPathComponent("head")
        let diff = root.appendingPathComponent("diff")
        let script = root.appendingPathComponent("steps.json")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: false)
        try "<style>p{color:red}</style><p>Hello</p>".write(to: source.appendingPathComponent("w320.html"), atomically: true, encoding: .utf8)
        try "<span>Large</span>".write(to: source.appendingPathComponent("960.html"), atomically: true, encoding: .utf8)
        try #"[{"t":0.125,"type":"tap","key":"save"}]"#.write(to: script, atomically: true, encoding: .utf8)
        let common = ["--story", "Responsive", "--no-git", "--head", source.path, "--json"]
        let first = try PreviewCommand(common + ["--width=320", "--out", head.path, "--head-ref=main"])
        var progress: [PreviewCommand.Stage] = []
        _ = try first.run { progress.append($0) }
        #expect(progress == [.validating, .head, .building, .writing, .complete])
        let second = try PreviewCommand(common + ["--baseline", head.path, "--out", diff.path,
                                                   "--script", script.path, "--handoff-displacement", "1.5"])
        progress.removeAll()
        let output = try second.run { progress.append($0) }
        #expect(progress == [.validating, .head, .baseline, .actions, .building, .writing, .complete])
        #expect(output.contains(#""has_baseline": true"#))
        let result = try loadManifest(from: diff)
        #expect(result.viewportWidths == [320, 960])
        #expect(result.scenario.git.baselineRef == "main")
        #expect(result.actions.count == 1)
        #expect(result.handoff.map(\.visualDisplacementPx) == [1.5, 1.5])
        #expect(result.notes.contains { $0.contains("[960]") })
        let verify = ["preview", "--verify", diff.path, "--json"]
        #expect(try RuneCLI.run(verify).contains(#""verified": true"#))
        let snapshot = try #require(result.viewports.first?.headHTML)
        try Data("tampered".utf8).write(to: diff.appendingPathComponent(snapshot))
        #expect(throws: (any Error).self) { try RuneCLI.run(verify) }
    }

    @Test func nestedInteractiveFilesAndSymlinkRefusal() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let nested = root.appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        for file in ["app_bg.wasm", "app.js", "index.js", "index.html", "app.js.map",
                     "types.d.ts", ".hidden", "assets/nested.bin"] {
            try Data(file.utf8).write(to: root.appendingPathComponent(file))
        }
        var budget = ByteBudget(limit: 16384)
        let opts = try PreviewCommand(["--story", "Demo", "--webgl2", "--no-webgpu"])
        let assets = try opts.loadInteractive(root.path, budget: &budget)
        #expect(assets.wasm.name == "app_bg.wasm")
        #expect(assets.entryJS.name == "app.js")
        #expect(assets.supportFiles.map(\.name) == ["assets/nested.bin", "index.js"])
        #expect(assets.supportsWebGL2 && !assets.requiresWebGPU)
        #if !os(Windows)
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("linked"), withDestinationURL: nested)
        #expect(throws: CLIError.self) { try opts.loadInteractive(root.path, budget: &budget) }
        #endif
    }

    @Test func unrelatedOutputDirectoryNeedsExplicitForce() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let unrelated = root.appendingPathComponent("keep.txt")
        try Data([7]).write(to: unrelated)
        try Data("<p>Sample</p>".utf8).write(to: root.appendingPathComponent("body.html"))
        let args = ["--story", "Demo", "--head", root.path, "--out", root.path, "--no-git"]
        #expect(throws: CLIError.self) { try PreviewCommand(args).run() }
        _ = try PreviewCommand(args + ["--force"]).run()
        #expect(try Data(contentsOf: unrelated) == Data([7]))
    }
}
