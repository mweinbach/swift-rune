import XCTest
@testable import Rune

/// Port of upstream `crates/rune/src/runtime/key_capture_tests.rs`
/// `on_escape_beats_unfocused_on_key_while_on_key_capture_still_wins` (`d0e8fceed`):
/// `El.onEscape` runs before the unfocused window `onKey`, while `onKeyCapture` still wins.
final class Sync3355RuntimeInputEscapeOrderTests: XCTestCase {
    func testOnEscapeBeatsUnfocusedOnKeyWhileOnKeyCaptureStillWins() {
        struct Surface {
            var open = true
            var captureTakesEscape = true
            var log: [String] = []
        }
        let app = App<Surface>(title: "EscapeOrder", size: Vec2(200, 200), state: Surface()) { s, _ in
            var root: El<Surface> = col()
                .size(200, 200)
                .child(el().key("btn").size(40, 20).focusable(true))
            if s.open {
                root = root.child(
                    col().key("surface").size(80, 40).onEscape { s, _ in
                        s.log.append("on_escape")
                        s.open = false
                    }
                )
            }
            return root
        }
        .onKeyCapture { s, ev, _ in
            if ev.key == .escape && s.captureTakesEscape {
                s.log.append("capture")
                return true
            }
            return false
        }
        .onKey { s, ev, _ in
            if ev.key == .escape {
                s.log.append("on_key")
                return true
            }
            return false
        }
        let rt = app.makeRuntime()
        _ = rt.renderFrame(at: 0)
        XCTAssertNil(rt.focusedPath)

        // onKeyCapture still runs before El.onEscape.
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.01)
        _ = rt.renderFrame(at: 0.02)
        XCTAssertTrue(rt.state.open)
        XCTAssertEqual(rt.state.log, ["capture"])

        // Once onKeyCapture declines Escape, El.onEscape handles it before the unfocused onKey
        // (including held-key repeats while open, which are swallowed without firing either).
        rt.update(at: 0.03) { s, _ in s.captureTakesEscape = false }
        _ = rt.renderFrame(at: 0.04)
        _ = rt.keyDown(KeyEvent(key: .escape), isRepeat: true, at: 0.05)
        _ = rt.renderFrame(at: 0.06)
        XCTAssertTrue(rt.state.open, "a held Escape repeat is swallowed without firing onEscape or onKey")
        XCTAssertEqual(rt.state.log, ["capture"])

        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.07)
        _ = rt.renderFrame(at: 0.08)
        XCTAssertFalse(rt.state.open, "El.onEscape closes the surface before unfocused onKey")
        XCTAssertEqual(rt.state.log, ["capture", "on_escape"])

        // With no open onEscape surface, Escape reaches the unfocused onKey.
        _ = rt.keyDown(KeyEvent(key: .escape), at: 0.09)
        _ = rt.renderFrame(at: 0.10)
        XCTAssertEqual(rt.state.log, ["capture", "on_escape", "on_key"])
    }
}
