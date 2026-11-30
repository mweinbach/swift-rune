import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Wave 1A Core API — El, Layout, VirtualList, Cursor, Cx, Tx & Wave 1B Stubs Tests")
struct Sync2921CoreApiElCxTxStubsTests {
    private let red = Color.srgb(1.0, 0.0, 0.0)
    private let green = Color.srgb(0.0, 1.0, 0.0)
    private let blue = Color.srgb(0.0, 0.0, 1.0)
    private let yellow = Color.srgb(1.0, 1.0, 0.0)

    private struct TestState {
        var count: Int = 0
        var edit: TextEdit = TextEdit("hello")
        var pickedCount: Int = 0
    }

    private final class StubVirtualItems: VirtualItems {
        typealias State = TestState
        let count = 3
        func key(at index: Int) -> String { "row-\(index)" }
        func estimatedHeight(at index: Int) -> Float { Float(20 + index * 10) }
        func build(at index: Int) -> El<TestState> { text("item \(index)").key("row-\(index)") }
    }

    // MARK: - Layout, Grid, VirtualList, Scroll & Anchor

    @Test("Layout fitContent, shrink preserving minW, and Grid autoFit/autoFill columns")
    func layoutFitShrinkAndGridAutoColumns() {
        var box: El<TestState> = el().wFit().hFit().selfAuto().minW(40).shrink()
        #expect(box.layout.width == .fitContent)
        #expect(box.layout.height == .fitContent)
        #expect(box.layout.alignSelf == nil)
        #expect(box.layout.flexShrink == 1.0)
        // shrink() preserves explicit minWidth instead of overwriting it with 0.
        #expect(box.layout.minWidth == .points(40))

        box.setHFrac(0.5)
        #expect(box.layout.height == .fraction(0.5))

        let autoFitBox: El<TestState> = el().autoFitColumns(120)
        #expect(autoFitBox.layout.displayMode == .grid)
        #expect(autoFitBox.layout.grid?.autoColumnsMode == .autoFit(120))

        let autoFillBox: El<TestState> = el().autoFillColumns(80)
        #expect(autoFillBox.layout.displayMode == .grid)
        #expect(autoFillBox.layout.grid?.autoColumnsMode == .autoFill(80))
    }

    @Test("VirtualListState.clampVirtualOverscan, rowAt, and viewportUncovered")
    func virtualListHelpers() {
        #expect(VirtualListState.clampVirtualOverscan(.nan, 0.5) == nil)
        #expect(VirtualListState.clampVirtualOverscan(1.0, .infinity) == nil)
        let clamped = VirtualListState.clampVirtualOverscan(20.0, 10.0)
        #expect(clamped?.overscan == 8.0)
        #expect(abs((clamped?.edge ?? 0) - min(Float(8.0) - Float(0.05), Float(8.0) * Float(0.95))) < 1e-5)

        let vl = VirtualListState(defaultEstimate: 20)
        vl.setKeys(["a", "b", "c", "d", "e"])
        #expect(vl.rowAt(yInList: 0) == 0)
        #expect(vl.rowAt(yInList: 25) == 1)
        #expect(vl.rowAt(yInList: 999) == nil)
        #expect(vl.viewportUncovered(offset: 0, pinned: false) == true)
    }

    @Test("ScrollSpec.stickBottom, ScrollFade.stops, ScrollPos.source, and anchorRectIn")
    func scrollAndAnchorApis() {
        #expect(ScrollSpec.stickBottom().stickBottom == true)

        let fade = ScrollFade.strength(24).stops([(0.2, 0.4), (0.6, 0.8), (0.9, 0.95), (0.99, 1.0)])
        #expect(fade.style.stops?.count == 3) // capped at 3 interior stops

        let pos = ScrollPos(offset: Vec2(0, 12), max: Vec2(0, 100), viewport: Vec2(300, 200), source: .momentum)
        #expect(pos.source == .momentum)

        // anchorRectIn flips from bottom to top when bottom overflows boundary
        let placed = anchorRectIn(
            [50, 90, 90, 110],
            size: (40, 30),
            side: .bottom,
            align: .start,
            gap: 4,
            bounds: [0, 0, 200, 115]
        )
        #expect(placed[1] < 90)
    }

