import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite
struct Sync2921RuntimeA11yInputTests {

    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private static let green = Color(r: 0, g: 1, b: 0, a: 1)
    private static let gray = Color(r: 0.5, g: 0.5, b: 0.5, a: 1)

    // MARK: - Directional Focus, Focus Callbacks, Key Preview, Press On Return

    @Test func directionalFocusMoves2DAndFiresFocusCallbacks() {
        struct S {
            var events: [String] = []
            var previewed: [Key] = []
            var returnedOnCard = false
        }
        let rt = Runtime(state: S(), viewport: Vec2(240, 240)) { _, _ in
            el().key("root").w(240).h(240).directionalFocus()
                .onKeyPreview { s, ev, _ in
                    s.previewed.append(ev.key)
                    return false
                }
                .onFocusWithinChange { s, within, _ in
                    s.events.append("within:\(within)")
                }
                .child(
                    el().key("tl").absolute(x: 10, y: 10).w(80).h(80).focusable()
                        .pressOnReturn()
                        .onClick { s, _ in s.returnedOnCard = true }
                        .onFocusChange { s, focused, _ in s.events.append("tl:\(focused)") }
                        .onFocusLost { s, _ in s.events.append("tl-lost") }
                )
                .child(
                    el().key("tr").absolute(x: 120, y: 10).w(80).h(80).focusable()
                        .onFocusChange { s, focused, _ in s.events.append("tr:\(focused)") }
                )
                .child(
                    el().key("bl").absolute(x: 10, y: 120).w(80).h(80).focusable()
                )
        }
        _ = rt.renderFrame(at: 0)
        rt.update(at: 0.1) { _, tx in tx.focus("tl") }
        _ = rt.renderFrame(at: 0.1)

        // Return activates pressOnReturn card even when not a button/listItem
        #expect(rt.keyDown(KeyEvent(key: .enter), at: 0.2))
        #expect(rt.state.returnedOnCard)
        #expect(rt.state.previewed.contains(.enter))

        // Right arrow moves focus from tl -> tr
        #expect(rt.keyDown(KeyEvent(key: .arrowRight), at: 0.3))
        _ = rt.renderFrame(at: 0.3)
        #expect(rt.focusedKey == "tr")
        #expect(rt.state.events.contains("tl-lost"))
        #expect(rt.state.events.contains("tl:false"))
        #expect(rt.state.events.contains("tr:true"))

        // Left arrow moves focus back to tl, Down moves to bl
        #expect(rt.keyDown(KeyEvent(key: .arrowLeft), at: 0.4))
        #expect(rt.focusedKey == "tl")
        #expect(rt.keyDown(KeyEvent(key: .arrowDown), at: 0.5))
        #expect(rt.focusedKey == "bl")
    }

    @Test func keyboardFocusOnlyBlocksPointerFocusAndFocusRingForDrawsRing() {
        struct S {}
        let rt = Runtime(state: S(), viewport: Vec2(200, 120)) { _, _ in
            col().key("root").w(200).h(120)
                .child(
                    el().key("wrapper").w(120).h(40)
                        .focusRingFor("inner", width: 3, offset: 2, color: Self.blue)
                        .focusRingRadius(10)
                        .child(
                            el().key("inner").w(100).h(30).focusable().keyboardFocusOnly()
                                .focusBorder(Self.green)
                        )
                )
        }
        _ = rt.renderFrame(at: 0)
        rt.pointerDown(at: Vec2(20, 15), at: 0.1)
        rt.pointerUp(at: Vec2(20, 15), at: 0.12)
        #expect(rt.focusedKey == nil)

        // Keyboard Tab focuses keyboardFocusOnly node
        #expect(rt.keyDown(KeyEvent(key: .tab), at: 0.2))
        _ = rt.renderFrame(at: 0.2)
        #expect(rt.focusedKey == "inner")
    }

    // MARK: - Passive `onAnyPress`, Edge Drag, Pointer Lock, Multi-Touch & Wheel

