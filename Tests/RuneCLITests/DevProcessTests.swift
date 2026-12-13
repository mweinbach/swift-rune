import Foundation
import Testing
import CRuneDev
@testable import RuneCLI
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

@Suite("Development children and loopback state handoff")
struct DevProcessTests {
    private final class Client: @unchecked Sendable {
        let pointer: OpaquePointer
        init(port: UInt16) throws {
            pointer = try #require(rune_dev_peer_connect("127.0.0.1", port))
        }
        func answer(_ saved: Bool, done: DispatchSemaphore) {
            DispatchQueue.global().async { [self] in
                defer { done.signal() }
                guard rune_dev_peer_wait_for_save(pointer) != 0 else {
                    Issue.record("missing SAVE message")
                    return
                }
                #expect(rune_dev_peer_reply(pointer, saved ? 1 : 0) != 0)
            }
        }
        deinit { rune_dev_peer_close(pointer) }
    }

    @Test func saveCollectsClientAcknowledgmentsAndReleasesTemporaryFiles() throws {
        var environment = ProjectEnvironment()
        environment.environment[DevStateHandoff.fileKey] = nil
        func check() throws -> URL {
            let handoff = try DevStateHandoff(using: environment)
            var process = CLIProcess(executable: "app", environment: ["APP":"x"])
            handoff.apply(to: &process)
            #expect(process.environment?["APP"] == "x")
            #expect(process.environment?["RUNE_DEV_STATE_CONTROL"] == "127.0.0.1:\(handoff.port)")
            #expect(process.environment?["RUNE_DEV_STATE_FILE"] == handoff.stateFile.path)
            #expect(!handoff.requestSave())
            let done = DispatchSemaphore(value: 0)
            let one = try Client(port: handoff.port), two = try Client(port: handoff.port)
            one.answer(false, done: done)
            two.answer(true, done: done)
            #expect(handoff.requestSave())
            #expect(done.wait(timeout: .now() + 2) == .success)
            #expect(done.wait(timeout: .now() + 2) == .success)
            #expect(!handoff.requestSave())
            try ProjectEnvironment.write("saved", to: handoff.stateFile)
            #expect(ProjectEnvironment.isFile(handoff.stateFile))
            return handoff.stateFile
        }
        let file = try check()
        #expect(!FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
    }

    @Test func deadlineIsSharedAndExternalFileSurvivesSession() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        var environment = scratch.environment()
        environment.environment[DevStateHandoff.fileKey] = "state.bin"
        try scratch.write("state.bin", "mine")
        do {
            let channel = try DevStateHandoff(using: environment)
            let silent = try Client(port: channel.port)
            #expect(!channel.requestSave(timeout: 0.04))
            #expect(rune_dev_peer_wait_for_save(silent.pointer) != 0)
            #expect(channel.stateFile.path == scratch.url("state.bin").path)
            #expect(rune_dev_peer_connect("192.0.2.1", channel.port) == nil)
            #expect(rune_dev_peer_connect("localhost", channel.port) == nil)
        }
        #expect(try scratch.read("state.bin") == "mine")
    }

    #if canImport(Darwin) || canImport(Glibc)
    private func wait(_ process: DevProcess) throws -> Int32 {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let code = try process.tryWait() { return code }
            Thread.sleep(forTimeInterval: 0.005)
        }
        throw CLIError("child did not exit")
    }

    @Test func isolatedChildReceivesArgumentsWithoutShellExpansionAndReturnsItsExitCode() throws {
        let scratch = try ProjectScratch()
        defer { scratch.remove() }
        let args = ["-c", #"printf '%s\n' "$TEST_VALUE" "$@" > child.txt; exit 17"#,
                    "demo", "", "space tab", "'quotes'", "$HOME", "a\\", "✓"]
        let process = try DevProcess(CLIProcess(executable: "sh", arguments: args, directory: scratch.directory,
                                               environment: ["PATH":"/bin:/usr/bin", "TEST_VALUE":"literal"]))
        #expect(try wait(process) == 17)
        #expect(process.id == nil)
        #expect(try process.tryWait() == nil)
        process.stop()
        #expect(try scratch.read("child.txt") == "literal\n\nspace tab\n'quotes'\n$HOME\na\\\n✓\n")
        #expect(throws: CLIError.self) {
            try DevProcess(CLIProcess(executable: "/bin/sh", arguments: ["a\u{0}b"]))
        }
        #expect(throws: CLIError.self) {
            try DevProcess(CLIProcess(executable: "missing-rune-tool-on-path"))
        }
    }

    @Test func childGroupStopAndInteractiveReapLeaveParentIntact() throws {
        let original = getpgrp()
        for interactive in [false, true] {
            let process = try DevProcess(CLIProcess(executable: "/bin/sh", arguments: ["-c", "exec sleep 20"]),
                                         interactive: interactive)
            let pid = Int32(try #require(process.id))
            #expect(getpgid(pid) == pid)
            #expect(getpgid(pid) != original)
            #expect(try process.tryWait() == nil)
            process.stop(timeout: 0.15)
            #expect(process.id == nil)
            #expect(try process.tryWait() == nil)
            #expect(getpgrp() == original)
            #expect(getpgid(pid) == -1)
        }
    }
    #endif
}
