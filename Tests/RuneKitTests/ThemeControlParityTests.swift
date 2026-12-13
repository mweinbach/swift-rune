import Testing
@testable import Rune
@testable import RuneKit

@Suite("Theme geometry, surface and action parity")
struct ThemeControlParityTests {
    private let fill = Color(r: 0.24, g: 0.28, b: 0.3, a: 1)
    private let border = Color(r: 0.3, g: 0.6, b: 0.42, a: 1)
    private let ink = Color(r: 0.8, g: 0.95, b: 0.88, a: 1)
    private let accent = Color(r: 0.1, g: 0.2, b: 0.76, a: 1)
    private typealias Node = El<Int>

    private func square() -> Kit {
        var k = Kit.neutral(dark: true)
        k.radius = .square()
        k.metrics.focusRing = .inset(1)
        k.metrics.checkbox = CheckboxColors(fill: accent, border: border, mark: ink,
            uncheckedFill: fill, uncheckedBorder: ink, size: 14, radius: 0, borderWidth: 1.5)
        k.metrics.radioLook = RadioLook(size: 14, dotSize: 6, sheen: false, dotDepth: false, borderWidth: 1,
            uncheckedFill: fill, uncheckedBorder: ink, checkedFill: accent, checkedBorder: border, dotFill: ink)
        k.metrics.progress = ProgressMetrics(height: 4, borderWidth: 0, trackRadius: 0, fillRadius: 0)
        k.metrics.imageZoom = ImageZoomMetrics(barRadius: 0, previewBarFill: fill, stageBackdropFill: accent,
            stageBarFill: fill, stageBarBorderWidth: 1, stageBarBorderColor: border)
        k.metrics.badge = BadgeMetrics(height: 22, paddingX: 6, radius: 0, borderWidth: 1.5)
        k.metrics.callout = CalloutMetrics(paddingX: 9, paddingY: 5, gap: 6, radius: 0,
            borderWidth: 2, neutralFill: fill, neutralBorder: border)
        k.metrics.dialog = DialogMetrics(radius: 0, padding: 14, fill: fill, borderWidth: 1, borderColor: border)
        var buttons = IconButtonMetrics.kit(k)
        buttons.regular = IconButtonMetrics(size: 28, radius: 0, icon: 16)
        k.metrics.iconButton = buttons
        var keys = KeybindMetrics.kit(k)
        keys.fill = fill
        keys.textColor = ink
        k.metrics.keybind = keys
        k.metrics.popover = PopoverMetrics(minWidth: 0, maxWidth: 480, borderWidth: 2, borderColor: border)
        return k
    }

    private func child(_ key: String, in element: Node) -> Node? {
        if element.keyId == key { return element }
        for subnode in element.children {
            if let result = child(key, in: subnode) { return result }
        }
        return nil
    }

    @Test func checkboxRadioAndSharedRings() throws {
        let k = square()
        let outline = Outline(width: 1, offset: -1, color: k.c.borderFocus)
        let items = [
            Button<Int>("Confirm").state(.focus).build(k),
            IconButton<Int>(svg: k.glyph.check).state(.focus).build(k),
            Link<Int>("Read more").state(.focus).onPress { _ in }.build(k)
        ]
        for item in items {
            #expect(item.elOutline == outline)
            #expect(item.focusRingWidth == 1 && item.focusRingOffset == -1)
        }
        for checked in [false, true] {
            let box = Checkbox<Int>(checked: checked).state(.focus).build(k, key: "option")
            let control = try #require(child("option-control", in: box))
            #expect(control.elOutline == outline)
            #expect(control.background == (checked ? accent : fill))
            #expect(control.borderColor == (checked ? border : ink))
            #expect(control.layout.width == .points(14))
            #expect(control.corners == .all(0))
            #expect(control.borderWidth == 1.5)
            let item = RadioItem<Int>(label: "One", checked: checked).state(.focus).build(k, key: "item")
            let radio = try #require(child("item-control", in: item))
            #expect(radio.background == (checked ? accent : fill))
            #expect(radio.shadows.count == 1)
            #expect(radio.shadows.first?.color == (checked ? border : ink))
            #expect(radio.shadows.first?.spread == 1 && radio.shadows.first?.inset == true)
            #expect(radio.layout.height == .points(14))
            #expect(radio.elOutline == outline)
            if checked {
                let dot = try #require(child("item-dot", in: item))
                #expect(dot.background == ink && dot.layout.height == .points(6))
            }
        }
    }