    // MARK: - Cursor New Cases & CSS Names

    @Test("Cursor enum includes all Wave 1A cases with valid CSS names")
    func cursorCasesAndCssNames() {
        let cases: [(Cursor, String)] = [
            (.wait, "wait"),
            (.progress, "progress"),
            (.help, "help"),
            (.zoomIn, "zoom-in"),
            (.zoomOut, "zoom-out"),
            (.allScroll, "all-scroll"),
            (.alias, "alias"),
            (.copy, "copy"),
            (.notAllowed, "not-allowed"),
            (.resizeN, "n-resize"),
            (.resizeS, "s-resize"),
            (.resizeE, "e-resize"),
            (.resizeW, "w-resize"),
            (.resizeNwse, "nwse-resize"),
            (.resizeNesw, "nesw-resize"),
        ]
        for (cursor, expectedCss) in cases {
            #expect(cursor.cssName == expectedCss)
        }
    }

    // MARK: - El Constructors, Modifiers, ARIA, Drop, Input & CoW Clone Integrity

    @Test("El constructors, modifiers, and CoW clone preserve all Wave 1A cold fields")
    func elConstructorsModifiersAndCowClone() {
        let hl: El<TestState> = hairline(.white)
        #expect(hl._cold?.isHairline == true)

        let pt: El<TestState> = positionedText(PositionedText(entries: [.init(text: "hi", x: 1, y: 2)]))
        #expect(pt._cold?.positionedTextPayload?.entries.count == 1)

        let fillColor = red
        let cv: El<TestState> = canvasWith { sz, _ in Shape().rect([0, 0, sz.x, sz.y], color: fillColor) }
        #expect(cv._cold?.shapeBuilder != nil)

        let px = Pixels()
        let liveRot = Live<Float>(0.5)
        let liveRange = Live<Float>(42.0)

        var base: El<TestState> = El<TestState>(direction: .column)
            .key("root")
        base.anchor = Anchor(key: "btn", side: .bottom)
        base = base
            .anchoredIn("bounds")
            .virtualItems(StubVirtualItems())
            .virtualOverscan(2.0, 0.5)
            .virtualRowsAppendOnly()
            .virtualSelectedRow("row-1")
            .cutoutCircles([(Vec2(10, 10), 4, 8)])
            .iconStrokeScale(1.5)
            .effectAppliesOpacity(true)
            .lineFill(LineFill.new(start: 0, end: 5).bg(blue))
            .spanBox(0..<3, SpanBox.new().bg(red).padX(4).radius(2))
            .overline(0..<3, green)
            .inline(at: 0, slot: InlineBox.new(width: 12, height: 12), child: el())
            .textIndent(16)
            .alignY(.center)
            .nowrap()
            .elideMiddle()
            .selectionEnabled(false)
            .linkCursor(.pointer)
            .linkMenu(false)

        base = base
            .pixelsTint(.white)
            .imageFilter(.nearest)
            .pixelsWrap(px, rect: [0, 0, 16, 16], .mirror)
            .imageMenu(ImageMenu().fileName("pic.png").address("https://example.com"))
            .hoverFill(red)
            .pressFill(blue)
            .hoverBorder(green)
            .pressBorder(.white)
            .hoverTracksBounds()
            .hoverGroupPointer()
            .noScrollAnchor()
            .rideBottom(40)
            .liveRotation(liveRot)
            .liveRangeValue(liveRange)
            .pressOffset(0, 2)
            .loopTimes(3)
            .frameMotion(Spring.snappy)
            .transitionMotion(Spring.snappy, Spring.smooth)
            .matchedMotion(Spring.snappy)
            .pressMotion(Spring.snappy, Spring.smooth)
            .groupFocusWithin("grp")
            .groupMotion(Spring.snappy, Spring.smooth)
            .enterInInstant()
            .matchedInPlace()

        base = base
            .directionalFocus()
            .focusRingFor("target", width: 2, offset: 1, color: blue)
            .focusRingRadius(6)
            .keyboardFocusOnly()
            .focusBorder(.white)
            .pressOnReturn()
            .hoverPassesBelow()
            .wheelDismissBelow()
            .touchDragAxis(horizontal: true)
            .caretBrowsing(true)
            .modalWheelOutside()
            .modalSecondaryRepost()
            .modalTrap()
            .help("Copy")
            .helpDelay(0.4)
            .helpKeys([.cmd(), .text("C")])
            .revealCaretOnFocus(false)
            .lineHomeEnd(true)
            .inputMode(.email)
            .autofill(.email)
            .windowResize(.southEast)
            .imeOptionAsAltMode(.left)
            .data("payload-123")
            .systemMaterialWith(.popover, MaterialParams().saturation(1.2))

        base = base
            .roleDescription("Custom Widget")
            .ariaDisabled(true)
            .multiselectable(true)
            .required(true)
            .hasPopup(.menu)
            .orientation(.horizontal)
            .autoComplete(.both)
            .current(.page)
            .controls("panel-1")
            .owns("child-1")
            .listStart(5)
            .rowCount(10)
            .columnCount(4)
            .rowIndex(2)
            .columnIndex(3)
            .onA11yAction("refresh") { s, _ in s.count += 1 }
            .onFocusLost { s, _ in s.count += 1 }
            .onFocusChange { s, _, _ in s.count += 1 }
            .onInputSelection { s, _ in s.count += 1 }
            .onPillPress { _, _, _, _ in true }
            .onEdgeDrag(.left, width: 20) { _, _, _ in }
            .acceptsDrag { _ in true }
            .dropFeedback { _ in .copy() }

        #expect(base.keyRef() == "root")
        #expect(base.anchor?.boundaryKey == "bounds")
        #expect(base.userData(as: String.self) == "payload-123")

        // Trigger CoW ElColdData.clone() by copying `base` and mutating one field on `mutated`.
        var mutated = base
        mutated = mutated.helpDelay(0.9)
        #expect(base._cold?.helpDelaySeconds == 0.4)
        #expect(mutated._cold?.helpDelaySeconds == 0.9)
        // Verify cloned fields survived CoW intact on `mutated`!
        #expect(mutated._cold?.virtualSelectedRow == "row-1")
        #expect(mutated._cold?.iconStrokeScale == 1.5)
        #expect(mutated._cold?.effectAppliesOpacity == true)
        #expect(mutated._cold?.imageFilter == .nearest)
        #expect(mutated._cold?.pressOffset == Vec2(0, 2))
        #expect(mutated._cold?.loopTimesCount == 3)
        #expect(mutated._cold?.directionalFocus == true)
        #expect(mutated._cold?.focusRingFor?.key == "target")
        #expect(mutated._cold?.inputMode == .email)
        #expect(mutated._cold?.autofill == .email)
        #expect(mutated._cold?.windowResizeEdge == .southEast)
        #expect(mutated._cold?.optionAsAltMode == .left)
        #expect(mutated._cold?.a11yAriaDisabled == true)
        #expect(mutated._cold?.a11yHasPopup == .menu)
        #expect(mutated._cold?.a11yControls == "panel-1")
        #expect(mutated._cold?.a11yListStart == 5)
        #expect(mutated.userData(as: String.self) == "payload-123")
    }