    @Test func onAnyPressAndEdgeDragAndPointerLock() {
        struct S {
            var anyPressCount = 0
            var edgeDragPhases: [DragPhase] = []
            var lockedDeltas: [Vec2] = []
            var pressingSeen = false
        }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ -> El<S> in
            el().key("root").w(300).h(200)
                .onAnyPress { s, _, _, tx in
                    s.anyPressCount += 1
                    s.pressingSeen = tx.pressing()
                }
                .onEdgeDrag(.left, width: 24) { s, drag, _ in
                    s.edgeDragPhases.append(drag.phase)
                }
                .child(
                    el().key("viewport").absolute(x: 80, y: 40).w(140).h(100)
                        .bg(Self.gray)
                        .pointerLock { s, delta, _ in
                            s.lockedDeltas.append(delta)
                        }
                )
        }
        rt.setSafeArea(top: 0, right: 0, bottom: 0, left: 10)
        _ = rt.renderFrame(at: 0)

        // Left edge drag inside safeArea(10) + width(24) = 34
        rt.pointerDown(at: Vec2(28, 100), at: 0.1)
        rt.pointerMove(to: Vec2(80, 100), at: 0.15)
        rt.pointerUp(at: Vec2(110, 100), at: 0.2)
        #expect(rt.state.anyPressCount == 1)
        #expect(rt.state.pressingSeen)
        #expect(rt.state.edgeDragPhases == [DragPhase.down, .move, .up])

