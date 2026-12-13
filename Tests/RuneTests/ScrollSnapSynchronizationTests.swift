import Testing
@testable import Rune

@Suite("Scroll snap synchronization across commits")
struct ScrollSnapSynchronizationTests {
    private struct State {
        var reports: [String?] = []
        var edit = TextEdit("hello")
        var drags = 0
    }

    private enum Content {
        case cards, virtualRows, editor, drag, selection
    }

    private func make(
        _ content: Content = .cards, horizontal: Bool = false, rtl: Bool = false, proximity: Bool = false
    ) -> Runtime<State> {
        let width: Float = content == .drag ? 200 : 300
        let type: ScrollSnapType = horizontal ? .xMandatory : proximity ? .yProximity : .yMandatory
        let runtime = Runtime(state: State(), viewport: Vec2(width, 200)) { _, _ in
            let body: El<State>
            if content == .virtualRows {
                body = col().key("list").wFull().growth(.default)
                    .virtualRows(count: 40, estimatedRowHeight: 200, key: { _, i in "v\(i)" },
                                 build: { _, i in el().key("v\(i)").wFull().h(200).scrollSnapAlign(.start) })
            } else {
                let count = content == .editor ? 3 : horizontal ? 4 : 5
                let items = (0..<count).map { i -> El<State> in
                    var card: El<State> = col()
                    switch content {
                    case .cards where !horizontal:
                        card = card.child(el().key("title-\(i)").wFull().h(20))
                        if i == 2 {
                            card = card.child(el().wFull().h(140)).child(el().key("near-s2").wFull().h(20))
                        }
                    case .editor where i == 2:
                        let input = textInput(key: "field", \State.edit).size(horizontal ? 120 : width, 24)
                            .revealCaretOnFocus(true)
                        card = card.child(input)
                    case .drag where i == 0:
                        card = card.onDrag { state, _, _ in state.drags += 1 }
                    case .selection:
                        card = text("card \(i) selectable text").selectable()
                    default: break
                    }
                    let key = horizontal ? "h\(i)" : "s\(i)"
                    return card.key(key).size(width, 200).shrink(0).scrollSnapAlign(.start)
                }
                let stack: El<State> = horizontal ? row().hFull() : col().wFull()
                body = stack.key("list").selectionGroup(content == .selection).children(items)
            }
            var viewport: El<State> = col().key("vp").size(width, 200).dir(rtl ? .rtl : .ltr)
            viewport = horizontal ? viewport.scrollX() : viewport.scrollY(stickBottom: false)
            if content == .drag {
                viewport = viewport.scrollDragAutoScroll(DragAutoScroll().onPointerDrag(true))
            }
            return viewport.scrollSnapType(type).onScrollSnap { state, key in
                state.reports.append(key)
            }.child(body)
        }
        runtime.setAutoscrollEnabled(true)
        _ = runtime.frame(at: 0)
        frames(runtime)
        return runtime
    }

    private func frames(_ rt: Runtime<State>, _ count: Int = 1) {
        for _ in 0..<count { _ = rt.frame(at: rt.currentTime + 1.0 / 60) }
    }

    private func rebuild(_ rt: Runtime<State>) {
        rt.update { _, _ in }
        frames(rt)
    }

    private func x(_ rt: Runtime<State>) -> Float { rt.scrollOffset(forKey: "vp").x }
    private func y(_ rt: Runtime<State>) -> Float { rt.scrollOffset(forKey: "vp").y }

    @Test("Card, inset title, centered target and proximity reveal survive a commit")
    func reveal() {
        let rt = make()
        #expect(y(rt) == 0 && rt.state.reports == ["s0"])
        rt.update { _, tx in tx.scrollIntoView("s3") }
        frames(rt)
        #expect(y(rt) == 600)
        rebuild(rt)
        frames(rt)
        #expect(y(rt) == 600 && rt.state.reports.last == "s3")
        rt.update { _, tx in tx.scrollIntoView("s0") }
        frames(rt)
        #expect(y(rt) == 0)
        rt.update { _, tx in tx.scrollIntoView("title-1") }
        frames(rt)
        #expect(y(rt) == 200)
        rebuild(rt)
        #expect(y(rt) == 200)
        rt.update { _, tx in tx.scrollCenter("s4") }
        frames(rt, 90)
        #expect(y(rt) == 800)
        rebuild(rt)
        #expect(y(rt) == 800 && rt.state.reports.last == "s4")
        let near = make(proximity: true)
        near.update { _, tx in tx.scrollIntoView("near-s2") }
        frames(near)
        #expect(y(near) == 400)
        rebuild(near)
        #expect(y(near) == 400)
    }

    @Test("A distant virtual snap item becomes the new resting target immediately")
    func virtualReveal() {
        let rt = make(.virtualRows)
        #expect(y(rt) == 0 && rt.state.reports == ["v0"])
        rt.update { _, tx in tx.scrollIntoView("v25") }
        frames(rt, 2)
        #expect(y(rt) == 5000)
        rebuild(rt)
        frames(rt)
        #expect(y(rt) == 5000 && rt.state.reports.last == "v25")
    }

