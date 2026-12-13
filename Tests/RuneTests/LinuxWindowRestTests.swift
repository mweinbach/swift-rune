#if os(Linux) && canImport(CRuneLinux)
import CRuneLinux
import Foundation
import RuneMotion
import Testing
@testable import Rune

@MainActor
@Suite("Window shell delivery while native draws are parked", .serialized)
struct LinuxWindowRestTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func nestedCloseHidesImmediatelyAndPublishesTheFollowUpRestHook() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let clipboard = Clipboard.memory()
        let app = App(title: "Rest", size: Vec2(200, 120), state: 0) { _, _ in
            el().sizeFull().bg(.white)
        }.cpuFirst(.only).keepRunning()
            .onRest { count, tx in
                count += 1
                if count == 1 {
                    tx.copyText("idle")
                    tx.setWindowTitle("idle")
                    tx.closeWindow()
                    tx.wakeAfter(5)
                } else {
                    tx.copyText("unseen")
                    tx.setWindowTitle("unseen")
                    tx.wakeAfter(1)
                }
                return false
            }.onClose { _, _ in
                #expect(clipboard.readRich().content.text == "idle")
                return true
            }
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.runtime.useClipboard(clipboard)
        session.start()
        try #require(rune_linux_is_shown(session.window))
        session.stepRest(.drew(now: 1, lowMemory: false), at: 1)
        session.stepRest(.woke(now: 10), at: 10)
        #expect(session.runtime.state == 0)
        session.stepRest(.woke(now: 11), at: 11)
        #expect(session.running)
        #expect(!rune_linux_is_shown(session.window))
        #expect(!app.handle().isVisible && !session.handle.isVisible)
        #expect(session.title == "unseen")
        #expect(clipboard.readRich().content.text == "unseen")
        #expect(session.runtime.pollWakeDeadline() == 12)
        #expect(session.nextFrame != nil)
        session.stepRest(.unseen, at: 11)
        #expect(session.runtime.state == 2)
        #expect(session.runtime.takeNativeShellAction() == .none)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
    func sustainedDrawingPromotesOnlyDueActiveTrimEffects() throws {
        try #require(rune_linux_group_begin() != 0)
        defer { rune_linux_group_end() }
        let app = App(title: "Active", size: Vec2(180, 100), state: 0) { _, _ in el().sizeFull() }
            .cpuFirst(.only)
            .onActiveTrim { count, tx in
                count += 1
                tx.setWindowTitle("trimmed")
                tx.wakeAfterKey(WakeKey(431), 0.5)
                return false
            }
        let session = try LinuxWindowSession(app: app, parsed: ToolingArgs())
        defer { session.finish() }
        session.start()
        session.stepRest(.drew(now: 0, lowMemory: false), at: 0)
        session.stepRest(.drew(now: 29, lowMemory: false), at: 29)
        session.stepRest(.woke(now: 29.9), at: 29.9)
        #expect(session.runtime.state == 0)
        session.stepRest(.woke(now: 30), at: 30)
        #expect(session.runtime.state == 1)
        #expect(session.title == "trimmed")
        #expect(session.runtime.pollWakeDeadline() == 30.5)
        #expect(session.nextFrame != nil)
        session.stepRest(.woke(now: 31), at: 31)
        #expect(session.runtime.state == 1)
    }
}
#endif
