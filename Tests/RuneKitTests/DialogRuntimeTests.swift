import Rune
import RuneKit
import Testing

@MainActor
@Suite("Styled dialog interaction and geometry")
struct DialogRuntimeTests {
    private struct App {
        var open = true
        var modal = true
        var movable = false
        var resizable = false
        var offset = Vec2.zero
        var size = Vec2(360, 260)
        var minSize = Vec2.zero
        var bound: Float?
        var rtl = false
        var pressCursor: Cursor?
        var disabled = false
        var closeButton = true
        var header = true
        var headerActions = false
        var customCloseSize = false
        var preserve = true
        var margin: Float?
        var previousMargin: Float?
        var padded = false
        var scrollable = false
        var tall = false
        var footer = false
        var fit = false
        var edit = TextEdit("abc")
        var closes = 0
        var background = 0
        var presses = 0
        var moves = [Vec2]()
        var sizes = [Vec2]()
    }

    private static let kit = Kit.neutral(dark: true)

    private final class Driver {
        let rt: Runtime<App>
        var now = 0.0

        init(_ configure: (inout App) -> Void = { _ in }) {
            var initial = App()
            configure(&initial)
            rt = Runtime(state: initial, viewport: Vec2(600, 400)) { state, cx in
                if let pressCursor = state.pressCursor { cx.pressCursor(pressCursor) }
                if state.headerActions { cx.disabledCursor(.notAllowed) }
                var layer: [El<App>] = []
                let base: El<App> = el().sizeFull().key("base").label("Background").onClick { $0.background += 1 }
                var dialog = Dialog<App>("edit", "Edit record").description("Description")
                    .open(state.open).modal(state.modal).header(state.header)
                    .closeButton(state.closeButton).closeLabel("Exit").closeVariant(.danger)
                    .closeDisabled(state.disabled).preserveFocusOnBodyPress(state.preserve)
                    .bodyPadded(state.padded).bodyScrollable(state.scrollable)
                    .width(state.size.x).height(state.size.y)
                    .onClose { $0.open = false; $0.closes += 1 }
                var theme = Kit.neutral(dark: true)
                if state.customCloseSize {
                    var metrics = theme.dialogMetrics()
                    metrics.closeButtonSize = .regular
                    theme.metrics.dialog = metrics
                }
                if state.headerActions {
                    let badge: El<App> = el().key("badge").size(40, 16)
                    let copy = IconButton<App>(key: "copy", svg: theme.glyph.copy)
                        .label("Copy").disabled(state.disabled).onPress { $0.presses += 1 }.build(theme)
                    dialog = dialog.headerAction(badge).headerActions([copy])
                }
                if state.fit { dialog = dialog.fit() }
                if let margin = state.previousMargin { dialog = dialog.layerMargin(margin) }
                if let margin = state.margin { dialog = dialog.layerMargin(margin) }
                if state.movable {
                    dialog = dialog.movable(state.offset) { app, offset in
                        app.moves.append(offset)
                        if let bound = app.bound {
                            app.offset = Vec2(min(bound, max(-bound, offset.x)), min(bound, max(-bound, offset.y)))
                        } else {
                            app.offset = offset
                        }
                    }
                }
                if state.resizable {
                    dialog = dialog.resizable(state.size) { app, size in
                        app.sizes.append(size)
                        app.size = Vec2(max(app.minSize.x, size.x), max(app.minSize.y, size.y))
                        return app.size
                    }
                }
                let content: El<App> = col().key("stack").wFull().h(state.tall ? 900 : 64)
                    .child(textInput(key: "field", \App.edit).label("Name").size(140, 30))
                    .child(el().key("button").label("Button").size(140, 30).onClick { $0.presses += 1 })
                dialog = dialog.child(content).footerFill(.white)
                if state.footer {
                    dialog = dialog.footer(el().key("save").label("Save").size(80, 30).onClick { $0.presses += 1 })
                }
                dialog.build(kit: theme, layer: &layer)
                let mounted = root(base, layer)
                return state.rtl ? mounted.dir(.rtl) : mounted
            }
            settle()
        }

        func settle() {
            rt.frame(at: now)
            rt.settleAll()
            now += 1.0 / 60
            rt.frame(at: now)
        }

