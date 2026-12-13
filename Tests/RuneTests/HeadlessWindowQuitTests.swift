// crates/rune/src/tooling/headless/windows/quit_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Headless window pool quit and cleanup", .serialized)
struct HeadlessWindowQuitTests {
    private final class Log {
        var events: [String] = []
        var reasons: [QuitReason?] = []
        var ending: [Bool] = []
        var tokens: [QuitCleanup] = []
        var polls = 0
    }

    private let desktop = VirtualDesktop.single(scale: 1)

    private func app(_ key: String, log: Log) -> App<Log> {
        App(title: key, size: Vec2(120, 70), state: log) { _, _ in
            el().key("quit-\(key)").size(120, 70).onPress { _, tx in tx.quit() }
        }.onClose { state, _ in
            state.events.append("\(key):close")
            return true
        }.onQuit { state, _ in
            #expect(quitting())
            state.events.append("\(key):quit")
            state.reasons.append(quitReason())
            state.ending.append(sessionEnding())
        }
    }

    private func window(_ key: String, app: App<Log>) -> HeadlessHostedWindow<Log> {
        // These are independent top-level windows. App.window children have
        // an additional keep-running guarantee regardless of their key.
        HeadlessHostedWindow(spec: .fromApp(key, app), handle: nil, secondary: false,
            config: HeadlessPoolWindowConfig(args: ToolingArgs(), selected: key == "main",
                applyScene: true, scale: 1, dark: false, wake: HeadlessWakeSignal()))
    }

    private func pool(_ members: [HeadlessHostedWindow<Log>]) -> HeadlessWindowPool {
        HeadlessWindowPool(windows: members, args: ToolingArgs(), desktop: desktop, scale: 1,
                           dark: false, wake: HeadlessWakeSignal())
    }

    private func drain(_ host: HeadlessWindowPool, at t: Double) {
        _ = host.drainAll(args: ToolingArgs(), desktop: desktop, t: t, currentFrame: Int(t * 60))
    }

    @Test func secondaryBypassesVetoAndCloseAndSkipsFinishedMembers() {
        let log = Log()
        let main = window("main", app: app("main", log: log).keepRunning().onQuitRequest { state, _ in
            state.events.append("veto")
            return .defer
        })
        let child = window("child", app: app("child", log: log))
        let closed = window("closed", app: app("closed", log: log))
        let host = pool([main, child, closed])
        main.close()
        #expect(!main.finished && !main.visible)
        closed.close()
        #expect(closed.finished && log.events == ["main:close", "closed:close"])
        host.pointerCaptured = 1
        child.runtime.update { _, tx in tx.quit() }
        drain(host, at: 0.05)
        #expect(host.exited && host.quitting && !host.cleanupWaiting)
        #expect(host.active == nil && host.pointerCaptured == nil)
        #expect(host.windows.allSatisfy { $0.finished && !$0.visible })
        #expect(log.events == ["main:close", "closed:close", "main:quit", "child:quit"])
        #expect(log.reasons == [.user, .user])
        #expect(log.ending == [false, false])
        #expect(quitReason() == nil && !quitting())
    }

    @Test func deferredRequestDoesNotPreventFollowupProgrammaticQuit() {
        let log = Log()
        let main = window("main", app: app("main", log: log).onQuitRequestWithReason { state, reason, _ in
            #expect(!quitting() && quitReason() == reason)
            state.events.append("request")
            return .defer
        })
        let host = pool([main])
        let accepted = host.handleQuitRequest(.user, at: 0.1)
        #expect(!accepted && !host.quitting)
        main.runtime.update { _, tx in tx.quit() }
        drain(host, at: 0.2)
        #expect(host.exited && main.finished)
        #expect(log.events == ["request", "main:quit"])
    }

    @Test func inRequestQuitPreservesScopeAndRunsHooksExactlyOnce() {
        for sessionEnd in [true, false] {
            let log = Log()
            let main = window("main", app: app("main", log: log).onQuitRequest { _, tx in
                tx.quit()
                return sessionEnd ? .defer : .quit
            }.onQuitCleanup(.seconds(5)) { state, token, _ in
                state.events.append("cleanup")
                token.finish()
            })
            let host = pool([main])
            let reason: QuitReason = sessionEnd ? .sessionEnd : .user
            let accepted = host.handleQuitRequest(reason, at: 0.1)
            #expect(accepted && host.exited)
            drain(host, at: 0.1)
            #expect(log.events == (sessionEnd ? ["main:quit"] : ["main:quit", "cleanup"]))
            #expect(log.reasons == [reason])
            #expect(log.ending == [sessionEnd])
            #expect(!quitting() && quitReason() == nil)
        }
    }

