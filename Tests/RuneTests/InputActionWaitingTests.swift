import Foundation
import Testing
@testable import Rune

/// Upstream `runtime/input/action_tests.rs`. Swift's direct handlers run immediately,
/// so a poll must still observe each action once. A virtual run supplies no input time.
@MainActor
@Suite("Polling queued user actions", .serialized)
struct InputActionWaitingTests {
    private struct Seen {
        var polls: [Bool] = []
        var handlers: [String] = []
        var timestamps = 0
        var waited = 0

        mutating func record(_ name: String, _ tx: Tx) {
            handlers.append(name)
            if tx.inputTime() != nil { timestamps += 1 }
            if tx.inputWaiting() { waited += 1 }
        }
    }

    private static func app() -> Runtime<Seen> {
        let rt = Runtime<Seen>(state: Seen(), viewport: Vec2(200, 200)) { _, _ in
            el().key("target").role(.button).label("Target").sizeFull()
                .onPress { s, tx in s.record("press", tx) }
                .onSecondaryPress { s, _, tx in s.record("secondary", tx) }
                .onMiddlePress { s, tx in s.record("middle", tx) }
                .onHoverChange { s, _, tx in s.record("hover", tx) }
                .onPointerMove { s, _, tx in s.record("move", tx) }
                .onMagnify { s, _, tx in s.record("magnify", tx); return true }
                .onRotate { s, _, tx in s.record("rotate", tx); return true }
                .onSmartMagnify { s, _, _, tx in s.record("smart", tx); return true }
                .onDropFiles { s, _, tx in s.record("files", tx) }
        }
        rt.poll = { s, _, tx in s.polls.append(tx.inputWaiting()); return false }
        _ = rt.frame(at: 0)
        _ = rt.frame(at: 0)
        return rt
    }

    @Test func directActionsAndObservers() throws {
        let rt = Self.app()
        var t = 0.1
        let p = Vec2(40, 50)
        func check(_ name: String, _ expected: Bool = true, source: SourceLocation = #_sourceLocation,
                   _ action: () throws -> Void) rethrows {
            let index = rt.state.polls.count
            try InputTime.withVirtualInput {
                try action()
                _ = rt.frame(at: t)
                t += 0.1
                _ = rt.frame(at: t)
                t += 0.1
            }
            #expect(rt.state.polls.dropFirst(index).elementsEqual([expected, false]), "\(name)", sourceLocation: source)
        }
        check("idle", false) {}
        check("move") { rt.pointerMove(to: p, at: t) }
        check("press") { rt.pointerDown(at: p, at: t); rt.pointerUp(at: p, at: t) }
        check("secondary") { rt.secondaryDown(at: p, at: t); rt.secondaryUp(at: p, at: t) }
        check("middle") {
            rt.buttonDown(at: p, button: .middle, at: t)
            rt.buttonUp(at: p, button: .middle, at: t)
        }
        check("leave") { rt.pointerLeave(at: t) }

        let down = KeyEvent(key: .arrowDown)
        let physical = PhysicalInput.key(key: .keyA, mods: .none, pressed: true, repeat: false)
        check("repeat key") { _ = rt.repeatKey(down, at: t) }
        check("physical key") { _ = rt.physicalInput(physical, at: t) }
        check("physical and logical") { _ = rt.physicalKeyInput(physical, key: down, base: "a", at: t) }
        check("ime") { _ = rt.ime(.commit("hi"), at: t) }
        check("magnify") { _ = rt.magnifyEvent(MagnifyEvent(delta: 0.2).at(40, 50), now: t) }
        check("rotate") { _ = rt.rotateEvent(RotateEvent(degrees: 15).at(40, 50), now: t) }
        check("smart") { _ = rt.smartMagnify(at: p, now: t) }
        check("tap") {
            rt.touchDown(id: 1, at: p, time: t)
            rt.touchUp(id: 1, at: p, time: t + 0.05)
        }
        let files = [URL(fileURLWithPath: "a.txt")]
        check("drag files") { rt.dragFiles(files, at: p, at: t) }
        check("leave files") { rt.dragFilesLeave(at: t) }
        check("already left", false) { rt.dragFilesLeave(at: t) }
        check("drop files") { _ = rt.dropFiles(files, at: p, at: t) }
        check("open", false) {
            rt.update(at: t) { _, tx in
                tx.openFile(FileDialogOptions()) { (s: inout Seen, _, tx) in s.record("dialog", tx) }
            }
        }
        try check("dialog answer") { try rt.resolveFileDialog(nil) }
        check("presence prompt", false) {
            rt.update(at: t) { _, tx in
                tx.requestUserPresence(.init("Unlock")) { (s: inout Seen, _, tx) in s.record("presence", tx) }
            }
        }
        try check("presence answer") { try rt.resolveUserPresence(.success(())) }
        check("accessibility") { #expect(rt.accessibilityAction("target", .press, at: t)) }
        check("invalid target", false) { #expect(!rt.accessibilityAction("missing", .press, at: t)) }
        let link = AccessibilityLink()
        link.activate()
        _ = try #require(link.service(runtime: rt, windowTitle: "Demo"))
        check("published action") {
            link.enqueueAction(nodeID: "target", action: .press)
            #expect(link.receive(runtime: rt))
        }
        check("focus loss", false) {
            rt.windowFocus(false, at: t)
            _ = rt.finishComposition(at: t)
            _ = rt.physicalInput(.focusLost, at: t)
        }
        check("focus gain", false) { rt.windowFocus(true, at: t) }
        #expect(rt.state.waited == 0)
        #expect(rt.state.timestamps == 0)
        for handler in ["press", "middle", "secondary", "hover", "move", "magnify", "rotate", "smart", "files", "dialog", "presence"] {
            #expect(rt.state.handlers.contains(handler))
        }
    }
}