    @Test func badgeSlotWidthsIncludeGapsAndHideDecorations() throws {
        let k = square()
        let badge = Badge("New").colors(fill: fill, fg: ink, border: border)
        let leading: Node = el().key("left").size(15, 10)
        let trailing: Node = el().key("right").size(12, 9)
        let both = badge.leading(leading).trailing(trailing)
        let node = both.build(k)
        #expect(both.size(k).y == 22)
        #expect(abs(both.measureWidth(k) - badge.measureWidth(k) - 8) < 0.001)
        #expect(badge.trailing(trailing).leading(leading).size(k) == both.size(k))
        #expect(node.children.map(\.keyId) == ["left", "label", "right"])
        #expect(node.children.allSatisfy { $0.isA11yHidden })
        #expect(node.background == fill && node.borderColor == border && node.borderWidth == 1.5)
        #expect(node.children[1].textColor == ink)
        #expect(node.corners == .all(0))
        let off: Node = both.borderColor(.transparent).build(k)
        #expect(off.borderWidth == 0)
        #expect(Badge("").trailing(trailing).build(k).children.count == 1)
        #expect(Badge("").leading(leading).trailing(trailing).measureWidth(k) == 16)
        #expect(Badge("A").size(k.withTextScale(2)).y == 44)
        #expect(Badge("A").standard().size(k.withTextScale(2)).y == 36)
    }

    @Test func calloutsKeycapsAndProgressRespectSurfaceRoles() throws {
        let k = square()
        let card = Callout<Int>.neutral().title("Hint")
        let node = card.build(k)
        #expect(node.background == fill && node.borderColor == border && node.borderWidth == 2)
        #expect(node.corners == .all(0))
        #expect(node.layout.padding.left == 9 && node.layout.padding.top == 5)
        let banner = card.banner().build(k)
        #expect(banner.borderSides?.bottom == 2)
        #expect(banner.borderSides?.top == 0)
        let keycap: Node = k.keybind(["A"], variant: .neutral)
        let cap = try #require(keycap.children.first)
        #expect(cap.background == fill && cap.children.first?.textColor == ink)
        let other: Node = k.keybind(["A"], variant: .subtle)
        #expect(other.children.first?.background == k.c.layer02)
        let progress = Progress<Int>(value: 0.3).build(k, key: "progress")
        let track = try #require(child("progress-track", in: progress))
        #expect(track.corners == .all(0) && track.layout.height == .points(4))
        #expect(track.borderWidth == 0)
    }

    @Test func dialogCloseUsesIconTableOnlyWhenIntentional() throws {
        func panel(_ k: Kit) throws -> Node {
            var layer: [Node] = []
            Dialog<Int>("dlg", "Details").open().onClose { _ in }.build(kit: k, layer: &layer)
            return try #require(child(dialogKey("dlg"), in: col().children(layer)))
        }
        let defaults = Kit.neutral(dark: false)
        for scale: Float in [1, 1.5, 1.75, 2] {
            let k = defaults.withTextScale(scale)
            let root = try panel(k)
            #expect(child("close", in: root)?.layout.width == .points(20 * scale))
        }
        var k = square()
        let custom = try panel(k)
        #expect(custom.background == fill && custom.borderColor == border && custom.borderWidth == 1)
        #expect(child("close", in: custom)?.layout.width == .points(28))
        k.metrics.dialog?.closeButtonSize = .mini
        let small = try panel(k)
        #expect(child("close", in: small)?.layout.width == .points(16))
        #expect(k.elevation.withInput([]).effectiveInput().isEmpty)
        #expect(KitElevation(buttonNeutral: k.elevation.buttonNeutral).effectiveInput() == k.elevation.buttonNeutral)
    }

