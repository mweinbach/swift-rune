import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@Suite("Context menu dismissal and repost suppression")
struct PopupDismissalTests {
    typealias Press = PopupDismissal.Press
    typealias Bounds = PopupDismissal.Bounds
    typealias Anchor = PopupDismissal.Anchor

    private func click(_ window: Int = 9, number: Int = 123, at time: Double = 20,
                       x: Double = 14, y: Double = 23) -> Press {
        Press(window: window, number: number, timestamp: time, x: x, y: y)
    }

    @Test func convertedWindowEdgesRespectFlippedAndBottomLeftViews() throws {
        let flipped = try #require(Bounds(x0: 10, y0: 30, x1: 18, y1: 20, flipped: true))
        #expect(flipped.contains(x: 10, y: 30))
        #expect(!flipped.contains(x: 10, y: 20))
        #expect(!flipped.contains(x: 18, y: 25))
        #expect(!flipped.contains(x: .nan, y: 25))
        let standard = try #require(Bounds(x0: 18, y0: 20, x1: 10, y1: 30, flipped: false))
        #expect(standard.contains(x: 10, y: 20))
        #expect(!standard.contains(x: 10, y: 30))
        #expect(!standard.contains(x: 18, y: 25))
        #expect(Bounds(x0: .infinity, y0: 20, x1: 10, y1: 30, flipped: false) == nil)
        #expect(Bounds(x0: 10, y0: 20, x1: 10, y1: 30, flipped: true) == nil)
    }

    @Test func nonconsumingPointerProbeAndOneMatchingLeftDown() throws {
        let bounds = try #require(Bounds(x0: 10, y0: 30, x1: 18, y1: 20, flipped: true))
        let anchor = Anchor(window: 9, bounds: bounds, uptime: 21, opened: click(number: 12), closed: click())
        var pending = PopupDismissal(pending: anchor)
        #expect(pending.peek(click()) == .suppress)
        #expect(pending.peek(click()) == .suppress)
        #expect(pending.step(click()) == .suppress)
        #expect(pending.step(click()) == .idle)
        #expect(anchor.matches(click(at: 24)))
        #expect(anchor.matches(click(number: 0, at: 21)))
        #expect(!anchor.matches(click(number: 0, at: 0)))
        #expect(!anchor.matches(click(number: 0, at: .nan)))
    }

    @Test func unrelatedPressDisarmsAndTheOpenStampCannotBecomeAnExactMatch() throws {
        let bounds = try #require(Bounds(x0: 10, y0: 30, x1: 18, y1: 20, flipped: true))
        let anchor = Anchor(window: 9, bounds: bounds, uptime: 21, opened: click(), closed: click())
        #expect(anchor.closeNumber == nil)
        let zero = Anchor(window: 9, bounds: bounds, uptime: 21, opened: nil, closed: click(number: 0))
        #expect(zero.closeNumber == nil)
        let other = Anchor(window: 9, bounds: bounds, uptime: 21, opened: nil, closed: click(14))
        #expect(other.closeNumber == nil)
        for press in [click(10), click(x: 45), click(at: 22), click(at: -1), click(y: .infinity)] {
            var pending = PopupDismissal(pending: anchor)
            #expect(pending.step(press) == .passAndDisarm)
            #expect(pending.step(click()) == .idle)
        }
    }

    #if os(macOS)
    @MainActor @Test func nativeMouseStampAndRecursiveTargetTeardown() throws {
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 9),
            modifierFlags: [], timestamp: 123, windowNumber: 0, context: nil, eventNumber: 7, clickCount: 1, pressure: 1))
        let press = try #require(Press(event))
        #expect(press.number == 7)
        #expect(press.x == 5 && press.y == 9)
        #expect(!MacPopupDismissal.willSuppress(event))
        let target = RuneNativeMenuTarget(itemId: "test", enabled: true, keysFirst: false) { _ in }
        let child = PopupMenu().item("test", "Test")
        let root = PopupMenu().submenu("More", child)
        let menu = root.buildNSMenu(target: target, action: #selector(RuneNativeMenuTarget.runeMenuAction(_:)))
        let item = try #require(menu.items.first?.submenu?.items.first)
        #expect(item.target === target)
        MacOSPopupMenuPresenter.clearMenuTargets(in: menu)
        #expect(item.target == nil)
        #expect(item.action == nil)
    }
    #endif
}