    @Test func sharedCleanupHonorsVisibilityAndWaitsForEveryToken() {
        let log = Log()
        let primary = app("main", log: log).onQuitCleanup(.seconds(2)) { state, token, _ in
            #expect(quitting() && !sessionEnding())
            state.events.append("main:cleanup")
            state.tokens.append(token)
        }
        let main = window("main", app: primary)
        let child = window("child", app: app("child", log: log).keepVisibleDuringQuitCleanup()
            .onQuitCleanup(.seconds(5)) { state, token, _ in
                state.events.append("child:cleanup")
                state.tokens.append(token)
            })
        let host = pool([main, child])
        main.runtime.update { _, tx in tx.quit() }
        drain(host, at: 1)
        #expect(host.quitting && host.cleanupWaiting && !host.exited)
        #expect(!main.visible && child.visible && host.active == 1)
        #expect(host.cleanupDeadline == 6)
        #expect(log.events == ["main:quit", "child:quit", "main:cleanup", "child:cleanup"])
        guard log.tokens.count == 2 else { Issue.record("Expected two cleanup tokens"); return }
        primary.handle().show()
        child.runtime.update { _, tx in tx.quit() }
        child.closeRequested()
        drain(host, at: 2)
        #expect(!main.visible && child.visible && log.events.count == 4)
        log.tokens[0].finish()
        log.tokens[0].finish()
        drain(host, at: 4)
        #expect(!host.exited && host.quitCoordinator.remaining == 1)
        log.tokens[1].finish()
        #expect(host.wake.wait(timeout: 0.001))
        drain(host, at: 4.25)
        #expect(host.exited && !host.cleanupWaiting)
        #expect(host.windows.allSatisfy { $0.finished && !$0.visible })
        #expect(host.active == nil && quitReason() == nil)
    }

    @Test func virtualDeadlineAndSessionEndCloseOutstandingTokens() {
        for interrupt in [false, true] {
            let log = Log()
            let members = ["main", "peer"].map { key in
                window(key, app: app(key, log: log).onQuitCleanup(.milliseconds(key == "main" ? 120 : 500)) {
                    state, token, _ in state.tokens.append(token)
                })
            }
            let host = pool(members)
            host.beginQuit(.user, at: 2)
            drain(host, at: 2.499)
            #expect(host.cleanupWaiting && host.cleanupDeadline == 2.5)
            if interrupt {
                let answer = host.handleQuitRequest(.sessionEnd, at: 2.499)
                #expect(!answer)
            } else {
                drain(host, at: 2.5)
            }
            #expect(host.exited && host.cleanupDeadline == nil)
            _ = host.wake.wait(timeout: 0)
            for token in log.tokens { token.finish() }
            #expect(!host.wake.wait(timeout: 0.001))
            #expect(log.events == ["main:quit", "peer:quit"])
        }
    }

    @Test func zeroTimeoutSynchronousFinishAndRelaunchAreBounded() {
        for retain in [false, true] {
            let log = Log()
            let main = window("main", app: app("main", log: log).onQuitCleanup(retain ? .zero : .seconds(5)) {
                state, token, _ in
                if retain { state.tokens.append(token) } else { token.finish() }
            })
            let host = pool([main])
            main.runtime.update { _, tx in tx.setShell(.relaunch) }
            drain(host, at: 0)
            #expect(!host.quitting && log.events.isEmpty)
            main.runtime.update { _, tx in tx.quit() }
            drain(host, at: 0.05)
            #expect(host.exited && main.finished && log.events == ["main:quit"])
        }
    }

    @Test func scriptedQuitFlushesSidecarsAndStopsBothRunners() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for multi in [false, true] {
            let log = Log()
            var main = app("main", log: log).poll { state, _, _ in state.polls += 1; return false }
                .onQuitRequest { state, _ in state.events.append("veto"); return .defer }
            if multi { _ = main.window(.fromApp("child", app("child", log: log))) }
            let key = multi ? "child" : "main"
            let tree = directory.appendingPathComponent("\(key).tree.json")
            let clip = directory.appendingPathComponent("\(key).clip.json")
            var args = try ToolingArgs.parseChecked([
                "--force-cpu", "--duration", "10", "--fps", "60", "--scale", "1",
                "--tree", tree.path, "--clip-out", clip.path
            ])
            args.scriptArg = #"[{"t":0.05,"window":"\#(key)","type":"tap","key":"quit-\#(key)"}]"#
            let result = try HeadlessRunner.run(main, args: args)
            #expect(log.polls > 0 && log.polls < 30)
            #expect(log.events == (multi ? ["main:quit", "child:quit"] : ["main:quit"]))
            #expect(try Data(contentsOf: tree) == result.treeJSON)
            _ = try JSONSerialization.jsonObject(with: Data(contentsOf: clip))
        }
    }

    @Test func untilIdleWaitsForCleanupProgress() throws {
        let log = Log()
        let application = app("main", log: log).poll { state, _, _ in
            state.polls += 1
            if state.polls >= 12 { state.tokens.first?.finish() }
            return false
        }.keepVisibleDuringQuitCleanup().onQuitCleanup(.seconds(5)) { state, token, _ in
            state.tokens.append(token)
        }
        var args = try ToolingArgs.parseChecked([
            "--force-cpu", "--duration", "10", "--until-idle", "0.05", "--fps", "60", "--scale", "1"
        ])
        args.scriptArg = #"[{"t":0.02,"type":"tap","key":"quit-main"}]"#
        _ = try HeadlessRunner.run(application, args: args)
        #expect(log.polls >= 12 && log.polls < 30)
        #expect(log.tokens.count == 1 && log.events == ["main:quit"])
    }

    #if !os(WASI)
    @Test func realtimeWakeQuitsBeforeNextScheduledFrame() throws {
        let log = Log()
        let application = app("main", log: log)
        let handle = application.handle()
        let args = try ToolingArgs.parseChecked([
            "--force-cpu", "--realtime", "--duration", "30", "--fps", "0.2", "--scale", "1"
        ])
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.06) {
            handle.update { _, tx in tx.quit() }
        }
        let started = ProcessInfo.processInfo.systemUptime
        _ = try HeadlessRunner.run(application, args: args)
        #expect(ProcessInfo.processInfo.systemUptime - started < 3)
        #expect(log.events == ["main:quit"])
    }
    #endif
}