    @Test func invalidThemeFloatsAreClampedBeforeLayout() {
        var k = square()
        k.metrics.radioLook?.size = -1
        k.metrics.radioLook?.dotSize = .infinity
        k.metrics.badge?.radius = .nan
        k.metrics.callout?.gap = -.infinity
        k.metrics.checkbox?.borderWidth = .nan
        k.metrics.dialog?.borderWidth = -0.5
        k.metrics.progress?.trackRadius = .infinity
        k.metrics.imageZoom?.stageBarBorderWidth = .nan
        k.metrics.focusRing = FocusRingMetrics(width: -2, offset: .infinity)
        #expect(k.radioLook().size == 0 && k.radioLook().dotSize == 0)
        #expect(k.badgeMetrics().radius == 0 && k.calloutMetrics().gap == 0)
        #expect(k.dialogMetrics().borderWidth == 0 && k.checkboxColors().borderWidth == 0)
        #expect(k.progressMetrics().trackRadius == 0 && k.imageZoomMetrics().stageBarBorderWidth == 0)
        #expect(k.focusRingMetrics() == FocusRingMetrics(width: 0, offset: 0))
    }
}

extension ThemeControlParityTests {
    @Test func shadowLengthsKeepOnlyFourValuesAndContinueParsingInkAndInset() throws {
        let parsed = KitCSS.boxShadows("1px 2px 3px -4px 50px #ff0000 inset, #00000000 8px, #ffffff -1.5px")
        #expect(parsed.count == 2)
        let first = try #require(parsed.first)
        #expect(first == Shadow(x: 1, y: 2, blur: 3, spread: -4, color: Color(r: 1, g: 0, b: 0, a: 1), inset: true))
        let last = try #require(parsed.last)
        #expect(last == Shadow(x: -1.5, y: 0, blur: 0, spread: 0, color: .white))
    }
}

extension ThemeControlParityTests {
    @Test func menuAndPopoverBorderColorsWidthsAndOverrides() throws {
        var k = square()
        var mm = k.menuMetrics()
        mm.borderWidth = 2
        mm.borderColor = border
        mm.fill = fill
        k.metrics.menu = mm
        var layer: [Node] = []
        let menu = Menu<Int>("test")
        let panel = menu.buildSurface(kit: k, treeClosers: [], layer: &layer, cx: nil)
        #expect(panel.borderWidth == 2 && panel.borderColor == border && panel.background == fill)
        let overridden = menu.surfaceFill(ink).buildSurface(kit: k, treeClosers: [], layer: &layer, cx: nil)
        #expect(overridden.background == ink)
        k.metrics.popover = nil
        let (defaultWidth, defaultColor) = k.resolvePopupBorder()
        #expect(defaultWidth == 1 && defaultColor == k.alpha(k.c.stdBorder, 0.5))
        k.metrics.popover = PopoverMetrics(minWidth: 150, maxWidth: 420, borderWidth: 2, borderColor: border)
        let (width, foreground) = k.resolvePopupBorder()
        #expect(width == 2 && foreground == border)
        for side: RuneKit.Side in [.top, .bottom, .left, .right] {
            var arrow = PopoverArrow(side: side, align: .center, size: 8, radius: 0,
                                      fill: fill, border: foreground, borderWidth: width)
            let opaque = arrow.shape(6, offset: 0).ops
            try #require(opaque.count == 3)
            guard case .rect(let seam, _, let color) = opaque[1],
                  case .stroke(_, false, let lineWidth, .round, let stroke) = opaque.last else {
                Issue.record("An opaque arrow needs a seam cover and open outline")
                continue
            }
            #expect(color == fill && lineWidth == width && stroke == foreground)
            #expect(min(seam[2], seam[3]) == width && max(seam[2], seam[3]) == 10)
            arrow.fill = fill.alpha(0.5)
            #expect(arrow.shape(6, offset: 0).ops.count == 2)
            arrow.borderWidth = 0
            #expect(arrow.shape(6, offset: 0).ops.count == 1)
            arrow.fill = .transparent
            #expect(arrow.shape(6, offset: 0).isEmpty)
        }
    }
}