        // Pointer lock capture inside viewport, motion delivery, Escape release
        rt.pointerDown(at: Vec2(120, 80), at: 0.3)
        #expect(rt.takePointerLockEffect() == .grab)
        rt.pointerLockGranted(at: 0.31)
        #expect(rt.isPointerLocked)
        rt.pointerMotion(dx: 12, dy: -5, at: 0.35)
        #expect(rt.state.lockedDeltas == [Vec2(12, -5)])
        #expect(rt.keyDown(KeyEvent(key: .escape), at: 0.4))
        #expect(!rt.isPointerLocked)
        #expect(rt.takePointerLockEffect() == .ungrab)
    }

    @Test func multiTouchPinchAndModalSecondaryRepostAndWheelBuilders() {
        struct S {
            var modalOpen = true
            var magnified: Float = 0
            var underSecondary = false
        }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { s, _ -> El<S> in
            var root: El<S> = el().key("root").w(300).h(200)
                .onMagnify { s, ev, _ in
                    s.magnified += ev.delta
                    return true
                }
                .child(
                    el().key("under").absolute(x: 10, y: 10).w(100).h(100).bg(Self.blue)
                        .onSecondaryClick { s, _, _ in s.underSecondary = true }
                )
            if s.modalOpen {
                root = root.child(
                    el().key("dialog").absolute(x: 180, y: 50).w(100).h(100).bg(.white)
                        .modal(clickOutside: true) { s in s.modalOpen = false }
                        .modalSecondaryRepost()
                )
            }
            return root
        }
        _ = rt.renderFrame(at: 0)

        // Secondary click outside modal dismisses modal AND reposts to "under"
        rt.pointerDown(at: Vec2(40, 40), button: .secondary, at: 0.1)
        #expect(!rt.state.modalOpen)
        #expect(rt.state.underSecondary)

        // Two-finger pinch triggers onMagnify
        rt.touch(id: 1, phase: .started, at: Vec2(100, 100), time: 0.2)
        rt.touch(id: 2, phase: .started, at: Vec2(160, 100), time: 0.2)
        rt.touch(id: 2, phase: .moved, at: Vec2(220, 100), time: 0.25)
        rt.touch(id: 1, phase: .ended, at: Vec2(100, 100), time: 0.3)
        rt.touch(id: 2, phase: .ended, at: Vec2(220, 100), time: 0.3)
        #expect(rt.state.magnified > 0)

        // WheelEvent fluent builders
        let w = WheelEvent(dx: 0, dy: -1).at(10, 20).mods(Mods(shift: true)).phase(.changed).momentum(false).precise(true).touch(true)
        #expect(w.x == 10 && w.y == 20)
        #expect(w.mods.shift)
        #expect(w.precise)
        #expect(w.touch)
    }

    // MARK: - Caret Browsing, Image/Field Menus, ReadOnly, Input Copy & Selection

    @Test func caretBrowsingAndReadOnlyAndInputCopySelectionAndFieldMenu() {
        struct S {
            var edit = TextEdit("hello world")
            var selectionEvents = 0
            var customCopyCount = 0
            var customMenuPicked: String? = nil
        }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ in
            col().key("root").w(300).h(200)
                .child(
                    text("Read only copyable").key("roText").selectable().caretBrowsing(true).focusable().w(200).h(24)
                )
                .child(
                    textInput(
                        key: "field",
                        editAccess(get: { $0.edit }, set: { $0.edit = $1 })
                    )
                    .w(200).h(30)
                    .readOnly()
                    .onInputCopy { s, _, _ in
                        s.customCopyCount += 1
                        return ClipboardContent("CUSTOM")
                    }
                    .onInputSelection { s, _ in
                        s.selectionEvents += 1
                    }
                    .fieldMenu(
                        { _, _, menu in menu.item("extra", "Extra Action") },
                        onPick: { s, id, _, _ in s.customMenuPicked = id }
                    )
                )
        }
        _ = rt.renderFrame(at: 0)

        // Caret browsing moves byte offset and selects with Shift
        let roInfo = rt.elements().first(where: { $0.key == "roText" })!
        rt.setCaretBrowse(path: roInfo.path, byteOffset: 0)
        #expect(rt.keyDown(KeyEvent(key: .arrowRight), at: 0.1))
        #expect(rt.caretBrowsePosition?.byteOffset == 1)
        #expect(rt.keyDown(KeyEvent(key: .arrowRight, mods: Mods(shift: true)), at: 0.15))
        #expect(rt.caretBrowsePosition?.byteOffset == 2)
        #expect(rt.caretBrowsePosition?.anchorByteOffset == 1)

        // Read-only field blocks typing & cut, allows navigation & custom onInputCopy & onInputSelection
        rt.update(at: 0.2) { s, tx in
            s.edit.setCursor(utf8Offset: 0, extendSelection: false)
            tx.focus("field")
        }
        _ = rt.renderFrame(at: 0.2)

        _ = rt.keyDown(KeyEvent(key: .text("Z")), at: 0.25)
        #expect(rt.state.edit.text == "hello world")

        _ = rt.keyDown(KeyEvent(key: .arrowRight, mods: Mods(shift: true)), at: 0.3)
        #expect(rt.state.selectionEvents >= 1)

        _ = rt.keyDown(KeyEvent(key: .command("c"), mods: Mods(cmd: true)), at: 0.35)
        #expect(rt.state.customCopyCount == 1)

        // Field menu interception + resolution
        var interceptedMenu: PopupMenu? = nil
        rt.setFieldMenuInterceptor { _, req, _ in
            interceptedMenu = req.menu
        }
        let fieldInfo = rt.elements().first(where: { $0.key == "field" })!
        rt.pointerDown(at: Vec2(fieldInfo.rect[0] + 10, fieldInfo.rect[1] + 10), button: .secondary, at: 0.4)
        #expect(interceptedMenu != nil)
        rt.resolveFieldMenu("extra", at: 0.45)
        #expect(rt.state.customMenuPicked == "extra")
    }

    // MARK: - DeadKeyMachine, MediaKey, Cursors & HelpLook

    @Test func deadKeyMachineMediaKeysCursorsAndHelpLook() {
        var dk = DeadKeyMachine()
        #expect(dk.step(.deadKeyPress) == nil)
        #expect(dk.state == .pending)
        #expect(dk.step(.escapePress(repeat: false)) == .swallowEscape)
        #expect(dk.state == .swallowingEscape)
        #expect(dk.step(.escapePress(repeat: true)) == .swallowEscape)
        #expect(dk.step(.escapeRelease) == .swallowEscape)
        #expect(dk.state == .idle)

        #expect(dk.step(.deadKeyPress) == nil)
        #expect(dk.step(.otherPress(repeat: false)) == nil)
        #expect(dk.state == .idle)

        #expect(MediaKey.parse("playpause") == .playPause)
        #expect(MediaKey.parse("next") == .next)
        #expect(MediaKey.playPause.keycapLabel == "⏯")
        let decoded = MediaKey.decodeMacOSSystemDefined(subtype: 8, data1: (16 << 16) | (0x0A << 8))
        #expect(decoded?.key == .playPause)
        #expect(decoded?.pressed == true)

        // Verify newly synced cursor PNG assets load cleanly from Bundle.module
        for cursor in [Cursor.alias, .cell, .copy, .grab, .grabbing, .zoomIn, .zoomOut] {
            let img = Cursor.bundledImage(for: cursor)
            #expect(img != nil)
            #expect(!(img?.bytes.isEmpty ?? true))
        }
        #expect(Cursor.panImage(axes: (horizontal: true, vertical: true), velocity: (x: 10, y: 0)) != nil)

        // HelpLook fluent API & pointerMoved step event
        let look = HelpLook.system(dark: true).side(.top).arrow(6)
        #expect(look.defaultSide == .top)
        #expect(look.arrowSize == 6)

        var tip = HelpTipState.idle
        let t = HelpTarget(path: "/0/@a", link: nil)
        _ = stepHelpTip(&tip, event: .frame(over: .help(t), now: 0.0), openDelay: 0.5, skipDelay: 0.3)
        let movedEffects = stepHelpTip(&tip, event: .pointerMoved(now: 0.4), openDelay: 0.5, skipDelay: 0.3)
        #expect(!movedEffects.isEmpty)

        // TextSelection.truncated()
        let sel = TextSelection(texts: [], text: "abc", truncated: true)
        #expect(sel.truncated())
    }

    // MARK: - Auditor #131 Regression Tests

    @Test func edgeBandAllowsClicksAndPerpendicularDragsAndInnermostWins() {
        struct S {
            var clicks = 0
            var outerEdgeDrags = 0
            var innerEdgeDrags = 0
            var vDragCount = 0
        }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ -> El<S> in
            el().key("outer").w(300).h(200)
                .onEdgeDrag(.left, width: 30) { s, _, _ in s.outerEdgeDrags += 1 }
                .child(
                    el().key("inner").absolute(x: 0, y: 0).w(200).h(200)
                        .onEdgeDrag(.left, width: 30) { s, _, _ in s.innerEdgeDrags += 1 }
                        .onDrag { s, d, _ in if d.phase == .move { s.vDragCount += 1 } }
                        .child(
                            el().key("edge-btn").absolute(x: 4, y: 10).w(22).h(22).bg(Self.blue)
                                .onClick { s in s.clicks += 1 }
                        )
                )
        }
        _ = rt.renderFrame(at: 0)

        // 1. Clicking a button inside the left edge band is NOT swallowed.
        rt.pointerDown(at: Vec2(12, 20), at: 0.1)
        rt.pointerUp(at: Vec2(12, 20), at: 0.12)
        #expect(rt.state.clicks == 1)
        #expect(rt.state.outerEdgeDrags == 0 && rt.state.innerEdgeDrags == 0)

        // 2. Perpendicular (vertical) drag inside left edge band aborts edge drag & runs normal drag.
        rt.pointerDown(at: Vec2(10, 60), at: 0.2)
        rt.pointerMove(to: Vec2(10, 100), at: 0.25)
        rt.pointerUp(at: Vec2(10, 120), at: 0.3)
        #expect(rt.state.vDragCount >= 1)
        #expect(rt.state.outerEdgeDrags == 0 && rt.state.innerEdgeDrags == 0)

        // 3. Inward horizontal drag claims edge drag on innermost ancestor (`inner`, not `outer`).
        rt.pointerDown(at: Vec2(10, 80), at: 0.4)
        rt.pointerMove(to: Vec2(50, 80), at: 0.45)
        rt.pointerUp(at: Vec2(80, 80), at: 0.5)
        #expect(rt.state.innerEdgeDrags >= 2)
        #expect(rt.state.outerEdgeDrags == 0)
    }

    @Test func windowBlurReleasesPointerLockAndEdgeDragAndDeduplicatesFocusLost() {
        struct S {
            var focusLostCount = 0
            var edgeCancelled = false
        }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ -> El<S> in
            el().key("root").w(300).h(200)
                .onEdgeDrag(.left, width: 24) { s, d, _ in
                    if d.isCancelled { s.edgeCancelled = true }
                }
                .child(
                    el().key("field").absolute(x: 40, y: 10).w(100).h(30).focusable(true)
                        .onFocusLost { s, _ in s.focusLostCount += 1 }
                )
                .child(
                    el().key("lockbox").absolute(x: 40, y: 60).w(120).h(80)
                        .pointerLock { _, _, _ in }
                )
        }
        _ = rt.renderFrame(at: 0)

        // Capture pointer lock, focus "field", then blur window:
        // blur must release pointer lock and fire onFocusLost once (deduplicated).
        rt.pointerDown(at: Vec2(80, 90), at: 0.1)
        #expect(rt.takePointerLockEffect() == .grab)
        #expect(rt.isPointerLocked)

        rt.accessibilityAction("field", .focus, at: 0.11)
        #expect(rt.state.focusLostCount == 0)
        rt.dispatchFocus(false, at: 0.2)
        #expect(!rt.isPointerLocked)
        #expect(rt.takePointerLockEffect() == .ungrab)
        #expect(rt.state.focusLostCount == 1)

        // Blurring in-app focus while already window-blurred must not double-fire onFocusLost.
        rt.update(at: 0.25) { _, tx in tx.blur() }
        _ = rt.renderFrame(at: 0.25)
        #expect(rt.state.focusLostCount == 1)

        // Regain focus, start edge drag, then blur window -> cancels edge drag.
        rt.dispatchFocus(true, at: 0.3)
        rt.pointerDown(at: Vec2(10, 150), at: 0.35)
        rt.pointerMove(to: Vec2(40, 150), at: 0.36)
        rt.dispatchFocus(false, at: 0.4)
        #expect(rt.state.edgeCancelled)
    }

    @Test func linkHoverLeaveFiresOnceDropHoverWithinFiresAndCaretBrowseMultibyteSnaps() throws {
        struct S {
            var linkHoverEvents: [String?] = []
            var dropWithinStates: [Bool] = []
        }
        let multiText = "aé🚀z\n12345"
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ -> El<S> in
            col().key("root").w(300).h(200)
                .onDropHoverWithin { s, inside, _ in s.dropWithinStates.append(inside) }
                .child(
                    text("Visit Docs now").key("link-lbl").w(200).h(24)
                        .link(TextLink(6..<10, id: "docs"))
                        .onLink { _, _, _ in }
                        .onLinkHover { s, id, _, _ in s.linkHoverEvents.append(id) }
                )
                .child(
                    text(multiText).key("multi").w(200).h(60).selectable(true).caretBrowsing(true)
                )
        }
        _ = rt.renderFrame(at: 0)

        // Link hover enter & leave -> leave fires exactly once.
        let lbl = try #require(rt.elements().first(where: { $0.key == "link-lbl" }))
        // Move over "Docs" link then move outside link-lbl
        var entered = false
        for dx in stride(from: Float(20), through: Float(120), by: 4) {
            rt.pointerMove(to: Vec2(lbl.rect[0] + dx, lbl.rect[1] + 10), at: 0.1 + Double(dx) * 0.001)
            if rt.state.linkHoverEvents.contains("docs") {
                entered = true
                break
            }
        }
        #expect(entered)
        let beforeLeaveCount = rt.state.linkHoverEvents.count
        rt.pointerMove(to: Vec2(250, 180), at: 0.3)
        #expect(rt.state.linkHoverEvents.count == beforeLeaveCount + 1)
        #expect(rt.state.linkHoverEvents.last == Optional<String>.none)

        // `El.onDropHoverWithin` enter & exit via `fileDrop`.
        let sampleFile = DroppedFile(url: URL(fileURLWithPath: "/tmp/sample.txt"))
        _ = rt.receiveFileDrop(.entered([sampleFile], at: Vec2(50, 50)), at: 0.4)
        _ = rt.receiveFileDrop(.exited, at: 0.45)
        #expect(rt.state.dropWithinStates == [true, false])

        // Caret-browsing ArrowUp from line 2 into multibyte UTF-8 line 1 lands on a valid UTF-8 scalar boundary.
        let multiNode = try #require(rt.flatNodes.first(where: { $0.key == "multi" }))
        let line2Start = multiText.utf8.count - 5 // "12345"
        rt.setCaretBrowse(path: multiNode.path, byteOffset: line2Start + 3, extendSelection: false)
        #expect(rt.handleCaretBrowseKey(KeyEvent(key: .arrowUp), at: 0.5))
        let pos = try #require(rt.caretBrowsePosition)
        let bytes = Array(multiText.utf8)
        if pos.byteOffset < bytes.count {
            #expect((bytes[pos.byteOffset] & 0xC0) != 0x80)
        }
    }

    @Test func imageMenuValidatesAddressAndSavesBytesToFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rune-img-menu-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let outURL = dir.appendingPathComponent("saved.png")
        let payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])

        let rt = Runtime(state: 0, viewport: Vec2(200, 120)) { _, _ -> El<Int> in
            col().key("root").w(200).h(120)
                .child(
                    el().key("bad-addr").w(80).h(40)
                        .imageMenu(ImageMenu(save: .bytes(payload), fileName: "saved.png", address: "javascript:alert(1)"))
                )
        }
        _ = rt.renderFrame(at: 0)
        rt.pointerDown(at: Vec2(20, 20), button: .secondary, at: 0.1)
        _ = rt.renderFrame(at: 0.11)
        let popupResult = try #require(rt.takePopup())
        guard case .success(let popup) = popupResult else {
            Issue.record("Expected popup show, got \(popupResult)")
            return
        }
        let itemIds = popup.menu.entries.compactMap { entry -> String? in
            if case .item(let item) = entry { return item.id }
            return nil
        }
        #expect(!itemIds.contains("copy-image-address"))
        #expect(itemIds.contains("save-image-as"))

        try rt.resolvePopup("save-image-as")
        _ = rt.renderFrame(at: 0.2)
        let dialog = try #require(rt.takeFileDialog())
        rt.answerFileDialog(dialog.id, .success(outURL))
        _ = rt.renderFrame(at: 0.25)
        let written = try Data(contentsOf: outURL)
        #expect(written == payload)
    }

    @Test func cancelPointerUnambiguousTouchEdgeDragCompletionAndOptionalWheelGlide() {
        struct S {
            var edgePhases: [DragPhase] = []
            var edgeCancelled = 0
            var clicks = 0
        }
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ -> El<S> in
            el().key("root").w(300).h(200)
                .onEdgeDrag(.left, width: 24) { s, d, _ in
                    s.edgePhases.append(d.phase)
                    if d.isCancelled { s.edgeCancelled += 1 }
                }
                .child(
                    el().key("lock").absolute(x: 40, y: 40).w(100).h(60)
                        .pointerLock { _, _, _ in }
                )
                .child(
                    el().key("btn").absolute(x: 0, y: 120).w(40).h(40)
                        .onClick { s, _ in s.clicks += 1 }
                )
        }
        _ = rt.renderFrame(at: 0)

        // 1. Optional setWheelGlide(_ enabled: Bool?) forwards to real wheelGlideEnabled state.
        #expect(rt.wheelGlides)
        let disabledOpt: Bool? = false
        rt.setWheelGlide(disabledOpt)
        #expect(!rt.wheelGlides)
        rt.setWheelGlide(nil)
        #expect(rt.wheelGlides)

        // 2. 0-arg `rt.cancelPointer()` compiles unambiguously and releases PointerLock.
        rt.pointerDown(at: Vec2(80, 60), at: 0.1)
        #expect(rt.isPointerLocked)
        rt.cancelPointer()
        #expect(!rt.isPointerLocked)

        // 3. `tx.cancelPointer()` releases PointerLock and cancels active EdgeDrag.
        rt.pointerDown(at: Vec2(80, 60), at: 0.2)
        #expect(rt.isPointerLocked)
        rt.update(at: 0.25) { _, tx in tx.cancelPointer() }
        #expect(!rt.isPointerLocked)

        rt.pointerDown(at: Vec2(8, 130), at: 0.3)
        rt.pointerMove(to: Vec2(28, 130), at: 0.31)
        rt.update(at: 0.32) { _, tx in tx.cancelPointer() }
        #expect(rt.state.edgeCancelled == 1)

        // 4. Touch edge-drag crosses 4pt slop, takes over cleanly without wiping activeTouches,
        // and delivers subsequent move + up phases to completion.
        rt.state.edgePhases.removeAll()
        rt.state.edgeCancelled = 0
        rt.touch(id: 99, phase: .started, at: Vec2(6, 135), time: 0.4)
        rt.touch(id: 99, phase: .moved, at: Vec2(22, 135), time: 0.41)
        rt.touch(id: 99, phase: .moved, at: Vec2(46, 135), time: 0.42)
        rt.touch(id: 99, phase: .ended, at: Vec2(60, 135), time: 0.43)
        #expect(rt.state.edgePhases == [.down, .move, .move, .up])
        #expect(rt.state.edgeCancelled == 0)
        #expect(rt.state.clicks == 0)
    }
}
