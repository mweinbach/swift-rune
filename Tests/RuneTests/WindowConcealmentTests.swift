import Testing
@testable import Rune

struct WindowConcealmentTests {
    @Test func clickThroughZeroAlphaAndConcealmentEachDisableHitTesting() {
        for mask in 0..<8 {
            let hit = WindowConcealment.acceptsInput(
                clickThrough: mask & 1 != 0, concealed: mask & 2 != 0, zeroAlpha: mask & 4 != 0
            )
            #expect(hit == (mask == 0))
        }
    }

    private final class Host {
        var state = WindowConcealment()
        var visible = true
        var pass = false
        var zero = false
        var visualAccepted = true
        var hitAccepted = true
        var calls: [String] = []

        func apply(_ command: WindowConcealment.Command) -> Bool {
            state.apply(command, visible: visible, clickThrough: pass, zeroAlpha: zero,
                        visual: { self.calls.append("hide=\($0)"); return self.visualAccepted },
                        acceptsInput: { self.calls.append("input=\($0)"); return self.hitAccepted })
        }
    }

    @Test func liveHandleRoundTripPreservesClicksAndNeverQueuesAgainstUnboundWindows() {
        let handle = WindowHandle(key: "drag")
        #expect(!handle.isConcealed)
        #expect(!handle.setConcealed(true))
        #expect(!handle.setConcealed(false))
        let host = Host()
        handle.attachConcealment(host.apply)
        #expect(!handle.isConcealed)
        #expect(handle.setConcealed(true))
        #expect(handle.isConcealed)
        #expect(handle.setConcealed(true))
        #expect(host.calls == ["hide=true", "input=false"])
        host.calls.removeAll()
        #expect(handle.setConcealed(false))
        #expect(host.calls == ["hide=false", "input=true"])
        host.calls.removeAll()
        #expect(handle.setConcealed(true))
        host.pass = true
        #expect(handle.setConcealed(false))
        #expect(host.calls == ["hide=true", "input=false", "hide=false", "input=false"])
        host.calls.removeAll()
        #expect(handle.setConcealed(true))
        host.pass = false
        host.zero = true
        #expect(handle.setConcealed(false))
        #expect(host.calls == ["hide=true", "input=false", "hide=false", "input=false"])
        #expect(handle.setConcealed(true))
        handle.unbind()
        #expect(!handle.isConcealed)
        #expect(!handle.setConcealed(false))
        handle.attachConcealment(host.apply)
        #expect(handle.markClosed())
        #expect(!handle.isConcealed)
        #expect(!handle.setConcealed(true))
    }

    @Test func rejectedVisualAndInputChangesAreAtomicAndHideRestoresInput() {
        let host = Host()
        host.visible = false
        #expect(!host.apply(.set(true)))
        #expect(!host.apply(.set(false)))
        #expect(host.calls.isEmpty)
        host.visible = true
        host.visualAccepted = false
        #expect(!host.apply(.set(true)))
        #expect(!host.state.active)
        #expect(host.calls == ["hide=true"])
        host.calls.removeAll()
        host.visualAccepted = true
        host.hitAccepted = false
        #expect(!host.apply(.set(true)))
        #expect(!host.state.active)
        #expect(host.calls == ["hide=true", "input=false", "hide=false"])
        host.hitAccepted = true
        #expect(host.apply(.set(true)))
        host.visible = false
        host.hitAccepted = false
        host.calls.removeAll()
        #expect(!host.apply(.set(false)))
        #expect(host.state.active)
        #expect(host.calls == ["hide=false", "input=true", "hide=true"])
        host.hitAccepted = true
        host.calls.removeAll()
        #expect(host.apply(.hidden))
        #expect(!host.state.active)
        #expect(host.calls == ["hide=false", "input=true"])
        #expect(host.apply(.hidden))
        #expect(host.calls.count == 2)
    }

    #if os(macOS)
    @MainActor @Test func appKitWindowRestoresFractionalAlphaAndCurrentClickPolicy() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 10, y: 10, width: 120, height: 120),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let handle = WindowHandle(key: "mac")
        let effects = MacWindowEffects()
        effects.bindConcealment(handle, window: window)
        #expect(!handle.setConcealed(true))
        window.alphaValue = 0.375
        window.orderFrontRegardless()
        #expect(handle.setConcealed(true))
        #expect(window.isVisible && window.ignoresMouseEvents && window.alphaValue == 0)
        effects.setClickThrough(true, window: window)
        #expect(handle.setConcealed(false))
        #expect(window.ignoresMouseEvents && window.alphaValue == 0.375)
        effects.setClickThrough(false, window: window)
        #expect(handle.setConcealed(true))
        window.orderOut(nil)
        effects.didHide(window)
        #expect(!handle.isConcealed && !window.ignoresMouseEvents && window.alphaValue == 0.375)
    }
    #endif
}

#if os(macOS)
import AppKit
#endif
