#if canImport(UIKit) && !os(watchOS) || os(Linux)
import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Embedded UIKit host control")
struct RuneViewHandleTests {
    private final class Host: RuneViewCommands {
        var commands: [String] = []
        var insets: [Float] = []
        func wake() { commands.append("wake") }
        func pause() { commands.append("pause") }
        func resume() { commands.append("resume") }
        func setKeyboardInset(_ points: Float) { insets.append(points) }
        func receiveMemoryWarning() { commands.append("memory") }
        func scrollToTop() { commands.append("top") }
    }

    @Test func handleIsWeakAndDismantlingADisplacedHostKeepsTheReplacement() async {
        let handle = RuneViewHandle()
        let first = Host()
        handle.attach(first)
        handle.pause()
        weak var released: Host?
        do {
            let second = Host()
            released = second
            handle.attach(second)
            handle.detach(first)
            handle.resume()
            handle.scrollToTop()
            handle.memoryWarning()
            await Task.detached { handle.wake() }.value
            for _ in 0..<100 where second.commands.last != "wake" { await Task.yield() }
            #expect(second.commands == ["resume", "top", "memory", "wake"])
            #expect(first.commands == ["pause"])
        }
        #expect(released == nil)
        handle.resume()
        #expect(first.commands == ["pause"])
    }

    @Test func invalidInsetsClearTheOverlapAndDetachedHostsIgnoreRequests() {
        let host = Host()
        let handle = RuneViewHandle()
        handle.attach(host)
        for value: CGFloat in [120.5, -15, .nan, .infinity, 0] { handle.setKeyboardInset(value) }
        handle.detach(host)
        handle.setKeyboardInset(260)
        handle.pause()
        #expect(host.insets == [120.5, 0, 0, 0, 0])
        #expect(host.commands.isEmpty)
        #expect(!RuneViewHandle.openURLString("//malformed"))
    }

    @Test func keyboardOverlapUsesScreenCoordinatesAndCapsAtTheViewHeight() {
        let view = CGRect(x: 100, y: 80, width: 320, height: 480)
        func inset(_ keyboard: CGRect) -> CGFloat {
            RuneKeyboardInset.overlapPoints(viewFrameInScreen: view, keyboardEndFrame: keyboard)
        }
        #expect(inset(CGRect(x: 0, y: 404, width: 640, height: 180)) == 156)
        #expect(inset(CGRect(x: 180, y: 300.5, width: 100, height: 110)) == 259.5)
        #expect(inset(CGRect(x: 421, y: 480, width: 240, height: 200)) == 0)
        #expect(inset(CGRect(x: 0, y: 0, width: 800, height: 820)) == 480)
        #expect(inset(CGRect(x: 0, y: 560, width: 240, height: 200)) == 0)
        #expect(inset(CGRect(x: 0, y: 350, width: 240, height: CGFloat.infinity)) == 0)
    }
}
#endif