        func element(_ key: String) throws -> ElementInfo {
            try #require(rt.elements().first { !$0.exiting && $0.key == key }, "Missing \(key)")
        }
        func rect(_ key: String) throws -> [Float] { try element(key).rect }
        func point(_ key: String) throws -> Vec2 {
            let box = try rect(key)
            return Vec2(box[0] + box[2] / 2, box[1] + box[3] / 2)
        }
        func move(_ point: Vec2) {
            rt.pointerMove(to: point, at: now)
            settle()
        }
        func down(_ point: Vec2) {
            rt.pointerDown(at: point, at: now)
            settle()
        }
        func up(_ point: Vec2) {
            rt.pointerUp(at: point, at: now)
            settle()
        }
        func click(_ point: Vec2) {
            move(point)
            down(point)
            up(point)
        }
        func escape() {
            _ = rt.keyDown(.init(key: .escape), at: now)
            settle()
        }
        func exists(_ key: String) -> Bool { rt.elements().contains { !$0.exiting && $0.key == key } }
    }

    @Test func clampedMarginsAndBodyDefaults() throws {
        for (previous, input, expected): (Float?, Float?, Float) in [
            (nil, nil, 16), (nil, 0, 0), (nil, 6, 6), (nil, -10, 0), (nil, -0, 0),
            (nil, .nan, 16), (23, .infinity, 23), (30, -.infinity, 30)
        ] {
            let d = Driver {
                $0.size = Vec2(800, 600)
                $0.previousMargin = previous
                $0.margin = input
                $0.tall = true
            }
            #expect(try d.element("edit-layer").inset.allSatisfy { $0.bitPattern == expected.bitPattern })
            #expect(try d.rect("edit-dialog") == [expected, expected, 600 - 2 * expected, 400 - 2 * expected])
            #expect(try d.element("body").inset == [0, 0, 0, 0])
            #expect(try d.rect("stack")[0] == expected)
            #expect(!d.exists("footer") && !d.exists("resize"))
            let y = try d.rect("field")[1]
            d.rt.wheel(.init(dy: -160), at: try d.point("body"), now: d.now)
            d.settle()
            #expect(try d.rect("field")[1] == y)
        }
    }

    @Test func paddedScrollingBodyPinsHeaderAndFooterInBothDirections() throws {
        let pad = Self.kit.dialogMetrics().padding
        for rtl in [false, true] {
            let d = Driver {
                $0.padded = true
                $0.scrollable = true
                $0.tall = true
                $0.footer = true
                $0.rtl = rtl
            }
            let panel = try d.rect("edit-dialog")
            let footer = try d.rect("footer")
            let header = try d.rect("header")
            let button = try d.rect("save")
            let stack = try d.rect("stack")
            #expect(try d.element("footer").fill == .white)
            #expect(footer[1] + footer[3] == panel[1] + panel[3])
            #expect(footer[3] == 30 + 2 * pad)
            #expect(button[0] == (rtl ? panel[0] + pad : panel[0] + panel[2] - pad - 80))
            #expect(stack[0] == panel[0] + pad && stack[2] == panel[2] - pad * 2)
            #expect(stack[1] == header[1] + header[3])
            d.rt.wheel(.init(dy: -160), at: try d.point("body"), now: d.now)
            for _ in 0..<20 { d.settle() }
            #expect(try d.rect("header") == header)
            #expect(try d.rect("footer") == footer)
            #expect(try d.rect("stack")[1] < stack[1] - 80)
            d.click(try d.point("save"))
            #expect(d.rt.state.presses == 1)
        }
    }

    @Test func headerlessPanelRetainsSemanticsAndDismissalWithoutChrome() throws {
        let d = Driver {
            $0.header = false
            $0.padded = true
            $0.movable = true
            $0.fit = true
        }
        #expect(!d.exists("close") && !d.exists("header") && !d.exists("header-drag"))
        let panel = try d.element("edit-dialog")
        #expect(panel.role == .dialog && panel.label == "Edit record")
        #expect(panel.rect[3] == 64 + 2 * Self.kit.dialogMetrics().padding)
        #expect(try d.rect("stack")[1] == panel.rect[1] + Self.kit.dialogMetrics().padding)
        d.escape()
        #expect(!d.rt.state.open && d.rt.state.closes == 1)
    }

