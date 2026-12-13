import Testing
import RuneRef
@testable import Rune

/// Corresponds to the native regions and tooltip paint checks in
/// crates/rune/src/runtime/input/{help_tests,text_help_tests}.rs.
@MainActor
@Suite struct DrawnHelpTests {
    private func draw(_ rt: Runtime<Int>, _ native: Bool, _ now: Double) {
        if native { _ = rt.renderFrame(at: now) }
        else { _ = rt.frame(at: now) }
    }

    @Test(arguments: [false, true])
    func modalAndPopoverSuppressNativeRegions(_ native: Bool) {
        for mode in 0...2 {
            let rt = Runtime<Int>(state: mode, viewport: Vec2(300, 300), pixelScale: 2) { mode, _ in
                var root: El<Int> = el().wFull().hFull()
                    .child(el().size(40, 20).pin(top: 20, left: 20).help("Copy"))
                    .child(el().size(40, 20).pin(top: 200, left: 20).help("Low"))
                if mode == 1 {
                    root = root.child(el().size(100, 60).pin(top: 10, left: 40).onClick { _ in })
                }
                if mode == 2 {
                    root = root.child(row().size(80, 40).pin(top: 200, left: 200)
                        .modal(clickOutside: false) { _ in }
                        .child(el().size(30, 20).help("Inside")))
                }
                return root
            }
            rt.nativeHelp = true
            draw(rt, native, 0)
            let regions = rt.helpRegions()
            if mode == 2 {
                #expect(regions.map { $0.text } == ["Inside"])
            } else {
                #expect(regions.map { $0.text } == ["Copy", "Low"])
                #expect(regions.first?.rect == SIMD4<Float>(20, 20, mode == 1 ? 40 : 60, 40))
            }
        }
    }

