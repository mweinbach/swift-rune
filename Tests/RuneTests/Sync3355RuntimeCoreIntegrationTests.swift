import Foundation
import Testing
@testable import Rune

/// Cross-helper integration on sync/s1-runtime: upstream e8ce021c5 modal_scope_tests.rs
/// `scoped_modal_gates_key_layer_only_inside_host` needs both El.modalScope (e8ce021c5) and
/// El.keyLayer (1e4bd1e79), which landed on separate S1 helper branches.
@Suite("Sync3355 runtime core: modal scope × key layer")
struct Sync3355RuntimeCoreIntegrationTests {
    struct S {
        var modal = true
        var outsideLayer = false
        var modalLayer = false
        var log: [String] = []
    }

    private static func layer(_ key: String) -> El<S> {
        col().key(key).size(80, 30).keyLayer { s, ev, _ in
            if ev.key == .arrowDown { s.log.append(key); return true }
            return false
        }
    }

    @Test("a scoped modal gates key layers only inside its host")
    func scopedModalGatesKeyLayerOnlyInsideHost() {
        let rt = Runtime<S>(state: S(), viewport: Vec2(360, 260)) { s, _ in
            var root: El<S> = col().wFull().hFull()
            if s.outsideLayer { root = root.child(Self.layer("outside-layer")) }
            var host: El<S> = col().key("host").size(260, 180).child(Self.layer("host-layer"))
            if s.modal {
                var drawer: El<S> = col().key("drawer").size(160, 100)
                    .modal(clickOutside: true) { $0.modal = false }
                    .modalScope("host")
                    .child(el().key("modal-btn").size(120, 28).role(.button).label("modal-btn").focusable(true)
                        .onKey { s, ev, _ in
                            if ev.key == .arrowDown { s.log.append("modal-btn"); return true }
                            return false
                        })
                if s.modalLayer { drawer = drawer.child(Self.layer("modal-layer")) }
                host = host.child(drawer)
            }
            return root.child(host)
        }
        var t = 0.016
        func frame() { _ = rt.frame(at: t); t += 0.016 }
        func press(_ key: Key) {
            _ = rt.keyDown(KeyEvent(key: key), at: t)
            for _ in 0..<4 { frame() }
        }
        frame()

        // host-layer is inside host but outside the drawer: inert, so Down reaches modal-btn.
        press(.arrowDown)
        #expect(rt.state.log == ["modal-btn"], "key layer inside an isolated host must be inactive")

        // outside-layer is outside host: stays active and handles Down.
        rt.update(at: t) { s, _ in s.outsideLayer = true }
        frame()
        press(.arrowDown)
        #expect(rt.state.log.last == "outside-layer", "key layer outside the host stays active")

        // modal-layer inside the drawer (later in tree order) takes priority over outside-layer.
        rt.update(at: t) { s, _ in s.modalLayer = true }
        frame()
        press(.arrowDown)
        #expect(rt.state.log.last == "modal-layer", "key layer inside the scoped modal is active")
    }
}