    @Test func nonmodalPanelDoesNotBlockTheBackgroundOrPassThroughBlankSpace() throws {
        let d = Driver { $0.modal = false }
        #expect(!d.exists("edit-scrim"))
        d.click(Vec2(6, 8))
        #expect(d.rt.state.background == 1 && d.rt.state.open)
        d.click(try d.point("body"))
        #expect(d.rt.state.background == 1 && d.rt.state.open)
        d.escape()
        #expect(d.rt.state.closes == 1)
        let disabled = Driver { $0.modal = false; $0.disabled = true; $0.movable = true }
        #expect(try disabled.element("close").label == "Exit")
        disabled.click(try disabled.point("close"))
        disabled.escape()
        #expect(disabled.rt.state.open && disabled.rt.state.closes == 0)
        #expect(disabled.rt.state.moves.isEmpty)
    }

    @Test func moveTracksFromTheOriginalPositionAndCancelsOnEscapeOrFocusLoss() throws {
        for escape in [false, true] {
            let d = Driver {
                $0.movable = true
                $0.offset = Vec2(12, .nan)
                $0.bound = 48
            }
            #expect(try d.rect("edit-dialog") == [132, 70, 360, 260])
            let p = try d.point("header")
            d.move(p)
            #expect(d.rt.currentCursor() == .grab)
            d.down(p)
            #expect(d.rt.currentCursor() == .grabbing)
            d.move(Vec2(p.x + 80, p.y - 20))
            #expect(d.rt.state.offset == Vec2(48, -20))
            #expect(try d.rect("edit-dialog") == [168, 50, 360, 260])
            d.move(Vec2(p.x + 12, p.y + 14))
            #expect(d.rt.state.offset == Vec2(24, 14))
            if escape { d.escape() } else {
                d.rt.windowFocus(false, at: d.now)
                d.settle()
            }
            #expect(d.rt.state.offset == Vec2(12, 0))
            #expect(d.rt.state.open)
            #expect(d.rt.currentCursor() != .grabbing)
        }
    }

    @Test func dialogWithoutActionsKeepsCloseAsAnImmediateChild() throws {
        let d = Driver { $0.fit = true }
        let header = try d.element("header")
        let close = try d.element("close")
        let panel = try d.rect("edit-dialog")
        #expect(close.path == header.path + "/@close")
        #expect(close.rect[0] + close.rect[2] == panel[0] + panel[2] - 14)
        #expect(close.rect[1] == header.rect[1] + 14)
        #expect(Array(close.rect.suffix(2)) == [20, 20])
    }