    @Test("El.highlightTexts recursively highlights text descendants and InputSpec propagates new fields")
    func highlightTextsAndInputSpec() {
        let hiColor = yellow
        let tree: El<TestState> = el().child(text("alpha beta"))
            .highlightTexts { s in
                s.contains("beta") ? [TextHighlight(6..<10, bg: hiColor)] : []
            }
        #expect(tree.children[0].textHighlights?.count == 1)

        let spec = InputSpec(
            readOnly: true,
            revealCaretOnFocus: false,
            lineHomeEnd: true,
            inputMode: .numeric,
            autofill: .oneTimeCode,
            nowrap: true
        )
        let field = textInput(key: "otp", \TestState.edit, spec: spec)
        #expect(field.a11yReadOnly == true)
        #expect(field._cold?.revealCaretOnFocus == false)
        #expect(field._cold?.lineHomeEnd == true)
        #expect(field._cold?.inputMode == .numeric)
        #expect(field._cold?.autofill == .oneTimeCode)
        #expect(field.textStyle.wrap == .noWrap)
    }

    // MARK: - Tx, Cx, App & Wave 1B Stubs

    @Test("Tx context reads, deferred requests, path validation, and Tx.merge")
    func txApisAndMerge() {
        var tx1 = Tx()
        tx1.linkRectValue = [1, 2, 30, 12]
        tx1.pressingValue = true
        tx1.pressPointValue = PointerEvent(x: 4, y: 5, windowX: 14, windowY: 15, w: 40, h: 20, pressing: true)
        tx1.hoveredKeyPath = "nav/btn"
        tx1.focusedElementKey = "form/email"
        tx1.scaleValue = 2.0
        tx1.windowMaximizedValue = true

        #expect(tx1.linkRect() == [1, 2, 30, 12])
        #expect(tx1.pressing() == true)
        #expect(tx1.pressPoint()?.w == 40)
        #expect(tx1.isHovered("btn") == true)
        #expect(tx1.focusWithin("form") == true)
        #expect(tx1.scale() == 2.0)
        #expect(tx1.windowMaximized() == true)

        if case .failure(.empty) = tx1.openPath("   ") {
            // expected
        } else {
            Issue.record("expected .empty for whitespace path")
        }
        if case .failure(.invalid) = tx1.revealPath("/tmp/a\0b") {
            // expected
        } else {
            Issue.record("expected .invalid for NUL byte path")
        }
        if case .success = tx1.openPath("/tmp/file.txt") {
            // expected
        } else {
            Issue.record("expected .success for valid openPath")
        }
        if case .success = tx1.revealPath("/tmp/dir") {
            // expected
        } else {
            Issue.record("expected .success for valid revealPath")
        }

        var tx2 = Tx()
        tx2.elementsAt(10, 20) { (_: inout TestState, _, _) in }
        tx2.elementsAtAny(10, 20) { _, _ in }
        tx2.readElements { (_: inout TestState, _, _) in }
        tx2.readLayout("box") { (_: inout TestState, _, _) in }
        tx2.readPresented("box") { (_: inout TestState, _, _) in }
        tx2.textOffsetAt("doc", x: 5, y: 5) { (_: inout TestState, _, _) in }
        tx2.textLine("doc", byteOffset: 0) { (_: inout TestState, _, _) in }
        tx2.cancelPointer()
        tx2.stopScroll("list")
        tx2.scrollKeyCenterAt("row-5", centerY: 120)
        tx2.resolveFieldMenu("copy")
        tx2.setDropOperation(.copy)
        tx2.setDropDescription(.copyTo("Inbox"))
        tx2.requestPoll()
        tx2.requestUrgentFrame()
        tx2.holdFrame(maxSeconds: 0.05)
        tx2.haptic(.selection)
        tx2.setEmojiFamily("Apple Color Emoji")
        tx2.setColorScheme(.dark)
        tx2.setWindowBackdrop(.mica)
        tx2.setResizeAnchor(.center)
        tx2.setWindowSizeLimits(min: (320, 240), max: (1920, 1080))
        tx2.setWindowAspectRatio((16, 9))
        tx2.dragResizeWindow(.east)
        tx2.setFullScreen(true)
        tx2.setDocumentEdited(true)
        tx2.setRepresentedFile(URL(fileURLWithPath: "/tmp/doc.md"))

        tx1.merge(tx2)
        #expect(tx1.multiPickReads.count == 2)
        #expect(tx1.elementsReads.count == 1)
        #expect(tx1.layoutReads.count == 1)
        #expect(tx1.presentedReads.count == 1)
        #expect(tx1.textOffsetReads.count == 1)
        #expect(tx1.textLineReads.count == 1)
        #expect(tx1.cancelPointerRequested == true)
        #expect(tx1.stopScrollKeys == ["list"])
        #expect(tx1.scrollOffsetRequests.last?.centerAnchor == true)
        #expect(tx1.fieldMenuResolution?.picked == "copy")
        #expect(tx1.hapticRequests == [.selection])
        #expect(tx1.pathRequests.count == 2)
        #expect(tx1.colorSchemeRequest == .dark)
        #expect(tx1.windowBackdropRequest == .mica)
        #expect(tx1.resizeAnchorRequest == .center)
        #expect(tx1.dragResizeWindowEdge == .east)
        #expect(tx1.setFullScreenRequest == true)
        #expect(tx1.documentEditedRequest == true)
    }

