#if os(macOS)
import AppKit
import QuartzCore
import Testing
@testable import Rune
import RuneMotion

@MainActor
@Suite("AppKit child views", .serialized)
struct MacNativeViewTests {
    private final class Root: NSView {
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }
    }
    private final class KeySpy: NSView {
        var count = 0
        override var acceptsFirstResponder: Bool { true }
        override var canBecomeKeyView: Bool { true }
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            count += 1
            return true
        }
    }

    private func offscreen() -> (NSWindow, NSView, CAMetalLayer) {
        _ = NSApplication.shared
        let bounds = NSRect(x: 0, y: 0, width: 300, height: 220)
        let window = NSWindow(contentRect: bounds, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let view = Root(frame: bounds)
        let layer = CAMetalLayer()
        view.wantsLayer = true
        view.layer = layer
        window.contentView = view
        layer.contentsScale = 1
        return (window, view, layer)
    }

    @Test func handedOffOnlyAfterSuccessfulSubmitAndReparentsWithoutLosingChild() throws {
        let (window, root, layer) = offscreen()
        let (nextWindow, nextRoot, nextLayer) = offscreen()
        defer { window.close(); nextWindow.close() }
        let slot = NativeView()
        let body = try #require(slot.containerView)
        #expect(slot.windowHandle() == Unmanaged.passUnretained(body).toOpaque())
        let child = NSView(frame: .zero)
        body.addSubview(child)
        #expect(slot.hasSubviews && !slot.inWindow)
        let runtime = Runtime<Int>(state: 0, viewport: Vec2(300, 220), pixelScale: 1) { _, _ in
            col().sizeFull().child(el().absolute(x: 20, y: 30).size(150, 80).rounded(12).nativeView(slot))
        }
        _ = runtime.renderFrame(at: 0)
        let first = MacNativeViews(), next = MacNativeViews()
        let failed: Bool? = first.present(runtime, in: root, layer: layer, synchronized: false) { _ in nil }
        #expect(failed == nil)
        #expect(!slot.inWindow)
        let synchronized = first.present(runtime, in: root, layer: layer, synchronized: false) { $0 }
        #expect(synchronized == true)
        #expect(body.window === window)
        #expect(child.frame == body.bounds)
        #expect(child.frame.size == NSSize(width: 150, height: 80))
        #expect(body.layer?.cornerRadius == 12)
        #expect(first.matches(runtime, in: root, scale: 1))
        let again = first.present(runtime, in: root, layer: layer, synchronized: false) { $0 }
        #expect(again == false)
        _ = next.present(runtime, in: nextRoot, layer: nextLayer, synchronized: false) { $0 }
        #expect(!first.matches(runtime, in: root, scale: 1))
        first.detach()
        #expect(body.window === nextWindow)
        #expect(slot.inWindow && slot.hasSubviews)
        next.detach()
        #expect(!slot.inWindow && slot.hasSubviews)
        child.removeFromSuperview()
        #expect(!slot.hasSubviews)
    }

    @Test func keyEquivalentsReachOnlyTheFocusedInteractiveSlot() throws {
        let (window, root, layer) = offscreen()
        defer { window.close() }
        let a = NativeView(), b = NativeView()
        let bodyA = try #require(a.containerView), bodyB = try #require(b.containerView)
        let first = KeySpy(frame: .zero), second = KeySpy(frame: .zero)
        bodyA.addSubview(first)
        bodyB.addSubview(second)
        let runtime = Runtime<Bool>(state: false, viewport: Vec2(300, 220), pixelScale: 1) { inert, _ in
            row().sizeFull().child(el().size(100, 80).nativeView(a).inert(inert))
                .child(el().size(100, 80).nativeView(b))
        }
        let host = MacNativeViews()
        defer { host.detach() }
        _ = runtime.renderFrame(at: 0)
        _ = host.present(runtime, in: root, layer: layer, synchronized: false) { $0 }
        let clip = try #require(bodyA.superview)
        let command = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command,
            timestamp: 0, windowNumber: window.windowNumber, context: nil, characters: "c",
            charactersIgnoringModifiers: "c", isARepeat: false, keyCode: 8))
        #expect(window.makeFirstResponder(root))
        #expect(!clip.performKeyEquivalent(with: command))
        #expect(window.makeFirstResponder(first))
        #expect(root.performKeyEquivalent(with: command))
        #expect(first.count == 1 && second.count == 0)
        #expect(window.makeFirstResponder(second))
        #expect(root.performKeyEquivalent(with: command))
        #expect(first.count == 1 && second.count == 1)
        #expect(window.makeFirstResponder(first))
        runtime.update(at: 0.1) { inert, _ in inert = true }
        _ = runtime.renderFrame(at: 0.1)
        _ = host.present(runtime, in: root, layer: layer, synchronized: false) { $0 }
        #expect(!clip.performKeyEquivalent(with: command))
        #expect(first.count == 1 && second.count == 1)
    }
}
#endif
