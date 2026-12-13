// crates/rune/src/hot_tests.rs
import Foundation
import Testing
@testable import Rune

@Suite("Typed hot patch recovery", .serialized)
struct HotPatchRecoveryTests {
    enum Broken: Error { case body }

    @Test func failedViewRestoresDefaultsMemoScopeAndNestedStartupFunctions() throws {
        let hub = HotPatchHub()
        let view = HotViewPatch<Int>("view", hub: hub)
        let child = HotViewPatch<Int>("child", hub: hub)
        var patched = 0, original = 0, built = 0
        let color = Color(r: 0.1, g: 0.7, b: 0.4, a: 1)
        let ring = Color(r: 0, g: 0.6, b: 1, a: 1)
        let look = HelpLook.system(dark: false)
        let launchChild = child.view { _, _ in el().key("startup").size(30, 30) }
        child.install { _, _ in el().key("patched").size(30, 30) }
        view.install { state, cx in
            patched += 1
            cx.foreground(.white)
            cx.noFocusRescue()
            cx.timeScale(0.125)
            _ = cx.windowSize()
            let _: El<Int> = memo("card", deps: state) { el().size(1, 1).bg(.white) }
            throw Broken.body
        }
        let runtime = Runtime(state: 5, viewport: Vec2(200, 100), pixelScale: 1, view: view.view { state, cx in
            original += 1
            #expect(cx.envState.defaults.foreground == nil)
            #expect(!cx.envState.defaults.noFocusRescue)
            #expect(!cx.layoutCollector.windowSizeRead)
            cx.foreground(color)
            cx.focusRing(2, 1, ring)
            cx.helpLook(look)
            cx.pressCursor(.pointer)
            cx.disabledCursor(.notAllowed)
            cx.forceFocusRings()
            cx.webFocus()
            cx.pressOnReturn()
            cx.noFocusRescue()
            cx.keyboardFocusOnly()
            return col().sizeFull()
                .child(memo("card", deps: state) {
                    built += 1
                    return el().size(40, 40).onPress { $0 += 1 }
                })
                .child(launchChild(state, &cx))
        })
        runtime.enableHotPatches(from: hub)
        _ = runtime.frame(at: 0)
        #expect(patched == 1 && original == 1 && built == 1)
        #expect(runtime.timeScale == 1)
        #expect(runtime.viewDefaults.foreground == color)
        #expect(runtime.viewDefaults.focusRing == Outline(width: 2, offset: 1, color: ring))
        #expect(runtime.viewDefaults.help == look)
        #expect(runtime.viewDefaults.pressCursor == .pointer)
        #expect(runtime.viewDefaults.disabledCursor == .notAllowed)
        #expect(runtime.viewDefaults.forceFocusRings)
        #expect(runtime.viewDefaults.webFocus)
        #expect(runtime.viewDefaults.pressOnReturn)
        #expect(runtime.viewDefaults.noFocusRescue)
        #expect(runtime.viewDefaults.keyboardFocusOnly)
        #expect(runtime.find("startup") != nil)
        #expect(runtime.find("patched") == nil)
        let p = try #require(runtime.find("card"))
        #expect(p.x > 1 && p.y > 1)
        runtime.pointerDown(at: p, at: 0)
        runtime.pointerUp(at: p, at: 0)
        _ = runtime.frame(at: 0)
        #expect(runtime.state == 6)
        #expect(built == 2)
        view.install { state, cx in
            cx.timeScale(0.75)
            return launchChild(state, &cx)
        }
        #expect(runtime.isStale)
        _ = runtime.frame(at: 0.1)
        #expect(runtime.find("patched") != nil)
        #expect(runtime.timeScale == 0.75)
        #expect(runtime.state == 6)
    }

    @Test func failedIndexBuiltRowCanImmediatelyReuseItsMemoKey() {
        let hub = HotPatchHub()
        let row = HotRowPatch<Bool>("row", hub: hub)
        var attempts = 0, originals = 0
        row.install { state, index in
            if state && index == 0 && attempts == 0 {
                attempts += 1
                let _: El<Bool> = memo("content", deps: state) { el().size(1, 1) }
                throw Broken.body
            }
            return memo("content", deps: state) { el().wFull().h(40) }
        }
        let build = row.row { state, index in
            memo("content", deps: state) {
                if state && index == 0 { originals += 1 }
                return el().wFull().h(40)
            }
        }
        let rt = Runtime(state: false, viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            col().sizeFull().scrollY().child(col().key("rows").wFull().growth(.default).virtualRows(
                count: 20, estimatedRowHeight: 40, key: { _, i in "row-\(i)" }, build: build))
        }
        rt.enableHotPatches(from: hub)
        _ = rt.frame(at: 0)
        rt.update { state, _ in state = true }
        _ = rt.frame(at: 0.1)
        #expect(attempts == 1 && originals == 1)
        #expect(rt.find("row-0") != nil)
        rt.update { _, _ in }
        _ = rt.frame(at: 0.2)
        #expect(originals == 1)
    }