    @Test("Cx new environment queries and Runtime setters")
    func cxEnvironmentAndRuntimeSetters() {
        let rt = Runtime<TestState>(state: TestState(), viewport: Vec2(400, 300), pixelScale: 2.0) { _, _ in el() }
        rt.setSystemLanguages(["en-US", "de-DE"])
        rt.setSystemTextScale(1.25)
        rt.setSystemReducedTransparency(true)
        rt.setFullScreenState(true)
        rt.setMaximizedState(true)
        rt.setFullScreenTopInset(28)
        rt.setWindowManagerState(WindowManagerState(decorationMode: .client, tiledEdges: TiledEdges(left: true)))
        rt.setWindowBackdrop(.acrylic)
        rt.setSupportedWindowBackdrops(Set<WindowBackdrop>([.acrylic, .mica]))
        rt.setRendererKind(.cpu)
        rt.setKeyboardInset(260)
        rt.setPointerLocked(true)

        #expect(rt.systemLanguages() == ["en-US", "de-DE"])
        #expect(rt.systemTextScale() == 1.25)
        #expect(rt.systemReducedTransparency() == true)
        #expect(rt.isFullScreen() == true)
        #expect(rt.isMaximized() == true)
        #expect(rt.fullScreenTopInset() == 28)
        #expect(rt.windowManagerState().decorationMode == DecorationMode.client)
        #expect(rt.windowBackdrop() == .acrylic)
        #expect(rt.windowBackdropSupported(.acrylic) == true)
        #expect(rt.windowBackdropSupported(.blur) == false)
        #expect(rt.rendererKind() == .cpu)
        #expect(rt.keyboardInset() == 260)
        #expect(rt.pointerLocked() == true)

        var cx = Cx<TestState>(viewport: Vec2(400, 300))
        cx.pressCursor(.pointer)
        #expect(cx.envState.defaults.pressCursor == .pointer)
        #expect(cx.windowBackdropSupported(.none) == true)
    }

