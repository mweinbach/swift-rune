// crates/rune/src/runtime/tests/placeholder_receiver.rs
import Testing
import RuneMotion
@testable import Rune

@Suite("Placeholder clearance follows matched input cards", .serialized)
struct LaunchReceiverTests {
    private struct State {
        var stage = 0
        var draft = TextEdit("draft body")
        var receiver = TextEdit("")
        var other = TextEdit("")
        var mountEditor = true
        var mountBubble = true
    }

    private static func input(_ path: WritableKeyPath<State, TextEdit>, key: String = "editor") -> El<State> {
        textInput(key: key, path).size(300, 40).font(TextStyle(size: 14))
            .placeholder(path == \State.other ? "Elsewhere" : "Ask…", color: .white)
    }

    private static func bubble(_ key: String = "bubble") -> El<State> {
        el().key(key).size(200, 40).bg(.white)
            .child(text("draft body").font(TextStyle(size: 14)).color(.black))
    }

    private func cards() -> Runtime<State> {
        let rt = Runtime(state: State(), viewport: Vec2(400, 500), pixelScale: 1) { s, _ in
            var root: El<State> = col().key("root").size(400, 500)
            if s.stage == 0 {
                root = root.child(col().key("draft-card").matched("card").wFull().h(120)
                    .child(Self.input(\State.draft)))
            } else {
                var dock: El<State> = col().key("docked-card").matched("card").wFull().h(120).gap(16)
                if s.mountEditor { dock = dock.child(Self.input(\State.receiver)) }
                if s.mountBubble { dock = dock.child(Self.bubble()) }
                root = root.child(dock)
            }
            return root.child(col().key("other-card").wFull().h(120).child(Self.input(\State.other)))
        }
        _ = rt.renderFrame(at: 0)
        _ = rt.renderFrame(at: 0)
        return rt
    }

    private func node(_ rt: Runtime<State>, _ selector: String) throws -> Runtime<State>.FlatNode {
        try #require(rt.flatNodes.first { FlightSelector.selects(selector, path: $0.path, key: $0.key) })
    }

    private func alpha(_ rt: Runtime<State>, _ id: NodeId) -> Float {
        rt.flightLaunches?.placeholderAlpha(id, now: rt.lastScaledAnimNow, reduced: rt.reducedMotion) ?? 1
    }

    private func ink(_ rt: Runtime<State>, _ frame: RenderFrame, _ id: NodeId) throws -> Float {
        let leaf = try #require(rt.mountedNode(id))
        let box = try #require(rt.presentedRectByPath[leaf.path])
        let scale = rt.inputScale()
        var maximum: Float = 0
        for glyph in frame.instances where glyph.params.y == KIND_GLYPH {
            let r = glyph.rect
            if r.x + r.z > box.left * scale, r.x < box.right * scale,
               r.y + r.w > box.top * scale, r.y < box.bottom * scale {
                maximum = max(maximum, glyph.fill.w)
            }
        }
        return maximum
    }

    @discardableResult
    private func send(_ rt: Runtime<State>, _ modify: (inout State, inout Tx) -> Void = { _, _ in }) -> RenderFrame {
        rt.update { state, tx in
            state.stage = 1
            modify(&state, &tx)
            tx.launch("draft-card/editor", to: "docked-card/bubble")
        }
        return rt.renderFrame(at: rt.currentTime + 1 / 60)
    }

    @Test func transferHoldsOnlyTheArrivingEditorAndDrainsAtRest() throws {
        let rt = cards()
        let source = try node(rt, "draft-card/editor").nodeId
        var frame = send(rt)
        let receiver = try node(rt, "docked-card/editor").nodeId
        let other = try node(rt, "other-card/editor").nodeId
        #expect(rt.flightLaunches?.placeholderBound(to: receiver) == source)
        #expect(alpha(rt, source) == 1)
        #expect(alpha(rt, receiver) == 0)
        #expect(alpha(rt, other) == 1)
        var blank = false
        var fading = false
        for _ in 0..<180 {
            frame = rt.renderFrame(at: rt.currentTime + 1 / 120)
            if try ink(rt, frame, receiver) == 0 { blank = true }
            let a = alpha(rt, receiver)
            if a > 0 && a < 1 { fading = true }
            if !rt.isAnimating { break }
        }
        #expect(blank && fading)
        #expect(alpha(rt, receiver) == 1)
        #expect(try ink(rt, frame, receiver) > 0)
        #expect(rt.flightLaunches?.holdsPlaceholder != true)
        _ = rt.renderFrame(at: rt.currentTime + 1 / 120)
        #expect(!rt.isAnimating)
    }

