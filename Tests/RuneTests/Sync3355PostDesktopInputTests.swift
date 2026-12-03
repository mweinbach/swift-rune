import Foundation
import Testing
@testable import Rune
#if canImport(AppKit)
import AppKit
#endif

/// Post-merge desktop input follow-ups (s3-postmerge items 2, 3, 7): host lock / AltGr forwarding
/// (`39ebfbf6f`, `bcd0aec10`), cross-window in-app drag routing (`08fd995bc`, `a3a375c81`) and
/// `DragOperation.ask` resolution (`99f808675`).
@Suite struct Sync3355PostDesktopInputTests {
    // MARK: - Host KeyModifierState mappings (39ebfbf6f / bcd0aec10)

    @Test func appKitFlagsReportOnlyCapsLock() {
        #expect(HostKeyModifierState.appKit(modifierFlags: 0).isEmpty)
        let caps = HostKeyModifierState.appKit(modifierFlags: 1 << 16)
        #expect(caps.capsLock)
        #expect(!caps.numLock && !caps.scrollLock && !caps.altGraph && !caps.hyper && !caps.xkbMeta)
        // Shift (17), Control (18), Option (19), Command (20), numericPad (21), function (23): never lock / AltGr.
        let held: UInt = (1 << 17) | (1 << 18) | (1 << 19) | (1 << 20) | (1 << 21) | (1 << 23)
        #expect(HostKeyModifierState.appKit(modifierFlags: held).isEmpty)
        #expect(HostKeyModifierState.appKit(modifierFlags: held | (1 << 16)) == KeyModifierState().withCapsLock(true))
        #if canImport(AppKit) && os(macOS)
        #expect(HostKeyModifierState.appKitCapsLockFlag == NSEvent.ModifierFlags.capsLock.rawValue)
        #endif
    }

    @Test func win32BitsMapToggleLocksAndAltGr() {
        typealias B = HostKeyModifierState.Win32Bits
        #expect(HostKeyModifierState.win32(0).isEmpty)
        // Shift / Ctrl / Alt / Win alone never set extended flags.
        #expect(HostKeyModifierState.win32(1 | 2 | 4 | 8).isEmpty)
        #expect(HostKeyModifierState.win32(B.capsLockToggled) == KeyModifierState().withCapsLock(true))
        #expect(HostKeyModifierState.win32(B.numLockToggled) == KeyModifierState().withNumLock(true))
        #expect(HostKeyModifierState.win32(B.scrollLockToggled) == KeyModifierState().withScrollLock(true))
        // AltGr is Right Alt plus the synthetic Control (the host's `altGr` rule).
        #expect(!HostKeyModifierState.win32(B.rightAlt).altGraph)
        #expect(HostKeyModifierState.win32(B.rightAlt | B.control).altGraph)
        let all = HostKeyModifierState.win32(B.rightAlt | B.control | B.capsLockToggled | B.numLockToggled | B.scrollLockToggled)
        #expect(all == KeyModifierState().withCapsLock(true).withNumLock(true).withScrollLock(true).withAltGraph(true))
        #expect(!all.hyper && !all.xkbMeta)
    }

    @Test func linuxBitsMapLocksAndAltGr() {
        typealias B = HostKeyModifierState.LinuxBits
        #expect(HostKeyModifierState.linux(0).isEmpty)
        #expect(HostKeyModifierState.linux(1 | 2 | 4 | 8).isEmpty)
        #expect(HostKeyModifierState.linux(B.altGr) == KeyModifierState().withAltGraph(true))
        #expect(HostKeyModifierState.linux(B.capsLock) == KeyModifierState().withCapsLock(true))
        #expect(HostKeyModifierState.linux(B.numLock) == KeyModifierState().withNumLock(true))
        #expect(HostKeyModifierState.linux(B.scrollLock) == KeyModifierState().withScrollLock(true))
        // Bits match CRuneLinux.h (RuneLinuxAltGr = 16, RuneLinuxCapsLock = 32, ...).
        #expect([B.altGr, B.capsLock, B.numLock, B.scrollLock] == [16, 32, 64, 128])
    }