    @Test("App Wave 1B hooks/options, Credential redaction, DragOperations, PillStyle & TextEdit prep fields")
    func appAndWave1BStubs() {
        let app = App<TestState>(title: "Wave1A", size: Vec2(640, 480), state: TestState()) { _, _ in el() }
            .appId("com.rune.wave1a")
            .vsync(false)
            .mediaKeys(true)
            .gpuMemoryPolicy(.performance)
            .gpuLossPolicy(.terminal)
            .prewarmEffects([.blur, .layers])
            .cpuFirst(.off)
            .resizeSync(.on)
            .keyboardDispatch(.immediate)
            .pointerDispatch(.immediate)
            .colorScheme(.dark)
            .windowBackdrop(.mica)
            .windowsWindow(WindowsWindowOptions().noActivate().toolWindow())
            .emojiFamily("Apple Color Emoji")
            .maxNativeMaterials(8)
            .wideColor(true)
            .aspectRatio(16, 9)
            .maxSize(1920, 1080)
            .trimHeapAtRest(true)
            .settleReady { true }
            .onPower { _, _, _ in }
            .onCloseRequest { _, _ in .close }
            .onQuitRequest { _, _ in .quit }
            .onGpuFallback { _ in }

        #expect(app.appIdValue == "com.rune.wave1a")
        #expect(app.vsyncEnabled == false)
        #expect(app.mediaKeysEnabled == true)
        #expect(app.gpuMemoryPolicyValue == .performance)
        #expect(app.gpuLossPolicyValue == .terminal)
        #expect(app.prewarmEffectsValue == [.blur, .layers])
        #expect(app.cpuFirstMode == .off)
        #expect(app.colorSchemeValue == .dark)
        #expect(app.windowBackdropValue == .mica)
        #expect(app.wideColorEnabled == true)
        #expect(app.trimHeapAtRestEnabled == true)
        #expect(app.settleReadyHook?() == true)

        let cred = Credential(account: "alice", secret: Array("super-secret-token".utf8))
        #expect(!cred.description.contains("super-secret-token"))
        #expect(!cred.debugDescription.contains("super-secret-token"))
        #expect(cred.description.contains("alice"))

        let ops: DragOperations = [.copy, .move, .link]
        #expect(ops.resolve(.none) == .copy)
        #expect(ops.resolve(Mods(cmd: true)) == .move)
        #expect(ops.resolve(Mods(alt: true, cmd: true)) == .link)

        let pill = PillStyle.default.padX(8).marginX(3).radius(6)
        #expect(pill.padX == 8)
        #expect(pill.marginX == 3)
        #expect(pill.radius == 6)

        var edit = TextEdit("abc")
        edit.allowColor = true
        edit.lineHomeEnd = true
        edit.extraCarets = [Caret(anchor: 0, focus: 2)]
        #expect(edit.allowColor == true)
        #expect(edit.lineHomeEnd == true)
        #expect(edit.extraCarets.count == 1)

        let watch = watchDisplayQueue(pending: { false }, dispatch: {})
        watch.cancel()
        #expect(watch.id > 0)
    }

