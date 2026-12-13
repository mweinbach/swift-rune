// crates/rune/src/runtime/input/pointer/modified_press_tests.rs
import Testing
@testable import Rune

@Suite("Modifier-specific pointer presses")
struct ModifiedPressTests {
    private struct State {
        var events: [String] = []
        var point: PointerEvent?
        var button: PointerButton?
        var mods: Mods?
        var activation: PressActivation?
        var disabled = false
        var chord: Mods = .alt
    }

    private let point = Vec2(40, 30)

    @Test func pointerOnlyHandlerPreservesRoleAndCopiesRetainIndependentChords() throws {
        let first = TxHandler { (state: inout State) in state.events.append("old") }
        let last = TxHandler { (state: inout State) in state.events.append("new") }
        let row: El<State> = el().onPressWith(.none, first)
        #expect(!row.hasAuthoredHandlers)
        let alt = row.onPressWith(.alt, first)
        let newer = alt.onPressWith(.shift, first).onPressWith(.alt, last)
        #expect(alt.handlers.modifiedPresses.count == 1)
        #expect(alt.handlers.modifiedPresses.first?.handler === first)
        #expect(newer.handlers.modifiedPresses.map(\.mods) == [.shift, .alt])
        #expect(newer.handlers.modifiedPresses.last?.handler === last)
        #expect(newer.role == .group && !newer.focusable)
        #expect(!newer.handlers.hasPress)
        #expect(newer.handlers.matchingModifiedPress(.none, on: .mac) == nil)
        #expect(newer.onPress(first).role == .button)
    }

    @Test func everyAuthoredAndHeldModifierCombinationMatchesOnlyExactChords() {
        let flags: [Mods] = [.shift, .alt, .ctrl, .cmd, .logo]
        let variants = (0..<32).map { n in
            flags.indices.reduce(into: Mods.none) { result, i in
                if n & (1 << i) != 0 { result |= flags[i] }
            }
        }
        let handler = TxHandler.any { _ in }
        var mismatches = 0
        for platform in [KeyPlatform.mac, .linux, .windows] {
            for chord in variants {
                let row: El<State> = el().onPressWith(chord, handler)
                for held in variants {
                    let mac = platform == .mac
                    let primary = (mac ? held.logo : held.ctrl) || (held.cmd && !held.ctrl && !held.logo)
                    let expected = !chord.isEmpty && held.shift == chord.shift && held.alt == chord.alt &&
                        primary == (chord.cmd || (mac ? chord.logo : chord.ctrl)) &&
                        (mac ? held.ctrl == chord.ctrl : held.logo == chord.logo)
                    let match = row.handlers.matchingModifiedPress(held, on: platform)
                    if (match === handler) != expected { mismatches += 1 }
                }
            }
        }
        #expect(mismatches == 0)
    }

    @Test func reRegisteringAnAliasMovesItToTheEndOnEachPlatform() {
        let a = TxHandler.any { _ in }, b = TxHandler.any { _ in }
        let row: El<State> = el().onPressWith(.cmd, a).onPressWith(.ctrl, b).onPressWith(.cmd, a)
        #expect(row.handlers.modifiedPresses.map(\.mods) == [.ctrl, .cmd])
        #expect(row.handlers.matchingModifiedPress(.ctrl, on: .linux) === a)
        #expect(row.handlers.matchingModifiedPress(.cmd, on: .windows) === a)
        #expect(row.handlers.matchingModifiedPress(.ctrl, on: .mac) === b)
        #expect(row.handlers.matchingModifiedPress(.logo, on: .mac) === a)
    }

    private func runtime() -> Runtime<State> {
        let rt = Runtime<State>(state: State(), viewport: Vec2(200, 130), pixelScale: 1) { s, _ in
            let row: El<State> = el().key("row").size(160, 70).absolute(x: 20, y: 10)
                .pressScale(0.8).onPress { $0.events.append("plain") }
                .onPressingChange { s, p, _ in s.events.append(p ? "down" : "up") }
                .onPressWith(.cmd) { $0.events.append("cmd") }
                .onPressWith(.shift | .ctrl) { $0.events.append("shift-ctrl") }
                .onPressWith(s.chord) { s, tx in
                    s.events.append("chord")
                    s.mods = tx.mods
                    s.activation = tx.pressActivation()
                    s.button = tx.button
                    s.point = tx.pressPoint()
                }
                .disabled(s.disabled)
                .child(el().size(40, 40).absolute(x: 100, y: 10).key("child")
                    .onPress { $0.events.append("child") })
            return el().size(200, 130).child(row)
                .child(el().absolute(x: 0, y: 90).size(100, 30).key("focus").focusable().onPress { _ in })
        }
        rt.setKeyPlatform(.linux)
        rt.dispatchFocus(true, at: 0)
        _ = rt.frame(at: 0)
        return rt
    }

