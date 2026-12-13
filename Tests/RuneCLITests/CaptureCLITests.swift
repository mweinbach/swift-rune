import Foundation
import Testing
import Rune
@testable import RuneCLI

@Suite("Capture commands and deterministic replay")
struct CaptureCLITests {
    private func workspace() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("rune-cap-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func sample() -> Runecap {
        var cap = Runecap()
        cap.identity.runeVersion = "0.0.1"
        cap.identity.buildID = "test\u{1b}[2J\nid"
        cap.semantic.revision = 13
        cap.semantic.nodes = [.init(id: 3, role: "group"), .init(id: 1, role: "button", staticName: "close")]
        cap.timelineElements = [.init(id: 1, initialQ: .init(0, 0, 100, 100, 1000))]
        cap.timelineFrames = [.init(relMS: -16, deltas: []), .init(relMS: 0, deltas: [
            .init(id: 1, mask: 3, values: .init(400, 100, 0, 0, 0), jump: true)
        ])]
        return cap
    }

    @Test func inspectAndCompareExitCodes() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a.runecap"), b = root.appendingPathComponent("b.runecap")
        var cap = sample()
        try Data(cap.encode()).write(to: a)
        let human = try RuneCLI.run(["capture", "inspect", a.path])
        #expect(!human.contains("\u{1b}"))
        #expect(human.contains(#"test\u{1b}[2J\nid"#))
        let report = try RuneCLI.run(["capture", "inspect", a.path, "--json"])
        #expect(report.contains(#""kind": "geometry_jump""#))
        #expect(report.contains(#""privacyStrict": true"#))
        #expect(try RuneCLI.run(["capture", "diff", a.path, a.path, "--json"]).contains(#""matched": true"#))
        cap.semantic.nodes.removeAll()
        try Data(cap.encode()).write(to: b)
        do {
            _ = try RuneCLI.run(["capture", "diff", a.path, b.path, "--json"])
            Issue.record("Compared distinct captures as a match")
        } catch let error as CLIError {
            #expect(error.code == 4)
            #expect(error.output.contains(#""captureId": 1"#))
            #expect(error.output.contains(#""kind": "removed""#))
        }
    }

    @Test func viewValidatesBeforeLaunchAndUsesTrustedPath() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("-sample.runecap")
        let viewer = root.appendingPathComponent("viewer with spaces")
        let args = ["capture", "view", "--json", "--dry-run", "--viewer-bin", viewer.path, "--", file.path]
        try Data([1, 2]).write(to: file)
        #expect(throws: CLIError.self) { try RuneCLI.run(args) }
        var cap = sample()
        try Data(cap.encode()).write(to: file)
        let report = try RuneCLI.run(args)
        #expect(report.contains(viewer.path))
        #expect(report.contains(file.path))
        #expect(report.contains(#""currentDir": null"#))
        let command = try CaptureCommand(["view", file.path, "--manifest-path", root.appendingPathComponent("Package.swift").path])
        let plan = try command.launchPlan(for: file.path, executable: nil, environment: [:])
        #expect(plan.executable == "swift")
        #expect(plan.directory?.path == root.path)
        #expect(plan.arguments.suffix(2) == ["--", file.path])
        #expect(throws: CLIError.self) { try CaptureCommand(["view", "--dry-run=false", file.path]) }
        #expect(throws: CLIError.self) { try CaptureCommand(["save", "--socket", "endpoint", "--out", "video.mov"]) }
    }

    @Test func replayFailureStatusesAndSparseNodeFields() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = root.appendingPathComponent("plan.json")
        func write(_ value: [String: Any]) throws {
            try JSONSerialization.data(withJSONObject: value).write(to: plan)
        }
        let args = ["replay", plan.path, "--json"]
        func failure(_ code: Int32, _ contains: String) throws {
            do {
                _ = try RuneCLI.run(args)
                Issue.record("Expected a replay failure with code \(code)")
            } catch let error as CLIError {
                #expect(error.code == code)
                #expect(error.output.contains(contains))
            }
        }
        try write([:])
        try failure(3, "missing_external_effects")
        var body: [String: Any] = [
            "effects": ["clock_dt_s": [0, 0.015], "seed": 3, "network_responses": [], "ipc_responses": [], "assets": []] as [String: Any],
            "steps": ["click", "click"],
        ]
        try write(body)
        try failure(5, "no_actual_revisions")
        #expect(try RuneCLI.run(args + ["--validate-only"]).contains("plan_valid_not_executed"))
        let baseline: [String: Any] = ["revision": 1, "nodes": [["id": 2, "name": "Å"] as [String: Any]]]
        let altered: [String: Any] = ["revision": 2, "nodes": [["id": 2, "name": "A\u{30a}"] as [String: Any]]]
        body["expectedRevisions"] = [baseline, baseline]
        body["actualRevisions"] = [baseline, altered]
        try write(body)
        try failure(4, #""stepIndex": 1"#)
        let actual = root.appendingPathComponent("actual.json")
        try JSONSerialization.data(withJSONObject: ["revisions": [baseline, baseline]]).write(to: actual)
        #expect(try RuneCLI.run(args + ["--actual-revisions", actual.path]).contains(#""revisionsChecked": 2"#))
    }

    @Test func signedZeroInRecordedGeometryAndOpacityDoesNotDiverge() throws {
        func snapshot(_ value: Any) -> [String: Any] {
            ["nodes": [["id": 8, "r": [value, 1.0, 4.0, 6.0], "o": value] as [String: Any]]]
        }
        let baseline = snapshot(0.0)
        let negativeZero = snapshot(-0.0)
        #expect(try SemanticDiff.compare(baseline, negativeZero) == nil)
        let difference = try SemanticDiff.compare(baseline, snapshot(0))
        #expect(difference?.changedFields == ["rect", "opacity"])
        #expect(try CLIJSON.encode(-0.0, pretty: false) == "-0.0")
    }

    @Test func invalidTimingsAreRejected() {
        let root: [String: Any] = [
            "effects": ["clock_dt_s": [true], "seed": 1, "network_responses": [], "ipc_responses": [], "assets": []] as [String: Any],
            "steps": ["input"],
        ]
        #expect(throws: CLIError.self) { try ReplayCommand.evaluate(root) }
    }

    @Test func replayRejectsEmptyBaselinesAndInvalidOverridesBeforeComparison() throws {
        let root = try workspace()
        defer { try? FileManager.default.removeItem(at: root) }
        let plan = root.appendingPathComponent("plan.json")
        let actual = root.appendingPathComponent("actual.json")
        let value = #"{"effects":{"clock_dt_s":[],"seed":0,"assets":[],"network_responses":[],"ipc_responses":[]},"steps":[],"expectedRevisions":[]}"#
        try Data(value.utf8).write(to: plan)
        let args = ["replay", plan.path, "--actual-revisions", actual.path]
        let cases = [
            ("null", "expected a JSON array of semantic snapshots"),
            (#"{"revisions":null,"actualRevisions":[]}"#, "expected a JSON array or an object"),
            ("[]", "replay plan has zero steps"),
        ]
        for (payload, diagnostic) in cases {
            try Data(payload.utf8).write(to: actual)
            do {
                _ = try RuneCLI.run(args)
                Issue.record("Replay accepted an invalid comparison")
            } catch let error as CLIError {
                #expect(error.message.contains(diagnostic))
            }
        }
    }
}