    @Test("hoverMotion clears hoverMotionIsDefault so later tokenHoverMotion does not overwrite it")
    func hoverMotionOverridesTokenDefault() {
        let tokenEnter = Anim<Float>(curve: .spring(.smooth))
        let tokenExit = Anim<Float>(curve: .spring(.smooth))
        let explicitEnter = Anim<Float>(curve: .spring(.snappy))
        let explicitExit = Anim<Float>(curve: .spring(.snappy))
        let laterTokenEnter = Anim<Float>(curve: .instant)
        let laterTokenExit = Anim<Float>(curve: .instant)

        let e: El<TestState> = el()
            .tokenHoverMotion(tokenEnter, tokenExit)
            .hoverMotion(explicitEnter, explicitExit)
            .tokenHoverMotion(laterTokenEnter, laterTokenExit)

        #expect(e._cold?.hoverMotionIsDefault == false)
        #expect(e.hoverMotionCurves()?.enter == explicitEnter)
        #expect(e.hoverMotionCurves()?.exit == explicitExit)
    }

    @Test("on*Any handlers delegate to primary ElementHandlers slots and preserve activation semantics")
    func anyHandlersDelegateToPrimarySlots() {
        var state = TestState()
        var tx = Tx()
        var log: [String] = []

        let e: El<TestState> = el()
            .onFocusChangeAny { focused, _ in log.append("focus:\(focused)") }
            .onFocusWithinChangeAny { within, _ in log.append("within:\(within)") }
            .onKeyAny { _, _ in log.append("key"); return true }
            .onLayoutAny { rect, _ in log.append("layout:\(Int(rect[2]))") }
            .onVisibleAny { on, _ in log.append("visible:\(on)") }
            .onPressTxAny { tx in tx.liveOnly(); log.append("press") }
            .onWheelAny { _, _ in log.append("wheel"); return true }
            .onMagnifyAny { _, _ in log.append("magnify"); return true }

        #expect(e.role == .button)
        #expect(e.focusable == true)
        #expect(e.explicitlyFocusable == false)
        #expect(e.handlers.hasPress == true)
        #expect(e.handlers.onFocusChange != nil)
        #expect(e.handlers.onFocusWithinChange != nil)
        #expect(e.handlers.onKey != nil)
        #expect(e.handlers.onLayout != nil)
        #expect(e.handlers.onVisible != nil)
        #expect(e.handlers.onClick != nil)
        #expect(e.handlers.onWheel != nil)
        #expect(e.handlers.onMagnify != nil)

        e.handlers.onFocusChange?(&state, true, &tx)
        e.handlers.onFocusWithinChange?(&state, false, &tx)
        #expect(e.handlers.onKey?(&state, KeyEvent(key: .enter), &tx) == true)
        e.handlers.onLayout?(&state, [0, 0, 120, 40], &tx)
        e.handlers.onVisible?(&state, true, &tx)
        e.handlers.onClick?(&state, &tx)
        #expect(tx.liveOnlyRequested == true)
        #expect(e.handlers.onWheel?(&state, WheelEvent(dx: 0, dy: 1), &tx) == true)
        #expect(e.handlers.onMagnify?(&state, MagnifyEvent(delta: 0.1, x: 0, y: 0), &tx) == true)

        #expect(log == ["focus:true", "within:false", "key", "layout:120", "visible:true", "press", "wheel", "magnify"])
    }