    private func click(_ rt: Runtime<State>, _ mods: Mods, _ t: Double, at point: Vec2? = nil) {
        let p = point ?? self.point
        rt.pointerDown(at: p, mods: mods, at: t)
        rt.pointerUp(at: p, mods: mods, at: t + 0.01)
        _ = rt.frame(at: t + 0.02)
    }

    @Test func captureUsesModifierAtDownLocalPointAtUpAndKeepsFocus() throws {
        let rt = runtime()
        click(rt, .none, 0.1, at: Vec2(50, 100))
        #expect(rt.focusedKey == "focus")
        rt.pointerDown(at: point, mods: .alt, at: 0.3)
        _ = rt.frame(at: 0.31)
        let path = try #require(rt.pressedPath)
        #expect(rt.state.events.isEmpty)
        #expect(rt.focusedKey == "focus")
        #expect(!rt.isNodePressedVisually(path: path, effectiveInert: false))
        rt.pointerUp(at: Vec2(42, 32), mods: .none, at: 0.32)
        _ = rt.frame(at: 0.33)
        #expect(rt.state.events == ["chord"])
        #expect(rt.state.mods == .alt && rt.state.button == .primary)
        #expect(rt.state.activation == .ordinary)
        let released = try #require(rt.state.point)
        #expect(released.windowX == 42 && released.windowY == 32)
        #expect(released.x == 22 && released.y == 22)
        #expect(rt.focusedKey == "focus")
        click(rt, .cmd, 1)
        click(rt, .ctrl, 2)
        click(rt, .ctrl | .shift, 3)
        click(rt, .shift, 4)
        #expect(rt.state.events == ["chord", "cmd", "cmd", "shift-ctrl", "down", "up", "plain"])
    }

    @Test func innerControlsAndBoundsWinAndChangedChordsReplaceOldHandlers() {
        let rt = runtime()
        click(rt, .alt, 1, at: Vec2(130, 40))
        rt.pointerDown(at: point, mods: .alt, at: 2)
        rt.pointerUp(at: Vec2(192, 90), mods: .alt, at: 2.02)
        _ = rt.frame(at: 2.1)
        #expect(rt.state.events == ["child"])
        rt.update { $0.chord = .logo; _ = $1 }
        _ = rt.frame(at: 3)
        click(rt, .logo, 4)
        click(rt, .alt, 5)
        #expect(rt.state.events == ["child", "chord", "down", "up", "plain"])
    }

    @Test func disablingOrRetiringAChordDuringCaptureNeverReplaysAPlainPress() {
        let rt = runtime()
        rt.pointerDown(at: point, mods: .alt, at: 1)
        rt.update { $0.disabled = true; _ = $1 }
        _ = rt.frame(at: 1.1)
        rt.pointerUp(at: point, mods: .alt, at: 1.2)
        _ = rt.frame(at: 1.3)
        #expect(rt.state.events.isEmpty)
        rt.update { $0.disabled = false; _ = $1 }
        _ = rt.frame(at: 2)
        rt.pointerDown(at: point, mods: .alt, at: 2.1)
        rt.update { $0.chord = .shift; _ = $1 }
        _ = rt.frame(at: 2.2)
        rt.pointerUp(at: point, mods: .alt, at: 2.3)
        _ = rt.frame(at: 2.4)
        #expect(rt.state.events.isEmpty)
    }

    @Test func siblingCoverBlocksModifiedGestureWhilePlainPressReachesAncestor() {
        let rt = Runtime<[Int]>(state: [], viewport: Vec2(200, 120), pixelScale: 1) { state, _ in
            var root: El<[Int]> = el().size(200, 120)
                .child(el().size(150, 100).onPress { $0.append(1) }
                    .child(el().size(80, 80).onPressWith(.alt) { $0.append(2) }))
            if state.count == 2 {
                root = root.child(el().key("popup").absolute(x: 0, y: 0).size(150, 100).hit())
            }
            return root
        }
        _ = rt.frame(at: 0)
        for (i, mods) in [Mods.none, .alt, .alt].enumerated() {
            let t = Double(i + 1)
            if i == 2 {
                // The popup was inserted by the previous input. Until its first visible
                // frame it is transparent and deliberately absent from the hit surface.
                _ = rt.frame(at: t - 0.01)
                #expect(rt.hitTest(at: point)?.node.el.keyId == "popup")
            }
            rt.pointerDown(at: point, mods: mods, at: t)
            rt.pointerUp(at: point, mods: mods, at: t + 0.01)
            _ = rt.frame(at: t + 0.02)
        }
        #expect(rt.state == [1, 2])
    }
}
