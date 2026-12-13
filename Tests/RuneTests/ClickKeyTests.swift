import Testing
@testable import Rune

@Suite("Clicking keyed elements")
struct ClickKeyTests {
    @Test func clicksFromTheFirstFrameAndUsesLogicalCoordinates() throws {
        for scale in [Float(1), 2] {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(200, 100), pixelScale: scale) { _, _ in
                col().key("app").wFull().hFull().child(
                    col().key("panel").wFull().child(
                        el().key("save").size(80, 32).onPress { $0 += 1 }
                    )
                )
            }
            try rt.tryClick("panel/save")
            #expect(rt.state == 1)
            #expect(rt.pointerPosition == Vec2(40, 16))
            rt.click("save")
            #expect(rt.state == 2)
        }
    }

    @Test func visibleMidpointAndOffscreenFailureAreDistinct() throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(160, 100), pixelScale: 1) { _, _ in
            var scroll: El<Int> = col().key("scroll").size(160, 60).scrollY()
            for i in 0..<8 {
                scroll = scroll.child(el().key("r\(i)").size(160, 40).onPress { $0 += i + 1 })
            }
            return col().wFull().hFull().child(scroll)
        }
        try rt.tryClick("r1")
        #expect(rt.pointerPosition == Vec2(80, 50))
        #expect(rt.state == 2)
        let previous = rt.pointerPosition
        do {
            try rt.tryClick("r4")
            Issue.record("row outside scroll clip accepted a click")
        } catch {
            guard case .notVisible(let key, let rect, let within) = error else {
                Issue.record("unexpected error: \(error)")
                return
            }
            #expect(key == "r4")
            #expect(rect == [0, 160, 160, 40])
            #expect(within == [0, 0, 160, 60])
        }
        #expect(rt.pointerPosition == previous)
        #expect(rt.state == 2)
    }

    @Test func missingZeroSizedAndRemovedKeysFailWithoutInput() throws {
        let rt = Runtime<Bool>(state: true, viewport: Vec2(160, 100), pixelScale: 1) { shown, _ in
            var root: El<Bool> = col().wFull().hFull()
                .child(el().key("empty").w(80).h(0))
            if shown { root = root.child(el().key("sheet").wFull().h(40).onPress { $0 = false }) }
            return root
        }
        try rt.tryClick("sheet")
        #expect(!rt.state)
        for key in ["missing", "", "sheet"] {
            do {
                try rt.tryClick(key)
                Issue.record("unexpected click for \(key)")
            } catch {
                #expect(error == .notFound(key: key))
                #expect(error.description.contains("cannot click"))
            }
        }
        do {
            try rt.tryClick("empty")
            Issue.record("zero-height target accepted a click")
        } catch {
            guard case .zeroSize(let key, let rect) = error else {
                Issue.record("unexpected error: \(error)")
                return
            }
            #expect(key == "empty")
            #expect(rect[3] == 0)
        }
    }

    @Test func visibleAndClippedInlineTargetsUseTheFirstLineOfInk() throws {
        let rt = Runtime<[String]>(state: [], viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            func body(_ prefix: String) -> El<[String]> {
                text("Help link and note").w(240).h(30)
                    .link(TextLink(5..<9, id: prefix + "docs"))
                    .textHighlight(TextHighlight(14..<18, bg: .white, key: prefix + "mark"))
                    .onLink { state, id in state.append(id) }
            }
            return col().wFull().hFull().child(body("")).child(
                col().size(240, 40).scrollY()
                    .child(el().size(240, 180)).child(body("hidden-"))
            )
        }
        rt.click("docs")
        #expect(rt.state == ["docs"])
        try rt.tryClick("mark")
        for key in ["hidden-docs", "hidden-mark"] {
            do {
                try rt.tryClick(key)
                Issue.record("hidden inline target accepted a click")
            } catch {
                guard case .notVisible(let current, _, _) = error else {
                    Issue.record("unexpected error: \(error)")
                    continue
                }
                #expect(current == key)
            }
        }
        #expect(rt.state == ["docs"])
    }
}