    @Test("Upstream handler signatures: multi-edge onEdgeDrag, onInputCopy, fieldMenu, onLinkHover, pointerLock, onAnyPress, bindPath")
    func upstreamHandlerSignaturesAndPathBind() {
        var state = TestState()
        var tx = Tx()

        // Multi-edge onEdgeDrag + non-finite width clamping
        let edgesEl: El<TestState> = el()
            .onEdgeDrag(.left, width: 20) { s, d, _ in s.count += Int(d.delta.x) }
            .onEdgeDrag(.right, width: .nan) { s, _, _ in s.count += 10 }
            .onEdgeDrag(.bottom, width: -5) { s, _, _ in s.count += 100 }
        #expect(edgesEl.handlers.edgeDrags.count == 3)
        #expect(edgesEl.handlers.edgeDrags[.left]?.width == 20)
        #expect(edgesEl.handlers.edgeDrags[.right]?.width == 0)
        #expect(edgesEl.handlers.edgeDrags[.bottom]?.width == 0)

        // onInputCopy returns ClipboardContent? with cut Bool
        let copyEl: El<TestState> = el().onInputCopy { _, isCut, _ in
            ClipboardContent(isCut ? "cut-text" : "copy-text")
        }
        #expect(copyEl.handlers.onInputCopy?(&state, true, &tx)?.text == "cut-text")
        #expect(copyEl.handlers.onInputCopy?(&state, false, &tx)?.text == "copy-text")

        // fieldMenu takes both build and onPick
        var pickedId: String?
        let fieldEl: El<TestState> = el().fieldMenu({ _, _, menu in
            menu.item("custom", "Custom Action")
        }, onPick: { s, id, _, _ in
            s.count += 1
            pickedId = id
        })
        let menuCtx = FieldMenuContext(point: PointerPress(window: Vec2(10, 20), local: Vec2(10, 20), elementSize: Vec2(100, 30)), hitOffset: 2, caret: 2, selection: 0..<0, misspelledWord: nil)
        let builtMenu = fieldEl.handlers.onFieldMenu?.build(&state, menuCtx, PopupMenu())
        #expect(builtMenu?.entries.count == 1)
        fieldEl.handlers.onFieldMenu?.onPick(&state, "custom", menuCtx, &tx)
        #expect(pickedId == "custom")
        #expect(state.count == 1)

        // onLinkHover takes optional link id + optional [Float] rect on text elements
        var hoveredLink: (String?, [Float]?) = (nil, nil)
        let linkText: El<TestState> = text("Open docs").onLinkHover { _, id, rect, _ in
            hoveredLink = (id, rect)
        }
        linkText.handlers.onLinkHover?(&state, "https://example.com", [10, 20, 40, 14], &tx)
        #expect(hoveredLink.0 == "https://example.com")
        #expect(hoveredLink.1 == [10, 20, 40, 14])

        // pointerLock takes Vec2 delta and returns Void
        var lockDelta = Vec2.zero
        let lockEl: El<TestState> = el().pointerLock { _, delta, _ in
            lockDelta = delta
        }
        lockEl.handlers.pointerLockHandler?(&state, Vec2(12, -3), &tx)
        #expect(lockDelta == Vec2(12, -3))

        // onAnyPress takes PointerButton + PointerEvent and returns Void
        var observedBtn: PointerButton?
        var observedEvent: PointerEvent?
        let pressEl: El<TestState> = el().onAnyPress { _, btn, ev, _ in
            observedBtn = btn
            observedEvent = ev
        }
        let sampleEv = PointerEvent(x: 5, y: 6, windowX: 15, windowY: 16, w: 80, h: 40, pressing: true)
        pressEl.handlers.onAnyPress?(&state, .secondary, sampleEv, &tx)
        #expect(observedBtn == .secondary)
        #expect(observedEvent == sampleEv)

        // bindPath chains multiple calls in order and PathBind chains handlers + children + merges into ElementHandlers
        var trace: [String] = []
        let boundEl: El<TestState> = el()
            .bindPath { path, patch in
                trace.append("first:\(path)")
                patch
                    .onPointerMoveAny { ev, tx in
                        trace.append("move1:\(Int(ev.x))")
                        tx.liveOnly()
                    }
                    .onHoverChangeAny { inside, tx in
                        trace.append("hover1:\(inside)")
                        tx.liveOnly()
                    }
                    .onScrollOffset { pos in
                        trace.append("scroll1:\(Int(pos.offset.y))")
                    }
                    .child(el().key("overlay-1"))
            }
            .bindPath { path, patch in
                trace.append("second:\(path)")
                patch
                    .onPointerMoveAny { ev, tx in
                        trace.append("move2:\(Int(ev.x))")
                        tx.liveOnly()
                    }
                    .onHoverChangeAny { inside, _ in
                        trace.append("hover2:\(inside)")
                        // does NOT set liveOnly -> merged liveOnly becomes false
                    }
                    .onScrollOffset { pos in
                        trace.append("scroll2:\(Int(pos.offset.y))")
                    }
                    .child(el().key("overlay-2"))
            }

        var patch = PathBind<TestState>()
        boundEl.handlers.onPathBind?("root/area", &patch)
        #expect(patch.children.map { $0.keyRef() } == ["overlay-1", "overlay-2"])

        var merged = ElementHandlers<TestState>()
        patch.mergeInto(&merged)

        var moveTx = Tx()
        merged.onPointerMove?(&state, PointerPress(window: Vec2(20, 30), local: Vec2(7, 8), elementSize: Vec2(100, 50)), &moveTx)
        #expect(moveTx.liveOnlyRequested == true)

        var hoverTx = Tx()
        merged.onHoverChange?(&state, true, &hoverTx)
        #expect(hoverTx.liveOnlyRequested == false)

        merged.onScrollOffset?(ScrollPos(offset: Vec2(0, 42), max: Vec2(0, 200), viewport: Vec2(100, 100)))

        #expect(trace == [
            "first:root/area",
            "second:root/area",
            "move1:7",
            "move2:7",
            "hover1:true",
            "hover2:true",
            "scroll1:42",
            "scroll2:42",
        ])
    }
}
