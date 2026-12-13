import Testing
@testable import Rune

@Suite("VoiceOver Magic Tap")
struct MagicTapTests {
    private struct Model {
        var target = "player"
        var events: [String] = []
        var modal = false
        var playing = false
        var live = false
        var panic = false
        var taps = 0

        mutating func offer(_ key: String) -> Bool {
            events.append(key)
            return key == target
        }
    }

    private func player() -> Runtime<Model> {
        App(title: "Player", state: Model()) { state, _ in
            var root: El<Model> = col().key("player").sizeFull().onMagicTap { state, _ in state.offer("player") }
                .child(el().key("key").role("button").label("Play").size(80, 20).focusable()
                    .onPress { state in state.taps += 1 }
                    .onMagicTap { state, tx in
                        tx.liveOnly()
                        return state.offer("key")
                    })
                .child(col().key("group").size(100, 20)
                    .onMagicTap { state, _ in state.offer("group") }
                    .child(text("Track").key("caption").size(100, 20)))
                .child(el().key("disabled").role("button").label("Prev").size(80, 20).disabled(true)
                    .onMagicTap { state, _ in state.offer("disabled") })
                .child(col().key("inert").size(80, 20).inert()
                    .onMagicTap { state, _ in state.offer("inert") }
                    .child(text("Waiting").key("hidden").size(80, 20)))
            if state.modal {
                root = root.child(col().key("dialog").role("dialog").label("Sheet").size(180, 60).modalTrap()
                    .onMagicTap { state, _ in state.offer("dialog") }
                    .child(el().key("confirm").role("button").label("OK").size(60, 24).focusable()))
            }
            return root
        }.onMagicTap { state, _ in state.offer("app") }.headlessRuntime(size: Vec2(260, 180))
    }

    @Test func focusChainStartsAtTheLeafThenBubblesAndFallsBackToTheApplication() {
        let rt = player()
        rt.frame(at: 0)
        rt.update { _, tx in tx.focus("key") }
        rt.frame(at: 0)
        #expect(rt.performMagicTap())
        #expect(rt.state.events == ["key", "player"])
        // The declining leaf's live-only flag must not affect the winning ancestor.
        #expect(rt.hasPendingCommit)
        rt.frame(at: 0.01)
        rt.state.events = []
        rt.state.target = "key"
        #expect(rt.performMagicTap())
        #expect(rt.state.events == ["key"] && !rt.hasPendingCommit)
        rt.state.events = []
        rt.state.target = "app"
        #expect(rt.performMagicTap())
        #expect(rt.state.events == ["key", "player", "app"])
        #expect(rt.state.taps == 0)
    }

    @Test func staticVoiceOverNodeOverridesFocusAndStaleTargetsSkipIt() {
        let rt = player()
        rt.frame(at: 0)
        rt.update { _, tx in tx.focus("key") }
        rt.frame(at: 0)
        rt.state.target = "group"
        #expect(rt.performMagicTapNode("caption"))
        #expect(rt.state.events == ["group"])
        for missing in ["missing", "#root", "#tooltip", "#announcer"] {
            rt.state.events = []
            #expect(!rt.performMagicTapNode(missing))
            #expect(rt.state.events == ["app"])
        }
    }

    @Test func disabledLeavesYieldToParentsAndInertOrModalBoundariesStopBubbling() {
        let rt = player()
        rt.frame(at: 0)
        #expect(rt.performMagicTapNode("disabled"))
        #expect(rt.state.events == ["player"])
        rt.state.events = []
        #expect(!rt.performMagicTapNode("hidden"))
        #expect(rt.state.events == ["app"])
        rt.update { state, tx in
            state.events = []
            state.modal = true
            state.target = "dialog"
            tx.focus("confirm")
        }
        rt.frame(at: 0.02)
        #expect(rt.performMagicTap())
        #expect(rt.state.events == ["dialog"])
        rt.state.target = "player"
        rt.state.events = []
        #expect(!rt.performMagicTap())
        #expect(rt.state.events == ["dialog", "app"])
        rt.state.events = []
        #expect(!rt.performMagicTapNode("caption"))
        #expect(rt.state.events == ["app"])
    }

