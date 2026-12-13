#if os(Windows) || os(macOS) || os(Linux)
import Foundation
import Testing
@testable import Rune
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

@Suite("Single-instance relaunch")
struct InstanceRelaunchTests {
    @Test func normalRestartStripsOnlyOneShotInspectorAndReplayOptions() {
        #if os(Windows)
        let raw = OSString(units: [0xd800])
        #else
        let raw = OSString(bytes: [0xfe, 0xff])
        #endif
        let args: [OSString] = [
            "--theme", "dark", "--window-script", raw, "--", "--inspect-background",
            "--inspect-socket", "-", "--inspect-socket=ignored", raw, "",
            "--inspect-socket-name", "--window-script=replay.json", "--inspect-background=kept",
            "--window-script",
        ]
        #expect(InstanceRelaunch.filtered(args) == [
            "--theme", "dark", "--", raw, "", "--inspect-socket-name", "--inspect-background=kept",
        ])
        #expect(withoutRelaunchDrops(["--", "--inspect-socket", "-", "ok", "--inspect-background"]) == ["--", "ok"])
    }

    @Test func childGetsOneWaitAndOnlyItsOwnInspectorAndActivationState() {
        let previous = ["RUNE_RELAUNCH_AFTER": "35", "RUNE_INSTANCE_HANDED": "37",
                        "RUNE_INSPECT_SOCKET": "-", "RUNE_INSPECT_BACKGROUND": "1",
                        "DESKTOP_STARTUP_ID": "old", "XDG_ACTIVATION_TOKEN": "stale", "PATH": "/bin"]
        let handed = InstanceRelaunch.childEnvironment(previous, wait: RelaunchController.handedEnvVar,
                                                        parent: 8, token: "fresh", windows: false)
        #expect(handed == ["RUNE_INSTANCE_HANDED": "8", "XDG_ACTIVATION_TOKEN": "fresh", "PATH": "/bin"])
        let primary = InstanceRelaunch.childEnvironment(["Rune_Inspect_Socket": "-", "path": "root"],
                                                       wait: RelaunchController.afterEnvVar, parent: 6,
                                                       token: nil, windows: true)
        #expect(primary == ["RUNE_RELAUNCH_AFTER": "6", "path": "root"])
    }

    @Test func waitsCannotTargetSelfZeroOrMalformedPID() {
        #expect(RelaunchController.launchPID("7", own: 7) == nil)
        #expect(RelaunchController.launchPID("0", own: 7) == nil)
        #expect(RelaunchController.launchPID("7 ", own: 7) == nil)
        #expect(RelaunchController.launchPID("4294967296", own: 7) == nil)
        #expect(RelaunchController.launchPID("81", own: 7) == 81)
        #expect(RelaunchController.isProcessAlive(UInt32(bitPattern: ProcessInfo.processInfo.processIdentifier)))
        #expect(!RelaunchController.isProcessAlive(0))
    }

    @Test func windowsArgumentQuotingPreservesEmptyValuesSlashesAndWTF16() {
        let quote = InstanceRelaunch.windowsQuoted
        #expect(quote([]) == [34, 34])
        #expect(quote([0xd800, 32, 65, 92]) == [34, 0xd800, 32, 65, 92, 92, 34])
        #expect(quote([92, 34, 34]) == [34, 92, 92, 92, 34, 92, 34, 34])
        #expect(quote([92, 92, 46]) == [34, 92, 92, 46, 34])
    }

    @Test func impossibleOSStringsFailBeforeSpawning() {
        #expect(throws: InstanceRelaunch.Failure.self) {
            _ = try InstanceRelaunch.spawn(executable: "unused", arguments: ["a\0b"], directory: nil, environment: [:])
        }
    }

    #if os(Linux)
    @Test func realChildReceivesNonUTF8CallerDirectoryRawArgumentsAndToken() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = Array(root.path.utf8) + [47, 255]
        let cPath = path.map { CChar(bitPattern: $0) } + [0]
        try #require(mkdir(cPath, 0o700) == 0)
        defer { _ = rmdir(cPath) }
        let file = root.appendingPathComponent("receipt")
        let original = InstanceFrame.currentDirectory()
        let env = InstanceRelaunch.childEnvironment(["RUNE_INSPECT_SOCKET": "-", "OUT": file.path],
                                                    wait: RelaunchController.handedEnvVar,
                                                    parent: 88, token: "token", windows: false)
        // The script only prints positional arguments. The raw values are
        // passed separately from the command text, including an empty value.
        let script: OSString = #"{ printf '%s\000' "$@" "$RUNE_INSTANCE_HANDED" "$XDG_ACTIVATION_TOKEN" "$RUNE_INSPECT_SOCKET"; /bin/pwd -P; } > "$OUT""#
        let raw = OSString(bytes: [254, 34, 39, 92])
        let pid = try InstanceRelaunch.spawn(executable: "/bin/sh",
                                             arguments: ["-c", script, "child", raw, "", "--inspect-socket"],
                                             directory: OSString(bytes: path), environment: env)
        #expect(try InstanceRelaunch.collect(pid) == 0)
        let data = try Data(contentsOf: file)
        var expected = raw.bytes + [0, 0]
        expected += Array("--inspect-socket\088\0token\0\0".utf8)
        expected += path + [10]
        #expect(Array(data) == expected)
        #expect(InstanceFrame.currentDirectory() == original)
    }
    #endif
}
#endif
