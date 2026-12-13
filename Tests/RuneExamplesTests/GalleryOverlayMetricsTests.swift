import Testing
import Rune
import RuneKit
import RuneKitGalleryScene
import OpenCodeTheme

@Suite("Kit Gallery overlay defaults")
struct GalleryOverlayMetricsTests {
    private struct Geometry: Equatable {
        var path: String
        var key: String?
        var rect: [UInt32]
        var target: [UInt32]
        var radius: UInt32
        var inset: [UInt32]
        var fill: Color
        var border: Color?
        var text: ResolvedTextStyle?

        init(_ e: ElementInfo) {
            path = e.path
            key = e.key
            rect = e.rect.map(\.bitPattern)
            target = e.target.map(\.bitPattern)
            radius = e.radius.bitPattern
            inset = e.inset.map(\.bitPattern)
            fill = e.fill
            border = e.borderColor
            text = e.textStyle
        }
    }

    private func capture(_ initial: GalleryState, _ kit: Kit, dark: Bool) -> ([Geometry], [UInt8]) {
        let rt = Runtime(state: initial, viewport: Vec2(720, 480), systemDark: dark) { state, _ in
            var overlays: [El<GalleryState>] = []
            let body = renderGalleryStory(state, kit, overlays: &overlays)
            let frame: El<GalleryState> = col().key("frame").bg(kit.c.page).pt(24).pr(24).pb(24).pl(24).child(body)
            return root(frame, overlays)
        }
        rt.setFontFamilies(OpenCodeTheme.families.sans, OpenCodeTheme.families.mono)
        rt.frame(at: 0)
        rt.settleAll()
        let frame = rt.renderFrame(at: 0)
        return (rt.elements().map(Geometry.init), frame.instances.withUnsafeBytes { Array($0) })
    }

    @Test func explicitMetricsPreserveOverlayGeometryAndPaint() {
        let dialog = DialogMetrics(radius: 6, padding: 16, title: nil, fill: nil,
                                   borderWidth: 0, borderColor: nil, closeButtonSize: nil)
        let popup = PopupRowMetrics(height: 28, radius: 4, selectedFill: nil)
        let select = SelectMetrics(chevron: 16, chevronBox: 20)
        let popover = PopoverMetrics(minWidth: 200, maxWidth: 320, borderWidth: 1, borderColor: nil)
        let menu = MenuMetrics(
            padding: 2, standardPadding: 4, separatorAbove: 2, separatorBelow: 2,
            standardSeparatorAbove: 4, standardSeparatorBelow: 4, standardInnerBorder: 1,
            borderWidth: 0, borderColor: nil, fill: nil, checkPlacement: .trailing,
            checkColor: nil, selectedFill: nil
        )
        let stories = [
            "ui-menu--basic", "ui-menu--appearances", "ui-menu--with-submenu",
            "rune-menu--submenu-options", "ui-menu--with-radio", "ui-select--playground",
            "ui-select--grouped", "rune-select--states", "rune-popup-list--composer",
            "ui-dialog--basic", "rune-dialog--fit", "components-popover--basic",
        ]
        for neutral in [true, false] {
            for dark in [true, false] {
                let state = GalleryState(neutral: neutral, palette: false)
                let kit = resolveGalleryKit(state, dark: dark)
                #expect(DialogMetrics.kit(kit) == dialog)
                #expect(PopupRowMetrics.kit(kit) == popup)
                #expect(SelectMetrics.kit(kit) == select)
                #expect(PopoverMetrics.kit(kit) == popover)
                #expect(MenuMetrics.kit(kit) == menu)
                var pinned = kit
                pinned.metrics.dialog = dialog
                pinned.metrics.popupRow = popup
                pinned.metrics.select = select
                pinned.metrics.popover = popover
                pinned.metrics.menu = menu
                for id in stories {
                    var model = state
                    applyStorySetup(&model, storyId: id)
                    if id == "ui-menu--with-submenu" { model.on.insert("recent") }
                    #expect(model.story == id)
                    let normal = capture(model, kit, dark: dark)
                    let explicit = capture(model, pinned, dark: dark)
                    #expect(!normal.0.isEmpty && !normal.1.isEmpty)
                    let geometryMatches = normal.0 == explicit.0
                    let paintMatches = normal.1 == explicit.1
                    #expect(geometryMatches, "\(id) geometry, neutral \(neutral), dark \(dark)")
                    #expect(paintMatches, "\(id) paint, neutral \(neutral), dark \(dark)")
                }
            }
        }
    }
}
