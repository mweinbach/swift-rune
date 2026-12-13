import Testing
@testable import Rune
@testable import RuneKit

@Suite("Icon button surfaces and layout")
struct IconButtonLookTests {
    private let kit = Kit.neutral(dark: false)

    @Test func sizeOverridesLeaveTheTierGlyphAndRadiusAlone() throws {
        let button = IconButton<Int>(key: "tool", svg: kit.glyph.copy).controlSize(.small).label("Copy")
        let tier = kit.iconButtonMetrics(.small)
        let rectangular = button.sizePx(40, 23).build(kit)
        #expect(rectangular.layout.width == .points(40))
        #expect(rectangular.layout.height == .points(23))
        #expect(rectangular.corners == .all(tier.radius))
        #expect(rectangular.children.first?.layout.width == .points(tier.icon))
        #expect(button.width(37).build(kit).layout.height == .points(tier.size))
        #expect(button.height(37).build(kit).layout.width == .points(tier.size))
        #expect(button.width(12).side(24).build(kit).layout.width == .points(24))
        #expect(button.side(25).width(26).build(kit).layout.height == .points(25))
        for dimension: Float in [-1, .nan, .infinity, -.infinity] {
            let clamped = button.side(dimension).build(kit)
            #expect(clamped.layout.width == .points(0))
            #expect(clamped.layout.height == .points(0))
        }
    }

    @Test func outlineUsesTheCommonButtonSkin() {
        let icon = IconButton<Int>(key: "copy", svg: kit.glyph.copy).variant(.outline).label("Copy")
        let text = Button<Int>(key: "button", "Copy").variant(.outline)
        for state: ControlVisualState in [.rest, .hover, .pressed, .focus, .disabled] {
            let a = icon.state(state).build(kit)
            let b = text.state(state).build(kit)
            #expect(a.background == b.background)
            #expect(a.shadows == b.shadows)
            #expect(a.hoverBg == b.hoverBg)
            #expect(a.pressBg == b.pressBg)
            #expect(a.a11yDisabled == b.a11yDisabled)
        }
    }

    @Test func onlyActiveGhostAndOutlineActionsUseTheOverrides() {
        var custom = kit
        let fill = Color(r: 0.34, g: 0.17, b: 0.1, a: 1)
        let hover = Color(r: 0.57, g: 0.03, b: 0.01, a: 1)
        let ink = Color(r: 0.89, g: 0.6, b: 0.01, a: 1)
        custom.metrics.iconButtonLook = .init(activeFill: fill, activeHover: hover, activeInk: ink)
        for variant: IconButtonVariant in [.ghost, .ghostDanger, .ghostMuted, .outline] {
            let base = IconButton<Int>(key: "copy", svg: kit.glyph.copy).label("Copy").variant(variant)
            let inactive = base.pressed(false).build(custom)
            #expect(inactive.background == base.build(kit).background)
            #expect(inactive.children.first?.textColor == base.build(kit).children.first?.textColor)
            for action in [base.pressed(true), base.expanded(true)] {
                let selected = action.build(custom)
                #expect(selected.background == fill)
                #expect(selected.hoverBg == hover)
                #expect(selected.children.first?.textColor == ink)
                #expect(action.state(.hover).build(custom).background == hover)
                #expect(action.build(kit).background == kit.buttonSkin(variant).pressed)
            }
        }
        let standard = IconButton<Int>(key: "neutral", svg: kit.glyph.copy).pressed(true)
        #expect(standard.build(custom).background == standard.build(kit).background)
        #expect(kit.metrics.iconButtonLook == nil)
    }

    @Test func mirroredDirectionalGlyphsFollowOnlyRtlLayouts() throws {
        let k = kit
        for rtl in [false, true] {
            let rt = Runtime(state: 0, viewport: Vec2(300, 240)) { _, _ in
                let glyph = IconButton<Int>(key: "copy", svg: k.glyph.copy).label("Copy")
                let child = IconButton<Int>.fromEl(key: "two", el().key("custom").square(7))
                let colored = IconButton<Int>.fromElWith(key: "three") { ink in
                    el().key("custom-color").square(7).bg(ink)
                }
                return col().dir(rtl ? .rtl : .ltr)
                    .child(glyph.mirrorInRtl().build(k))
                    .child(child.label("Other").mirrorInRTL().build(k))
                    .child(colored.label("Tint").mirrorInRtl().build(k))
                    .child(IconButton<Int>.fromEl(key: "plain", el().key("fixed").square(7)).label("Fixed").build(k))
            }
            rt.frame(at: 0)
            for key in ["icon", "custom", "custom-color"] {
                let node = try #require(rt.flatNodes.first { $0.key == key })
                #expect(node.mirroredInRtl == rtl)
            }
            for key in ["copy", "two", "three", "fixed"] {
                let node = try #require(rt.flatNodes.first { $0.key == key })
                #expect(!node.mirroredInRtl)
            }
        }
    }
}