    @Test func dialogHeaderActionsAlignWithCloseAndRespectMetricsAndRTL() throws {
        for custom in [false, true] {
            let d = Driver { $0.headerActions = true; $0.customCloseSize = custom }
            let panel = try d.rect("edit-dialog")
            let badge = try d.rect("badge")
            let copy = try d.rect("copy")
            let close = try d.rect("close")
            #expect(copy[0] - badge[0] - badge[2] == 4)
            #expect(close[0] - copy[0] - copy[2] == 4)
            #expect(close[0] + close[2] == panel[0] + panel[2] - (custom ? 16 : 14))
            #expect(close[2] == (custom ? 24 : 20))
            #expect(close[1] + close[3] / 2 == copy[1] + copy[3] / 2)
            d.click(try d.point("copy"))
            #expect(d.rt.state.presses == 1 && d.rt.state.closes == 0)
            d.click(try d.point("close"))
            #expect(d.rt.state.presses == 1 && d.rt.state.closes == 1)
        }
        let hidden = Driver { $0.headerActions = true; $0.header = false }
        for key in ["header", "badge", "copy", "close"] { #expect(!hidden.exists(key)) }
        let noClose = Driver { $0.headerActions = true; $0.closeButton = false }
        #expect(!noClose.exists("close"))
        let copy = try noClose.rect("copy")
        let panel = try noClose.rect("edit-dialog")
        #expect(copy[0] + copy[2] == panel[0] + panel[2] - 16)
        let rtl = Driver { $0.headerActions = true; $0.rtl = true }
        #expect(try rtl.point("close").x < rtl.point("copy").x)
        #expect(try rtl.point("copy").x < rtl.point("badge").x)
    }

    @Test func movableDialogHeaderActionsShieldTheDragHandle() throws {
        for disabled in [false, true] {
            let d = Driver {
                $0.headerActions = true
                $0.movable = true
                $0.disabled = disabled
                $0.pressCursor = .pointer
            }
            let action = try d.point("copy")
            d.move(action)
            #expect(d.rt.currentCursor() == (disabled ? .notAllowed : .pointer))
            d.down(action)
            #expect(d.rt.currentCursor() != .grabbing)
            let end = disabled ? Vec2(action.x + 40, action.y + 25) : action
            d.move(end)
            d.up(end)
            #expect(d.rt.state.presses == (disabled ? 0 : 1))
            #expect(d.rt.state.moves.isEmpty)
            let start = try d.point("header")
            d.move(start)
            #expect(d.rt.currentCursor() == .grab)
            d.down(start)
            #expect(d.rt.currentCursor() == .grabbing)
            d.move(Vec2(start.x + 35, start.y + 15))
            d.up(Vec2(start.x + 35, start.y + 15))
            #expect(d.rt.state.offset == Vec2(35, 15))
        }
    }

    @Test func closeButtonKeepsItsOwnCursorAndDragReleaseDoesNotDismiss() throws {
        let d = Driver { $0.movable = true; $0.pressCursor = .pointer; $0.bound = 0 }
        let start = try d.point("header")
        let close = try d.point("close")
        d.move(close)
        #expect(d.rt.currentCursor() == .pointer)
        d.move(start)
        d.down(start)
        d.move(close)
        #expect(d.rt.currentCursor() == .grabbing)
        d.up(close)
        #expect(d.rt.state.open && d.rt.currentCursor() == .pointer)
        d.click(close)
        #expect(d.rt.state.closes == 1)
    }

    @Test func resizeTracksTheTrailingCornerAndRestoresBothInputsOnCancel() throws {
        for rtl in [false, true] {
            for movable in [false, true] {
                let d = Driver {
                    $0.rtl = rtl
                    $0.movable = movable
                    $0.resizable = true
                    $0.fit = true
                    $0.minSize = Vec2(340, 240)
                }
                let grip = try d.point("resize")
                let sign: Float = rtl ? -1 : 1
                #expect(grip == Vec2(rtl ? 128 : 472, 322))
                d.move(grip)
                #expect(d.rt.currentCursor() == (rtl ? .resizeNesw : .resizeNwse))
                d.down(grip)
                d.move(Vec2(grip.x - 70 * sign, grip.y - 50))
                #expect(d.rt.state.size == Vec2(340, 240))
                #expect(d.rt.state.offset == (movable ? Vec2(-10 * sign, -10) : .zero))
                d.move(Vec2(grip.x + 22 * sign, grip.y + 18))
                #expect(d.rt.state.size == (movable ? Vec2(382, 278) : Vec2(404, 296)))
                #expect(d.rt.state.offset == (movable ? Vec2(11 * sign, 9) : .zero))
                d.escape()
                #expect(d.rt.state.open && d.rt.state.size == Vec2(360, 260))
                #expect(d.rt.state.offset == .zero)
            }
        }
    }

    @Test func blankPressShieldProtectsEditorsWithoutBlockingInteractiveChildren() throws {
        for preserve in [true, false] {
            let d = Driver {
                $0.preserve = preserve
                $0.footer = true
                $0.movable = true
                $0.resizable = true
            }
            d.click(try d.point("field"))
            #expect(try d.element("field").focused)
            d.click(try d.point("body"))
            #expect(try d.element("field").focused == preserve)
            if preserve {
                for key in ["footer", "header", "resize"] {
                    d.click(try d.point(key))
                    #expect(try d.element("field").focused, "Lost focus after pressing \(key)")
                }
            }
            d.click(try d.point("button"))
            #expect(d.rt.state.presses == 1)
        }
    }
}