    @Test func pollKeyImeAndSetupReborrowTheLiveWindow() {
        let hub = HotPatchHub()
        let key = HotEventPatch<Int, KeyEvent, Bool>("on_key", hub: hub)
        let poll = HotEventPatch<Int, Double, Bool>("poll", hub: hub)
        let ime = HotEventPatch<Int, Ime, Bool>("ime", hub: hub)
        let setup = HotPatch<(Waker) throws -> Void>("setup", hub: hub)
        var setups = 0
        let rt = Runtime(state: 0, viewport: Vec2(100, 40), pixelScale: 1) { _, _ in
            el().sizeFull()
        }
        rt.hotSetupHook = setup.value { [weak rt] waker in
            setups += 1
            #expect(waker === rt?.waker)
            #expect(ThreadTextMeasurer.current.lent === rt?.textSystem)
        }
        rt.enableHotPatches(from: hub)
        rt.globalOnKey = key.event { state, event, _ in
            #expect(event.key == .escape)
            state += 1
            return true
        }
        rt.onIme = ime.event { state, event, _ in
            #expect(event == .commit("x"))
            state += 100
            return true
        }
        _ = rt.frame(at: 0)
        key.install { _, _, _ in throw Broken.body }
        poll.install { _, _, _ in throw Broken.body }
        ime.install { _, _, _ in throw Broken.body }
        setup.install { _ in throw Broken.body }
        _ = rt.frame(at: 0)
        #expect(setups == 1)
        #expect(rt.keyDown(KeyEvent(key: .escape), at: 0))
        #expect(rt.state == 1)
        rt.poll = poll.event { state, _, _ in
            state += 10
            return true
        }
        _ = rt.frame(at: 0.1)
        rt.poll = nil
        #expect(rt.state == 11)
        #expect(rt.dispatchIme(.commit("x"), at: 0.2))
        #expect(rt.state == 111)
        #expect(setups == 1)
    }

    @Test func ownedRequestsAreEvaluatedOnceAndStateSurvivesBothAttempts() {
        let hub = HotPatchHub()
        let field = HotEventPatch<[String], FieldMenuRequest, Void>("field", hub: hub)
        let popup = HotEventPatch<[String], PopupMenuRequest, Void>("popup", hub: hub)
        let enter = HotPatch<(inout [String]) throws -> Void>("enter", hub: hub)
        let close = HotHookPatch<[String], CloseResponse>("close", hub: hub)
        field.install { state, request, _ in
            state.append("try-" + request.fieldPath)
            throw Broken.body
        }
        popup.install { _, request, _ in
            _ = request.intoMenu()
            throw Broken.body
        }
        enter.install { _ in throw Broken.body }
        close.install { _, _ in throw Broken.body }
        let point = PointerPress(window: .zero, local: .zero, elementSize: .zero)
        var count = 0, seen = [String](), tx = Tx()
        func make() -> FieldMenuRequest {
            count += 1
            return FieldMenuRequest(fieldPath: "owned", point: point, menu: PopupMenu(entries: []))
        }
        enter.state { $0.append("enter") }(&seen)
        field.event { state, request, _ in state.append(request.fieldPath) }(&seen, make(), &tx)
        let request = PopupMenuRequest(menu: PopupMenu(entries: []), anchor: .point(0, 0), point: point)
        popup.event { state, event, _ in
            #expect(event == request)
            #expect(event.isOpen())
            state.append("popup")
        }(&seen, request, &tx)
        let response = close.hook { state, _ in
            state.append("close")
            return .defer
        }(&seen, &tx)
        #expect(response == .defer)
        #expect(count == 1)
        #expect(seen == ["enter", "try-owned", "owned", "popup", "close"])
    }

    @Test func aFailedNamedSlotUsesTheOriginalViewAndKeepsItsEnvironment() {
        let slots = HotSubtreeRegistry()
        slots.registerPatch("panel") { (_: Int, cx: inout Cx<Int>) -> El<Int> in
            cx.timeScale(0.1)
            throw Broken.body
        }
        let runtime = Runtime(state: 0, viewport: Vec2(90, 80), pixelScale: 1) { state, cx in
            cx.hotSlot("panel", state: state, registry: slots) { _, _ in el().key("startup").sizeFull() }
        }
        _ = runtime.frame(at: 0)
        #expect(runtime.find("startup") != nil)
        #expect(runtime.timeScale == 1)
        slots.registerPatch("panel") { (_: Int, cx: inout Cx<Int>) -> El<Int> in
            cx.timeScale(0.5)
            return el().key("patched").sizeFull()
        }
        runtime.invalidate(at: 1)
        _ = runtime.frame(at: 1)
        #expect(runtime.find("patched") != nil)
        #expect(runtime.timeScale == 0.5)
    }
}