    @Test func xkbModifierStateBridgesToRuntimeState() {
        typealias Keys = WaylandKeymapKeys
        let state = Keys.ModifierState(capsLock: true, numLock: false, scrollLock: true, altGraph: true, hyper: true, xkbMeta: true)
        #expect(state.keyModifierState == KeyModifierState().withCapsLock(true).withScrollLock(true)
            .withAltGraph(true).withHyper(true).withXkbMeta(true))
        #expect(Keys.ModifierState().keyModifierState.isEmpty)
    }

    @Test func waylandModMasksAreTheInputLayersResolvedMasks() {
        typealias Keys = WaylandKeymapKeys
        #expect(Keys.ModMasks.self == XkbResolvedModMasks.self)
        #expect(Keys.ModMasks.fallback == XkbResolvedModMasks.fallback)
        let m1: UInt32 = 1 << 3, m3: UInt32 = 1 << 5, m4: UInt32 = 1 << 6
        // caps:hyper — S1's resolution feeds the layer-shell helpers straight through.
        let masks: Keys.ModMasks = XkbModMasks.resolve(XkbRawModMasks(alt: m1, superMod: m4, hyper: m3, mod1: m1, mod4: m4))
        let flags = Keys.keyModFlags(shift: false, ctrl: false, effective: m3, masks: masks)
        #expect(!flags.alt && !flags.logo)
        let ext = Keys.keyModifierState(Keys.XkbModifierProbe(capsActive: true, effective: m3), masks: masks).keyModifierState
        #expect(ext.hyper && ext.capsLock && !ext.xkbMeta)
    }

    // MARK: - Lock key maps (39ebfbf6f)

    @Test func lockKeysymsMapToLockKeys() {
        let expected: [(UInt32, Key)] = [
            (0xFFE5, .capsLock), (0xFF7F, .numLock), (0xFF14, .scrollLock), (0xFF7E, .modeChange), (0xFE08, .groupNext),
        ]
        for (sym, key) in expected {
            #expect(LinuxKeyMap.namedKeysym(sym) == key)
            #expect(LinuxKeyMap.translate(keysym: sym) == key)
            // The layer-shell `named_keysym` vocabulary agrees with the X11 / GDK map.
            #expect(WaylandKeymapKeys.lockKeysym(sym)?.key == key)
        }
        #expect(WaylandKeymapKeys.LockKey.allCases.map(\.key) == [.capsLock, .numLock, .scrollLock, .modeChange, .groupNext])
    }

    @Test func sdlAndWin32LockKeysMapToLockKeys() {
        #expect(LinuxDesktopKey.logical(0x40000039, mods: .none) == .capsLock)
        #expect(LinuxDesktopKey.logical(0x40000053, mods: .none) == .numLock)
        #expect(LinuxDesktopKey.logical(0x40000101, mods: .none) == .modeChange)
        #expect(LinuxDesktopKey.logical(0x40000047, mods: .none) == .scrollLock)
        #expect(Win32KeyMap.translate(virtualKey: 0x14) == .capsLock)
        #expect(Win32KeyMap.translate(virtualKey: 0x90) == .numLock)
        #expect(Win32KeyMap.translate(virtualKey: 0x1F) == .modeChange)
        #expect(Win32KeyMap.translate(virtualKey: 0x91) == .scrollLock)
    }

    // MARK: - DragOperation.ask (99f808675)

    @Test func dragOperationResolveFallsBackToAsk() {
        let ask: DragOperation = .ask
        #expect(ask.resolve(.none) == .ask)
        #expect(ask.resolve(Mods(alt: true, cmd: true)) == .ask)
        #expect(ask.resolve(Mods(shift: true, ctrl: true)) == .ask)
        // A concrete operation always wins over Ask; modifiers never pick Ask.
        #expect(DragOperation([.copy, .ask]).resolve(.none) == .copy)
        #expect(DragOperation([.move, .ask]).resolve(.none) == .move)
        #expect(DragOperation([.link, .ask]).resolve(.none) == .link)
        #expect(DragOperation([.move, .ask]).resolve(Mods(alt: true)) == .move)
        #expect(DragOperation([.copy, .move, .link, .ask]).resolve(Mods(alt: true, cmd: true)) == .link)
        // Ask outranks Swift's drop-target `.generic` bit.
        #expect(DragOperation([.generic, .ask]).resolve(.none) == .ask)
        #expect(DragOperation.generic.resolve(.none) == .generic)
        #expect(DragOperation().resolve(.none) == nil)
        #expect(DropInfo(allowed: .ask).defaultOperation == .ask)
    }

    @Test func x11OperationsBridgeAsk() {
        #expect(X11Xdnd.Operations(DragOperation.ask) == .ask)
        #expect(X11Xdnd.Operations(DragOperation([.copy, .ask, .generic])) == [.copy, .ask])
        #expect(X11Xdnd.Action.resolveForMods(X11Xdnd.Operations(DragOperation.ask), Mods()) == .ask)
    }

    // MARK: - Cross-window in-app drag routing (08fd995bc / a3a375c81)

    typealias Routing = CrossWindowAppDragRouting

    final class Peer {
        let takes: Bool
        var calls: [(Int32, Int32, Bool)] = []
        init(takes: Bool) { self.takes = takes }
        var deliver: (Int32, Int32, Bool) -> Bool {
            { [self] x, y, release in calls.append((x, y, release)); return takes }
        }
    }

    @Test func moveOutsideFansOutToEveryPeer() {
        let a = Peer(takes: false), b = Peer(takes: true), c = Peer(takes: false)
        var asked: Vec2?
        let outcome = Routing.route(.move(Vec2(460, 60)), outside: { asked = $0; return (860, 160) },
                                    lastOutside: { Issue.record("release-only"); return nil },
                                    peers: [a.deliver, b.deliver, c.deliver])
        #expect(asked == Vec2(460, 60))
        // Every peer is called (so stale hovers clear), even after one took it.
        for peer in [a, b, c] {
            #expect(peer.calls.count == 1)
            #expect(peer.calls.first?.0 == 860 && peer.calls.first?.1 == 160 && peer.calls.first?.2 == false)
        }
        #expect(outcome.deliveredRemote)
        // A move still reaches the source window.
        #expect(outcome.sourceHandlesEvent)
        #expect(Routing.wakesPendingWindows(.move(Vec2(460, 60)), after: outcome))
    }

    @Test func moveInsideOrWithoutDragIsNotRouted() {
        let a = Peer(takes: true)
        let outcome = Routing.route(.move(Vec2(10, 10)), outside: { _ in nil }, lastOutside: { nil }, peers: [a.deliver])
        #expect(a.calls.isEmpty)
        #expect(outcome == .passThrough)
        #expect(!Routing.wakesPendingWindows(.move(Vec2(10, 10)), after: outcome))
        // A single window never routes (or asks the runtime).
        let alone = Routing.route(.move(Vec2(900, 10)), outside: { _ in Issue.record("no peers"); return (1, 1) },
                                  lastOutside: { nil }, peers: [])
        #expect(alone == .passThrough)
        #expect(Routing.route(.other, outside: { _ in (1, 1) }, lastOutside: { (1, 1) }, peers: [a.deliver]) == .passThrough)
        #expect(a.calls.isEmpty)
    }

    @Test func releaseTakenRemotelySkipsSourcePointerUp() {
        let a = Peer(takes: false), b = Peer(takes: true)
        let outcome = Routing.route(.primaryRelease, outside: { _ in Issue.record("move-only"); return nil },
                                    lastOutside: { (475, 65) }, peers: [a.deliver, b.deliver])
        #expect(b.calls.first?.2 == true)
        #expect(a.calls.first?.2 == true)
        #expect(outcome.deliveredRemote)
        #expect(!outcome.sourceHandlesEvent)
        #expect(Routing.wakesPendingWindows(.primaryRelease, after: outcome))
    }

    @Test func releaseNobodyTookStillReachesSource() {
        let a = Peer(takes: false)
        let missed = Routing.route(.primaryRelease, outside: { _ in nil }, lastOutside: { (2000, 2000) }, peers: [a.deliver])
        #expect(a.calls.count == 1)
        #expect(!missed.deliveredRemote)
        #expect(missed.sourceHandlesEvent)
        // A release inside the source (no outside point) is the source's own drop.
        let inside = Routing.route(.primaryRelease, outside: { _ in nil }, lastOutside: { nil }, peers: [a.deliver])
        #expect(inside == .passThrough)
        #expect(Routing.wakesPendingWindows(.primaryRelease, after: inside))
    }

    @Test @MainActor func deliveryReportsTakeAndRedraw() {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 200), pixelScale: 1.0) { _, _ in
            el().size(300, 200)
        }
        _ = rt.frame(at: 0)
        // No desktop origin yet: nothing maps into the window.
        #expect(CrossWindowAppDragDelivery.deliver(to: rt, screenX: 150, screenY: 50, release: false, at: 0.1) == .ignored)
        rt.setWindowPixels((400, 0))
        // Outside the window with no hover: ignored, no redraw.
        #expect(CrossWindowAppDragDelivery.deliver(to: rt, screenX: 150, screenY: 50, release: false, at: 0.2) == .ignored)
        // Inside: taken (as a pointer move) and redrawn.
        let took = CrossWindowAppDragDelivery.deliver(to: rt, screenX: 450, screenY: 50, release: false, at: 0.3)
        #expect(took == CrossWindowAppDragDelivery(took: true, needsRedraw: true))
        #expect(rt.pointerPosition == Vec2(50, 50))
    }
}