    @Test(arguments: [false, true])
    func focusedLinkIsMoreSpecificThanLabelHelp(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(400, 260), pixelScale: 2) { _, cx in
            cx.helpLook(HelpLook.system(dark: false).onFocus(true))
            return col().wFull().hFull().p(30).child(
                text("AAAA Local app CCCC").key("links").w(240)
                    .link(TextLink(0..<4, id: "a"))
                    .link(TextLink(5..<10, id: "b", help: "Local command"))
                    .link(TextLink(15..<19, id: "c", help: "Remote command"))
                    .help("Default")
            )
        }
        draw(rt, native, 0)
        for (step, label) in ["Default", "Local command", "Remote command"].enumerated() {
            let now = Double(step + 1) * 0.1
            _ = rt.keyDown(KeyEvent(key: .tab), at: now)
            draw(rt, native, now + 0.01)
            #expect(rt.helpTooltip()?.text == label)
            let hit = try #require(rt.helpState.hits.first { $0.text == label })
            #expect(rt.helpState.drawn?.anchor == hit.rect)
        }
    }

    @Test(arguments: [false, true])
    func overlappingTextRangeKeepsLinkClickable(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(350, 180), pixelScale: 2) { _, _ in
            col().wFull().hFull().p(30).child(
                text("Read documentation here").w(270)
                    .link(TextLink(5..<18, id: "docs", help: "Link"))
                    .onLink { state, link in if link == "docs" { state += 1 } }
                    .textHelp(5..<18, "Definition")
            )
        }
        draw(rt, native, 0)
        let hit = try #require(rt.helpState.hits.first { $0.text == "Definition" })
        let point = Vec2((hit.rect.x + hit.rect.z) * 0.5, (hit.rect.y + hit.rect.w) * 0.5)
        rt.pointerMove(to: point, at: 0.01)
        draw(rt, native, 0.02)
        draw(rt, native, 0.6)
        #expect(rt.helpTooltip()?.text == "Definition")
        rt.pointerDown(at: point, at: 0.61)
        rt.pointerUp(at: point, at: 0.62)
        draw(rt, native, 0.63)
        #expect(rt.state == 1)
        #expect(rt.helpTooltip() == nil)
    }

    @Test(arguments: [false, true])
    func inlineIconHasPriorityOnlyInsideItsSquare(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(350, 180), pixelScale: 2) { _, _ in
            let icon = InlineIcon(icon: SVGIcon(viewBox: 16, paths: ["M1 8 L15 8"]),
                                  size: 18, label: "Symbol", help: "Icon")
            return col().wFull().hFull().p(20).child(
                text("Useful details").w(260).inlineIcon(at: 0, icon)
                    .help("Label").textHelp(0..<6, "Word")
            )
        }
        draw(rt, native, 0)
        let icon = try #require(rt.helpState.hits.last { $0.text == "Icon" })
        #expect(abs(icon.rect.z - icon.rect.x - 18) < 0.6)
        #expect(abs(icon.rect.w - icon.rect.y - 18) < 0.6)
        let point = Vec2((icon.rect.x + icon.rect.z) * 0.5, (icon.rect.y + icon.rect.w) * 0.5)
        rt.pointerMove(to: point, at: 0.01)
        draw(rt, native, 0.02)
        draw(rt, native, 0.6)
        #expect(rt.helpTooltip()?.text == "Icon")
        #expect(rt.helpState.drawn?.anchor == icon.rect)
    }

    @Test(arguments: [false, true])
    func truncatedMiddleHasNoInvisibleRangeTarget(_ native: Bool) {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(320, 180), pixelScale: 2) { _, _ in
            let line = "AAAAAAAAAA HIDDEN BBBBBBBBBB TAIL"
            let length = line.utf8.count
            return col().wFull().hFull().p(16).child(
                text(line).font(TextStyle(size: 16)).w(116).truncateMiddle()
                    .textHelp(11..<17, "Middle").textHelp((length - 4)..<length, "Tail")
            )
        }
        draw(rt, native, 0)
        #expect(rt.helpState.hits.map { $0.text } == ["Tail"])
    }

    @Test(arguments: [false, true])
    func tooltipArrowIsFacingTargetAndKeepsStraightEdge(_ native: Bool) throws {
        let rt = Runtime<Int>(state: 0, viewport: Vec2(350, 200), pixelScale: 2) { _, cx in
            cx.helpLook(HelpLook.system(dark: false).side(.top).arrow(5))
            return col().wFull().hFull().child(
                el().key("target").size(24, 18).pin(top: 75, left: 130)
                    .help("Raise").helpOpen(true)
            )
        }
        let points: SIMD4<Float>
        let tipY: Float
        if native {
            let frame = rt.renderFrame(at: 0)
            let arrow = try #require(frame.instances.first { $0.params.y == KIND_TRIANGLE })
            #expect(arrow.params.x == 6)
            points = arrow.radii
            tipY = arrow.uv.y
        } else {
            let frame = rt.frame(at: 0)
            let arrow = try #require(frame.primitives.first { $0.kind == .triangle })
            #expect(arrow.params.x == 6)
            points = arrow.uv
            tipY = arrow.fadeOrigin.y
        }
        #expect(points.y == points.w)
        #expect(abs(tipY - points.y - 10) < 0.1)
        #expect(abs(points.z - points.x - 20) < 0.1)
        let card = try #require(rt.helpTooltip()?.rect)
        #expect(card.y + card.w < 75)
        #expect(abs(card.y + card.w - points.y / 2) < 0.6)
    }

    @Test func iconKeycapsKeepTheirAccessibleLabelAndUseSpecifiedSize() throws {
        #expect(HelpKey.cmd().icon == HelpKey.modifierIcon("⌘"))
        #expect(HelpKey.ctrl().icon == HelpKey.modifierIcon("⌃"))
        #expect(HelpKey.option().icon == HelpKey.modifierIcon("⌥"))
        #expect(HelpKey.shift().icon == HelpKey.modifierIcon("⇧"))
        #expect(HelpKey.modifierIcon("Z") == nil)
        #expect(HelpKey.text("X").size(9).iconSize == nil)
        #expect(HelpKey.shift().size(.infinity).iconSize == 0)
        let rt = Runtime<Int>(state: 0, viewport: Vec2(350, 200), pixelScale: 2) { _, cx in
            cx.helpLook(HelpLook.system(dark: true).keycapIcon(HelpKey.modifierIcon).keycapIconSize(9))
            return col().wFull().hFull().p(40).child(
                el().size(70, 20).help("Open").helpKeys([HelpKey.cmd().label("Command").size(13)])
                    .helpRow("Close").helpKeys(["⇧"]).helpOpen(true)
            )
        }
        let frame = rt.frame(at: 0)
        #expect(rt.helpTooltip()?.text == "Open Command\nClose ⇧")
        let glyphs = frame.primitives.filter { $0.kind == .glyph }
        #expect(glyphs.contains { $0.rect.z == 26 && $0.rect.w == 26 })
        #expect(glyphs.contains { $0.rect.z == 18 && $0.rect.w == 18 })
    }

    @Test func tooltipStrutMovesOnlyBelowItsAnchor() throws {
        func make(_ strut: Bool, _ top: Float) throws -> SIMD4<Float> {
            let rt = Runtime<Int>(state: 0, viewport: Vec2(300, 300), pixelScale: 1) { _, cx in
                let style = TextStyle(size: 11, weight: 530, lineHeight: 12)
                let look = HelpLook.system(dark: true).padding(6, 5).font(style).gap(4)
                cx.helpLook(strut ? look.sitOnLine(TextStyle(size: 13, lineHeight: 24)) : look)
                return el().wFull().hFull().child(
                    el().size(40, 28).pin(top: top, left: 20).help("Under").helpOpen(true)
                )
            }
            _ = rt.frame(at: 0)
            return try #require(rt.helpTooltip()?.rect)
        }
        let plain = try make(false, 20)
        let strut = try make(true, 20)
        #expect(plain.y == 52)
        #expect(strut.y > plain.y && strut.y <= plain.y + 3)
        #expect(strut.x == plain.x && strut.z == plain.z && strut.w == plain.w)
        let above = try make(true, 262)
        let unchanged = try make(false, 262)
        #expect(above == unchanged)
    }
}