    @Test(arguments: ["no editor", "already typing", "missing target", "reduced", "instant"])
    func unavailableReceiversAndSkippedLaunchesDoNotSuppressInk(_ mode: String) throws {
        let rt = cards()
        if mode == "reduced" {
            rt.setSystemReducedMotion(true)
            _ = rt.renderFrame(at: 0)
        }
        let frame = send(rt) { state, tx in
            state.mountEditor = mode != "no editor"
            state.mountBubble = mode != "missing target"
            if mode == "already typing" { state.receiver = TextEdit(mode) }
            if mode == "instant" { tx.instant() }
        }
        let other = try node(rt, "other-card/editor").nodeId
        #expect(rt.flightLaunches?.placeholderBound(to: other) == nil)
        #expect(try ink(rt, frame, other) > 0)
        if mode != "no editor" {
            let receiver = try node(rt, "docked-card/editor").nodeId
            #expect(rt.flightLaunches?.placeholderBound(to: receiver) == nil)
            #expect(alpha(rt, receiver) == 1)
            #expect(try ink(rt, frame, receiver) > 0)
        }
        if mode == "already typing" { #expect(rt.state.receiver.text == mode) }
        if ["missing target", "reduced", "instant"].contains(mode) {
            #expect(rt.flightLaunches?.holdsPlaceholder != true)
        }
    }

    @Test func aCanonicallyEquivalentKeyCannotReceiveAnUnrelatedLaunch() throws {
        let sourceKey = "caf\u{e9}"
        let receiverKey = "cafe\u{301}"
        let rt = Runtime(state: State(), viewport: Vec2(400, 500), pixelScale: 1) { state, _ in
            var card: El<State> = col().key(state.stage == 0 ? "draft" : "dock")
                .matched("card").wFull().h(120)
            if state.stage == 0 {
                card = card.child(Self.input(\State.draft, key: sourceKey))
            } else {
                card = card.child(Self.input(\State.receiver, key: receiverKey)).child(Self.bubble())
            }
            return col().sizeFull().child(card)
        }
        _ = rt.renderFrame(at: 0)
        _ = rt.renderFrame(at: 0)
        let source = try node(rt, "draft/\(sourceKey)").nodeId
        rt.update { state, tx in
            state.stage = 1
            tx.launch("draft/\(sourceKey)", to: "dock/bubble")
        }
        let frame = rt.renderFrame(at: 1 / 60)
        let receiver = try node(rt, "dock/\(receiverKey)").nodeId
        #expect(rt.flightLaunches?.placeholderBound(to: source) == source)
        #expect(rt.flightLaunches?.placeholderBound(to: receiver) == nil)
        #expect(alpha(rt, receiver) == 1)
        #expect(try ink(rt, frame, receiver) > 0)
    }

    @Test func imeCompositionDuringTheFlightStillDraws() throws {
        let rt = cards()
        send(rt)
        let receiver = try node(rt, "docked-card/editor")
        #expect(alpha(rt, receiver.nodeId) == 0)
        rt.setFocus(path: receiver.path, keyboard: true, at: rt.currentTime)
        #expect(rt.dispatchImeEvent(.preedit("か", cursorUTF8: 0..<3, clauses: [])))
        let frame = rt.renderFrame(at: rt.currentTime)
        #expect(rt.state.receiver.preedit?.text == "か")
        #expect(alpha(rt, receiver.nodeId) == 0)
        #expect(try ink(rt, frame, receiver.nodeId) > 0)
    }

    @Test(arguments: ["settle", "release", "reduced", "rollback"])
    func teardownDoesNotLeakTheGuard(_ mode: String) throws {
        let rt = cards()
        send(rt)
        let receiver = try node(rt, "docked-card/editor").nodeId
        #expect(alpha(rt, receiver) == 0)
        switch mode {
        case "settle": rt.settleAll()
        case "release": rt.releaseHidden()
        case "reduced": rt.setSystemReducedMotion(true)
        default: rt.update { state, _ in state.stage = 0 }
        }
        _ = rt.renderFrame(at: rt.currentTime + 1 / 120)
        if mode == "rollback" {
            let restored = try node(rt, "draft-card/editor").nodeId
            #expect(alpha(rt, restored) == 1)
            for _ in 0..<180 where rt.isAnimating {
                _ = rt.renderFrame(at: rt.currentTime + 1 / 120)
            }
        }
        #expect(rt.flightLaunches?.holdsPlaceholder != true)
        #expect(alpha(rt, receiver) == 1)
    }

    private static func dockingView(_ state: State, direct: Bool) -> El<State> {
        var list: El<State> = col().key("timeline").size(400, 200)
        if state.stage > 0 { list = list.child(Self.bubble()) }
        let root: El<State> = col().key("root").size(400, 320).child(list)
        if direct {
            let field = state.stage == 0
                ? Self.input(\State.draft, key: "draft-input")
                : Self.input(\State.receiver, key: "docked-input")
            return root.child(field.matched("input"))
        }
        let key = ["draft", "docked-a", "docked-b"][state.stage]
        let editor = state.stage == 0 ? Self.input(\State.draft) : Self.input(\State.receiver)
        return root.child(col().key(key).matched("card").wFull().h(80).child(editor))
    }

    @Test(arguments: [false, true])
    func directInputAndMidflightCardRematch(_ direct: Bool) throws {
        let rt = Runtime(state: State(), viewport: Vec2(400, 320), pixelScale: 1) { state, _ -> El<State> in
            Self.dockingView(state, direct: direct)
        }
        _ = rt.renderFrame(at: 0)
        _ = rt.renderFrame(at: 0)
        let selector = direct ? "draft-input" : "draft/editor"
        let source = try node(rt, selector).nodeId
        rt.update { state, tx in
            state.stage = 1
            tx.launch(selector, to: "timeline/bubble")
        }
        _ = rt.renderFrame(at: 1 / 60)
        let first = try node(rt, direct ? "docked-input" : "docked-a/editor").nodeId
        #expect(rt.flightLaunches?.placeholderBound(to: first) == source)
        #expect(alpha(rt, first) == 0)
        if !direct {
            rt.update { state, _ in state.stage = 2 }
            _ = rt.renderFrame(at: rt.currentTime + 1 / 120)
            let second = try node(rt, "docked-b/editor").nodeId
            #expect(rt.flightLaunches?.placeholderBound(to: first) == nil)
            #expect(rt.flightLaunches?.placeholderBound(to: second) == source)
            #expect(alpha(rt, second) == 0)
        }
    }

    private static func nest(_ path: WritableKeyPath<State, TextEdit>) -> El<State> {
        let prompt = input(path, key: "prompt")
        let clip: El<State> = col().key("prompt-clip").wFull().child(prompt)
        let pad: El<State> = col().key("editor-pad").wFull().child(clip)
        return col().key("editor-scroll").wFull().child(col().wFull().child(pad))
    }

    private static func nestedView(_ state: State, reverse: Bool, shape: String) -> El<State> {
        let leaving = state.stage == 0
        let docked = reverse == leaving
        var composer: El<State> = col().key("composer").matched("composer").wFull().h(96)
        if leaving || shape != "no editor" {
            var editor: El<State> = col().key("editor").wFull()
            if docked {
                editor = editor.matched("composer/editor")
            } else {
                editor = editor.child(el().key("editor-flight-anchor").inert().h(44).matched("composer/editor"))
            }
            if shape == "ambiguous" {
                // Distinct anonymous branches share the same relative key
                // sequence without triggering duplicate-key repair.
                let nested = leaving ? Self.nest(\State.draft) : Self.nest(\State.receiver)
                editor = editor.child(col().wFull().child(nested))
                if !leaving { editor = editor.child(col().wFull().child(Self.nest(\State.other))) }
            } else if leaving || shape == "complete" {
                editor = editor.child(leaving ? Self.nest(\State.draft) : Self.nest(\State.receiver))
            }
            composer = composer.child(editor)
        }
        var page: El<State> = col().key(docked ? "session-page" : "draft-page").wFull()
        if !leaving { page = page.child(Self.bubble()) }
        page = page.child(composer)
        let other: El<State> = col().key("other").wFull().child(col().key("editor").wFull().child(Self.nest(\State.other)))
        return col().key("shell").matched("shell").size(400, 500).child(page).child(other)
    }

    @Test(arguments: [false, true], ["complete", "no prompt", "no editor", "ambiguous"])
    func inertAnchorResolvesInsideItsPairedContainerOnly(reverse: Bool, shape: String) throws {
        let rt = Runtime(state: State(), viewport: Vec2(400, 500), pixelScale: 1) { state, _ -> El<State> in
            Self.nestedView(state, reverse: reverse, shape: shape)
        }
        _ = rt.renderFrame(at: 0)
        _ = rt.renderFrame(at: 0)
        let suffix = "editor/editor-scroll/editor-pad/prompt-clip/prompt"
        let prompt = "composer/" + suffix
        let source = try node(rt, prompt).nodeId
        rt.update { state, tx in
            state.stage = 1
            tx.launch(prompt, to: reverse ? "draft-page/bubble" : "session-page/bubble")
        }
        _ = rt.renderFrame(at: 1 / 60)
        let other = try node(rt, "other/" + suffix).nodeId
        #expect(rt.flightLaunches?.placeholderBound(to: other) == nil)
        if shape == "complete" {
            let receiver = try node(rt, prompt).nodeId
            #expect(rt.flightLaunches?.placeholderBound(to: receiver) == source)
        } else if shape == "ambiguous" {
            #expect(rt.flatNodes.filter { $0.key == "prompt" }.count == 3)
            for item in rt.flatNodes where item.key == "prompt" {
                #expect(rt.flightLaunches?.placeholderBound(to: item.nodeId) == nil)
            }
        }
    }

    private func dock(topSeam: Bool, cache: Bool) -> Runtime<State> {
        let height: Float = cache ? 340 : topSeam ? 360 : 460
        return Runtime(state: State(), viewport: Vec2(400, height), pixelScale: 1) { state, _ -> El<State> in
            var list: El<State> = col().key("timeline").size(400, cache ? 240 : topSeam ? 160 : 360)
            if !cache { list = list.scroll(stickBottom: false) }
            if state.stage > 0 { list = list.child(Self.bubble("u-0")) }
            if topSeam { list = list.child(el().key("spacer").size(400, 400)) }
            let dock = col().key("composer-dock").size(400, 100).pt(12).child(Self.input(\State.draft, key: "prompt"))
            var root: El<State> = col().key("root").size(400, height)
            if topSeam { root = root.child(el().key("header").size(400, 100).bg(.black)) }
            return root.child(list).child(cache ? dock.cache() : dock)
        }
    }

    private func submit(_ rt: Runtime<State>, slow: Bool = false) {
        rt.update { state, tx in
            state.stage = 1
            state.draft = TextEdit("")
            if slow { tx.motion(Spring(duration: 0.45, bounce: 0)) }
            tx.launch("composer-dock/prompt", to: "timeline/u-0")
        }
    }

    @Test(arguments: [false, true], [false, true])
    func timelineLiftAndClippedTopSeam(topSeam: Bool, native: Bool) throws {
        let rt = dock(topSeam: topSeam, cache: false)
        func draw(_ dt: Double) {
            if native { _ = rt.renderFrame(at: rt.currentTime + dt) }
            else { _ = rt.frame(at: rt.currentTime + dt) }
        }
        draw(0)
        draw(0)
        if topSeam {
            rt.update { _, tx in
                tx.instant()
                tx.scrollToY("timeline", 100)
            }
            draw(0)
        }
        submit(rt, slow: topSeam)
        var prior: Float = 0
        var sawLift = false
        var sawFading = false
        var sawClipped = false
        for _ in 0..<180 {
            draw(1 / 120)
            let editor = try node(rt, "prompt")
            let bubble = try node(rt, "u-0")
            let a = alpha(rt, editor.nodeId)
            let rect = try #require(rt.presentedRectByPath[bubble.path])
            let prompt = try #require(rt.presentedRectByPath[editor.path])
            if topSeam {
                #expect(a >= prior - 0.00001)
                if rect.bottom <= 100 && rt.launchedFlightIds.contains(bubble.nodeId) && a > 0 {
                    sawClipped = true
                }
            } else if rect.bottom > prompt.top - 4 && rect.top < prompt.bottom + 4 {
                sawLift = true
                #expect(a == 0)
            }
            if a > 0 && a < 1 && (!topSeam || rect.bottom > 100) { sawFading = true }
            prior = a
            if !rt.isAnimating { break }
        }
        #expect(topSeam ? sawClipped : sawLift)
        #expect(sawFading)
        #expect(prior == 1)
        #expect(rt.flightLaunches?.holdsPlaceholder != true)
        draw(1 / 120)
        #expect(!rt.isAnimating)
    }

    @Test func cachedUnfocusedDockPaintsTheFadeLive() throws {
        let rt = dock(topSeam: false, cache: true)
        let painter = CpuPainter(threads: 1)
        painter.registerTracker(rt.residentCacheTracker)
        var target = CpuBootTarget(width: 400, height: 340)
        for i in 0..<6 {
            let frame = rt.renderFrame(at: Double(i) / 120)
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
        }
        let prompt = try node(rt, "prompt").nodeId
        submit(rt)
        var fading = false
        var prior: Float = 0
        for _ in 0..<180 {
            let frame = rt.renderFrame(at: rt.currentTime + 1 / 120)
            let a = alpha(rt, prompt)
            #expect(a >= prior - 0.00001)
            if a > 0.1 && a < 0.9 {
                let shown = try ink(rt, frame, prompt)
                #expect(shown > 0.05 && shown < 1)
                #expect(frame.elidedLayers.isEmpty)
                fading = true
            }
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
            prior = a
            if !rt.isAnimating { break }
        }
        #expect(fading)
        #expect(prior == 1)
        #expect(rt.flightLaunches?.holdsPlaceholder != true)
        var elided = false
        for _ in 0..<8 {
            let frame = rt.renderFrame(at: rt.currentTime + 1 / 120)
            _ = try painter.paint(CpuBootScene(frame: frame), into: &target)
            if !frame.elidedLayers.isEmpty { elided = true }
        }
        #expect(elided)
        #expect(!rt.isAnimating)
    }
}