    @Test func announcementsAndRecoveryFollowTheInputTransaction() {
        let rt = App(title: "Live", state: Model()) { state, _ in
            col().key("player").sizeFull()
                .onMagicTap { state, tx in
                    state.taps += 1
                    if state.panic { tx.reportPanic("magic tap", file: "Magic.swift", line: 41, column: 9); return true }
                    state.playing.toggle()
                    if state.live { tx.liveOnly() }
                    else { tx.announce(state.playing ? "Playing" : "Paused") }
                    return true
                }
                .child(el().key("button").role("button").label(state.playing ? "Pause" : "Play")
                    .size(90, 36).focusable())
        }.headlessRuntime(size: Vec2(200, 100))
        rt.recoverPanics(true)
        rt.frame(at: 0)
        rt.update { _, tx in tx.focus("button") }
        rt.frame(at: 0)
        rt.inMagicTap = true
        #expect(!rt.performMagicTap() && rt.state.taps == 0)
        rt.inMagicTap = false
        #expect(rt.performMagicTap())
        #expect(rt.state.playing && rt.hasPendingCommit && !rt.inMagicTap)
        rt.frame(at: 0.016)
        #expect(rt.element(byKey: "button")?.label == "Pause")
        rt.state.live = true
        #expect(rt.performMagicTap())
        #expect(!rt.state.playing && !rt.hasPendingCommit)
        let receiver = rt.element(byKey: "player")?.path ?? ""
        rt.capturePanicLocation(true)
        rt.state.panic = true
        #expect(!rt.performMagicTap())
        #expect(!rt.inMagicTap && rt.isPanicked)
        #expect(rt.panicReport?.location == "Magic.swift:41:9")
        #expect(rt.panicReport?.context == "element=\(receiver)")
        let calls = rt.state.taps
        #expect(!rt.performMagicTap() && rt.state.taps == calls)
    }

    @Test func ordinaryPressAndEmptyTurnsNeverDispatchMagicTap() {
        let empty = Runtime(state: (), viewport: Vec2(100, 80)) { _, _ in el() }
        empty.frame(at: 0)
        #expect(!empty.performMagicTap())
        #expect(!empty.performMagicTapNode("none"))
        let rt = player()
        rt.state.target = "app"
        rt.frame(at: 0)
        #expect(rt.performMagicTap())
        #expect(rt.state.events == ["app"])
        rt.state.events = []
        rt.pointerDown(at: Vec2(40, 10), at: 0.1)
        rt.pointerUp(at: Vec2(40, 10), at: 0.12)
        rt.frame(at: 0.14)
        #expect(rt.state.taps == 1 && rt.state.events.isEmpty)
    }

    @Test func immediateContainerRedeliveryIsSuppressedOnlyForTheDeclinedGesture() {
        var route = IOSMagicTapRoute()
        route.voiceOverFocus = "café"
        route.lostFocus("cafe\u{301}")
        #expect(route.voiceOverFocus != nil)
        route.lostFocus("café")
        #expect(route.voiceOverFocus == nil)
        #expect(route.begin(target: "leaf") == true)
        let first = route.markDeclined()
        #expect(!route.begin(target: nil) == true)
        #expect(route.begin(target: nil) == true)
        #expect(route.begin(target: "other") == true)
        let second = route.markDeclined()
        route.clearDecline(first)
        #expect(!route.begin(target: nil) == true)
        #expect(route.begin(target: "next") == true)
        let third = route.markDeclined()
        route.clearDecline(second)
        route.clearDecline(third)
        #expect(route.begin(target: nil) == true)
        route.voiceOverFocus = "leaf"
        _ = route.markDeclined()
        route.reset()
        #expect(route.voiceOverFocus == nil)
        #expect(route.begin(target: nil) == true)
    }
}