    @Test("Horizontal reveal follows logical order", arguments: [false, true])
    func horizontal(rtl: Bool) {
        let rt = make(horizontal: true, rtl: rtl)
        #expect(x(rt) == 0 && rt.state.reports == ["h0"])
        rt.update { _, tx in tx.scrollIntoView("h2") }
        frames(rt)
        #expect(x(rt) == 600)
        rebuild(rt)
        frames(rt)
        #expect(x(rt) == 600 && rt.state.reports.last == "h2")
    }

    @Test("Caret focus and typing replace the last aligned item", arguments: [false, true])
    func caret(horizontal: Bool) {
        let rt = make(.editor, horizontal: horizontal)
        #expect(rt.state.reports == [horizontal ? "h0" : "s0"])
        rt.update { _, tx in tx.focus("field", ring: false) }
        frames(rt)
        #expect(rt.state.edit.focused)
        #expect(horizontal ? x(rt) == 600 : y(rt) == 400)
        rebuild(rt)
        frames(rt)
        #expect(horizontal ? x(rt) == 600 : y(rt) == 400)
        #expect(rt.state.reports.last == (horizontal ? "h2" : "s2"))
        guard !horizontal else { return }
        rt.update { _, tx in tx.scrollToY("vp", 0) }
        frames(rt)
        #expect(y(rt) == 0)
        _ = rt.keyDown(KeyEvent(key: .text("!"), mods: .none), at: rt.currentTime)
        frames(rt)
        #expect(y(rt) == 400)
        rebuild(rt)
        #expect(y(rt) == 400)
    }

    @Test("Middle-button autoscroll holds snap until Escape or a click", arguments: [0, 1, 2])
    func middle(kind: Int) {
        let horizontal = kind == 2, proximity = kind == 1
        let rt = make(horizontal: horizontal, proximity: proximity)
        let start = horizontal ? Vec2(50, 100) : Vec2(150, 50)
        let end = horizontal ? Vec2(120, 100) : Vec2(150, 110)
        rt.pointerDown(at: start, button: .middle, at: rt.currentTime)
        rt.pointerUp(at: start, button: .middle, at: rt.currentTime)
        rt.pointerMove(to: end, at: rt.currentTime)
        let lower: Float = horizontal ? 170 : proximity ? 155 : 120
        let upper: Float = horizontal ? 280 : proximity ? 195 : 190
        func offset() -> Float { horizontal ? x(rt) : y(rt) }
        for _ in 0..<80 {
            frames(rt)
            if offset() > lower { break }
        }
        let partial = offset()
        #expect(partial > lower && partial < upper)
        rebuild(rt)
        #expect(offset() >= partial)
        #expect(rt.state.reports == [horizontal ? "h0" : "s0"])
        if proximity {
            rt.pointerDown(at: end, at: rt.currentTime)
            rt.pointerUp(at: end, at: rt.currentTime)
        } else {
            _ = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: rt.currentTime)
        }
        frames(rt, 90)
        #expect(offset() == (horizontal ? 300 : 200))
        #expect(rt.state.reports.last == (horizontal ? "h1" : "s1"))
        rebuild(rt)
        #expect(offset() == (horizontal ? 300 : 200))
    }

    @Test("Pointer drag settles on edge exit and release, selection on release and Escape",
          arguments: [false, true])
    func edge(selection: Bool) {
        let rt = make(selection ? .selection : .drag)
        #expect(rt.state.reports == ["s0"])
        let begin = selection ? Vec2(2, 10) : Vec2(100, 20)
        let end = selection ? Vec2(150, 260) : Vec2(100, 176)
        rt.pointerDown(at: begin, at: rt.currentTime)
        frames(rt)
        func advance(to lower: Float) {
            rt.pointerMove(to: end, at: rt.currentTime)
            for _ in 0..<80 {
                frames(rt)
                if y(rt) > lower { break }
            }
            #expect(y(rt) > lower && y(rt) < lower + 70)
        }
        advance(to: 120)
        if selection {
            rt.pointerUp(at: end, at: rt.currentTime)
        } else {
            #expect(rt.state.drags > 0)
            let wake = rt.observePointer(at: Vec2(100, 100), at: rt.currentTime)
            #expect(wake)
        }
        frames(rt, 90)
        #expect(y(rt) == 200 && rt.state.reports.last == "s1")
        if selection {
            rt.pointerDown(at: begin, at: rt.currentTime)
            frames(rt)
        }
        advance(to: 320)
        if selection {
            _ = rt.keyDown(KeyEvent(key: .escape, mods: .none), at: rt.currentTime)
        } else {
            rt.pointerUp(at: end, at: rt.currentTime)
        }
        frames(rt, 90)
        #expect(y(rt) == 400 && rt.state.reports.last == "s2")
        rebuild(rt)
        #expect(y(rt) == 400)
    }
}
