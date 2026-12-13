import Foundation
import Testing
@testable import Rune
@testable import RuneKit

@Suite("Theme scopes, semantic ink, contrast and text scaling")
struct KitTokenTests {
    @Test func roleOverridesRemainIndependentAndUnsetRolesFollowPalette() {
        for dark in [false, true] {
            var kit = Kit.neutral(dark: dark)
            #expect(kit.roles == TextRoles())
            let initial = kit
            let bindings: [(TextRole, WritableKeyPath<Palette, Color>)] = [
                (.meta, \.textMuted), (.link, \.textAccent), (.code, \.textBase),
                (.added, \.success.icon), (.removed, \.danger.icon), (.error, \.danger.fg),
            ]
            for (index, entry) in bindings.enumerated() {
                let (role, path) = entry
                #expect(kit.roles[role] == nil)
                #expect(kit.roleColor(role) == kit.c[keyPath: path])
                let custom = Color.oklch(0.6, 0.15, Float(index) * 45)
                kit.c[keyPath: path] = custom
                #expect(kit.roleColor(role) == custom)
                kit.roles = kit.roles.with(role, .black)
                #expect(kit.roleColor(role) == .black)
                #expect(kit.c[keyPath: path] == custom)
                #expect(initial.roles[role] == nil)
            }
            #expect(initial != kit)
            #expect(Set([initial.roles, kit.roles]).count == 2)
            let raised = kit.increasedContrast()
            #expect(raised.roles.meta == Color.black.mix(with: kit.c.textBase, t: 0.5))
            for role in TextRole.allCases where role != .meta { #expect(raised.roles[role] == kit.roles[role]) }
        }
    }

    @Test func neutralThemeKeepsBackgroundAndRaisesInkHierarchy() {
        for dark in [false, true] {
            let base = Kit.neutral(dark: dark)
            let held = base.increasedContrast()
            #expect(held.c.bgBase == base.c.bgBase)
            #expect(held.c.textBase == base.c.textBase)
            #expect(held.c.textAccent == base.c.textAccent)
            #expect(held.c.iconMuted == base.c.iconMuted.mix(with: base.c.iconBase, t: 0.5))
            #expect(held.c.borderBase == base.c.borderBase.mix(with: base.c.textBase, t: 1 / 3))
            #expect(base.fieldPlaceholderColor() == base.c.textFaint)
            let placeholder = held.fieldPlaceholderColor()
            let fills = [held.c.bgBase.alpha(1), opaqueOver(held.c.page, held.c.bgBase)]
            for fill in fills {
                let blended = JsonTheme.withBlend(true) { over(placeholder, fill) }
                #expect(blended.contrastRatio(with: fill) >= 7)
                #expect(ratioOver(placeholder, fill) >= 7)
            }
            for kit in [base, held] {
                let adjusted = kit.legibleText()
                #expect(adjusted.textShortOfFloor().isEmpty)
                #expect(adjusted.c.iconMuted == kit.c.iconMuted)
                #expect(adjusted.c.borderBase == kit.c.borderBase)
                #expect(adjusted.c.textContrast == kit.c.textContrast)
                #expect(adjusted.legibleText() == adjusted)
                #expect(kit.legibleTextOn([]) == kit)
                #expect(kit.textShortOfFloorOn([]).isEmpty)
                let syntax = SyntaxTheme.fromKit(kit)
                for kind in Syntax.allCases {
                    let color = syntax.color(for: kind)
                    #expect(color.a == 1)
                    #expect(worstContrast(color, kit.textSurfaces()) >= kit.textFloor())
                }
            }
        }
    }

    @Test func legibleInkFindsInteriorWindowsWithoutChangingHue() throws {
        let red = try #require(Color.hex("#e53935"))
        let adjusted = legibleOnAll(red, [.black, .white], min: 4.5)
        #expect(adjusted.contrastRatio(with: .white) >= 4.5)
        #expect(adjusted.contrastRatio(with: .black) >= 4.5)
        func hue(_ color: Color) -> Float {
            let lab = color.toOKLab()
            return atan2(lab[2], lab[1]) * (180 / .pi)
        }
        #expect(abs(hue(red) - hue(adjusted)) < 0.1)
        #expect(legible(.black, .white, min: 7) == .black)
        #expect(legible(.white, .black, min: 7) == .white)
        #expect(legibleOnAll(red, [], min: 7) == red)
        #expect(legibleOnAll(red, [.black], min: .nan) == red)
        let translucent = Color.white.alpha(0.94)
        #expect(legibleOnAll(translucent, [.black], min: 4.5) == translucent)
        #expect(legible(translucent, .black, min: 4.5).a == 1)
        let saturated = Color.oklch(0.62, 0.23, 33)
        let bright = legible(saturated, .black, min: 16)
        #expect(bright.contrastRatio(with: .black) >= 16)
        #expect(abs(hue(bright) - hue(saturated)) < 0.1)
    }

    @Test func impossibleFloorReportsTheMaximizedWorstCase() throws {
        var k = Kit.neutral(dark: true)
        k.c.bgBase = try #require(Color.hex("#1e1e1e"))
        k.c.bgDeep = try #require(Color.hex("#f0f0f0"))
        k.c.layer01 = k.c.bgDeep
        let adjusted = k.legibleText()
        let short = adjusted.textShortOfFloor()
        let names = Set(short.map(\.name))
        #expect(names.isSuperset(of: ["text_base", "link", "added", "error"]))
        let surfaces = adjusted.textSurfaces()
        var bestGray: Float = 0
        for n in 0...255 {
            let channel = Float(n) / 255
            let gray = Color.srgb(channel, channel, channel, 1)
            bestGray = max(bestGray, worstContrast(gray, surfaces))
        }
        for token in short {
            #expect(token.lowest < token.floor)
            #expect(token.lowest == worstContrast(token.color, surfaces))
            #expect(token.lowest + 0.001 >= bestGray)
        }
        let black = Kit.fromPalette(.init(bg: .black, fg: .white, accent: .oklch(0.7, 0.15, 200)))
        #expect(worstContrast(black.c.textMuted, black.textSurfaces()) >= 4.5)
        #expect(worstContrast(black.c.textFaint, black.textSurfaces()) >= 3)
    }

    @Test func scaleIsAbsoluteAndPreservesCustomMetricsAndChrome() {
        var base = Kit.neutral(dark: true)
        base.ty.mono = TextStyle(size: 13, weight: 540, lineHeight: 21).mono()
        base.ty.mono.letterSpacing = 0.75
        var metric = IconButtonMetrics.kit(base)
        metric.regular = IconButtonMetrics(size: 34, radius: 7, icon: 14)
        base.metrics.iconButton = metric
        let raised = base.increasedContrast()
        let scaled = raised.withTextScale(2)
        #expect(scaled.textScale() == 2 && scaled.isIncreasedContrast())
        #expect(base.withTextScale(2).increasedContrast() == scaled)
        #expect(base.withTextScale(1) == base)
        #expect(scaled.withTextScale(2) == scaled)
        #expect(scaled.withTextScale(1.5).withTextScale(2) == scaled)
        #expect(scaled.ty.mono.weight == 540)
        #expect(scaled.ty.mono.size == 26)
        #expect(scaled.ty.mono.lineHeight == 42)
        #expect(scaled.ty.mono.letterSpacing == 1.5)
        #expect(scaled.ty.diffCodeFont == scaled.ty.mono)
        #expect(scaled.caption().resolvedLineHeight == 32)
        #expect(scaled.caption() == scaled.ty.caption())
        #expect(scaled.text(base.ty.ui) == scaled.ty.ui)
        #expect(scaled.textSize(9) == 18)
        #expect(scaled.iconSlot(.regular, 32) == 46)
        #expect(scaled.iconButtonMetrics(.regular) == .init(size: 48, radius: 7, icon: 28))
        for size: ControlSize in [.mini, .small, .regular, .large, .extraLarge] {
            #expect(scaled.buttonMetrics(size).icon == base.buttonMetrics(size).icon * 2)
            #expect(scaled.buttonMetrics(size).height == base.buttonMetrics(size).height * 2)
            #expect(scaled.buttonMetrics(size).paddingX == base.buttonMetrics(size).paddingX)
        }
        #expect(scaled.textAreaMinHeight() == base.textAreaMinHeight() * 2)
        #expect(scaled.fieldMetrics().height == base.fieldMetrics().height * 2)
        #expect(scaled.fieldMetrics().paddingX == base.fieldMetrics().paddingX)
        #expect(scaled.segmentedMetrics().height == base.segmentedMetrics().height * 2)
        #expect(scaled.keybindMetrics().label.size == base.keybindMetrics().label.size * 2)
        #expect(scaled.disclosureHeaderHeight() == base.disclosureHeaderHeight() * 2)
        #expect(scaled.popupRowMetrics().height == base.popupRowMetrics().height * 2)
        #expect(scaled.popoverMetrics().maxWidth == base.popoverMetrics().maxWidth * 2)
        #expect(scaled.selectMetrics().chevron == base.selectMetrics().chevron * 2)
        #expect(scaled.radius == base.radius)
        #expect(scaled.progressMetrics() == base.progressMetrics())
        for value in [Float.nan, Float.infinity, -1, 0] { #expect(base.withTextScale(value) == base) }
        #expect(base.withTextScale(0.01).textScale() == 0.5)
        #expect(base.withTextScale(999).textScale() == 3)
        #expect(KitEnv(dark: true).textScale(4).textScale == 4)
        #expect(KitEnv(dark: true).textScale(.nan).textScale == 1)
    }

    @Test func cacheHonorsFourLatestEnvironmentsAndBlendScope() {
        var calls = [KitEnv]()
        let theme = KitTheme { env in
            #expect(JsonTheme.blendsSrgb() == env.srgbBlend)
            calls.append(env)
            return Kit.neutral(dark: env.dark).withTextScale(env.textScale)
        }
        let original = JsonTheme.blendsSrgb()
        let inputs = (0..<5).map { KitEnv(dark: true, srgbBlend: !original, textScale: 1 + Float($0) / 8) }
        for index in [0, 1, 2, 3, 0, 4, 0, 1] {
            #expect(theme.kit(inputs[index]).textScale() == inputs[index].textScale)
        }
        #expect(calls == [inputs[0], inputs[1], inputs[2], inputs[3], inputs[4], inputs[1]])
        #expect(JsonTheme.blendsSrgb() == original)
        let fixed = KitTheme.fixed(Kit.neutral(dark: false))
        #expect(theme.id != fixed.id)
        #expect(!fixed.kit(inputs[0]).dark)
        #expect(theme.withTextScale(2).kit(inputs[3]).textScale() == 2)
        let neutral = KitTheme.neutral().kit(inputs[1].increasedContrast(true))
        #expect(neutral.dark && neutral.isIncreasedContrast() && neutral.textScale() == 1)
    }

    @Test func scopesShadowRestoreAfterThrowAndPropagateToRetypedChildren() {
        enum Failure: Error { case expected }
        var cx = Cx<Void>(viewport: .zero)
        let defaultKit = cx.kit()
        let outer = KitTheme.fixed(defaultKit.withTextScale(2))
        let inner = KitTheme.fixed(defaultKit.withTextScale(1.5))
        cx.withKit(outer) { cx in
            #expect(cx.kit().textScale() == 2)
            let child: Cx<Int> = cx.retype()
            #expect(child.kit() == cx.kit())
            do {
                try cx.withKit(inner) { nested in
                    #expect(nested.kit().textScale() == 1.5)
                    throw Failure.expected
                }
                Issue.record("A thrown error must escape the theme scope")
            } catch { #expect(error is Failure) }
            #expect(cx.kit().textScale() == 2)
        }
        #expect(cx.kit() == defaultKit)
    }

    @Test func searchHighlightPaintRemainsCustomizableAndHashable() {
        for dark in [true, false] {
            let kit = Kit.neutral(dark: dark)
            var paint = kit.findHighlightColors()
            #expect(paint.matchHighlight(0..<5) == kit.findHighlight(0..<5, current: false))
            #expect(paint.currentHighlight(1..<2) == kit.findHighlight(1..<2, current: true))
            #expect(paint.ring == nil && paint.currentRing?.width == 1)
            paint.fg = .black
            paint.currentFg = .white
            paint.ring = TextRing(color: .white, width: 0)
            var equal = paint
            equal.ring?.width = -0.0
            #expect(Set([paint, equal]).count == 1)
            #expect(paint.matchHighlight(3..<6).fg == .black)
            #expect(paint.currentHighlight(3..<6).fg == .white)
            #expect(paint.currentHighlight(3..<6).byteRange == 3..<6)
        }
    }
}
