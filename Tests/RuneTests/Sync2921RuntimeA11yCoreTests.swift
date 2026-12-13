import Foundation
import Testing
import RuneMotion
import RuneTaffy
@testable import Rune

@Suite
struct Sync2921RuntimeA11yCoreTests {

    private static let red = Color(r: 1, g: 0, b: 0, a: 1)
    private static let green = Color(r: 0, g: 1, b: 0, a: 1)
    private static let blue = Color(r: 0, g: 0, b: 1, a: 1)
    private static let yellow = Color(r: 1, g: 1, b: 0, a: 1)
    private static let gray = Color(r: 0.5, g: 0.5, b: 0.5, a: 1)

    // MARK: - Stack Picking (`elementsAt*`, `Pick`, `Picked`, `Tx` deferred reads)

    @Test func stackPickingReturnsFrontToBackWithUserDataAndInteractiveFilter() {
        struct S {
            var stackedKeys: [String] = []
            var readLayoutRect: [Float]? = nil
            var readPresentedRect: [Float]? = nil
            var readElementsCount: Int = 0
        }

        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ in
            el().key("root").w(300).h(200).data("root-tag")
                .child(
                    el().key("back").absolute(x: 20, y: 20).w(120).h(120)
                        .bg(Self.red).data("back-tag")
                        .onClick { _, _ in }
                )
                .child(
                    el().key("front").absolute(x: 40, y: 40).w(80).h(80)
                        .bg(Self.blue).data(42)
                )
        }
        _ = rt.renderFrame(at: 0)

        let stack = rt.elementsAt(60, 60)
        #expect(stack.count >= 3)
        #expect(stack[0].key == "front")
        #expect(stack[1].key == "back")
        #expect(stack[0].data(as: Int.self) == 42)
        #expect(stack[0].data(as: String.self) == "root-tag")
        #expect(stack[1].data(as: String.self) == "back-tag")
        #expect(stack[0].rect()[2] == 80)
        #expect(abs(stack[0].local()[0] - 20) < 0.5)
        #expect(abs(stack[0].local()[1] - 20) < 0.5)

        // Picked equality compares identity (path) only
        let sameIdDifferentGeom = Picked(
            path: stack[0].path,
            key: stack[0].key,
            rect: [0, 0, 1, 1],
            local: [999, 999]
        )
        #expect(sameIdDifferentGeom == stack[0])

        let interactive = rt.elementsAtWith(60, 60, pick: Pick().interactive(true))
        #expect(interactive.first?.key == "back")

        let inBack = rt.elementsAtIn("back", x: 60, y: 60)
        #expect(inBack.allSatisfy { $0.key == "back" || $0.path.contains("@back") })

        // Tx deferred reads
        rt.update(at: 0.1) { _, tx in
            tx.elementsAt(60, 60) { (s: inout S, picks: [Picked], _) in
                s.stackedKeys = picks.compactMap(\.key)
            }
            tx.readLayout("front") { (s: inout S, r: [Float]?, _) in
                s.readLayoutRect = r
            }
            tx.readPresented("front") { (s: inout S, p: (rect: [Float], opacity: Float)?, _) in
                s.readPresentedRect = p?.rect
            }
            tx.readElements { (s: inout S, els: [ElementInfo], _) in
                s.readElementsCount = els.count
            }
        }
        #expect(rt.state.stackedKeys.prefix(2) == ["front", "back"])
        #expect(rt.state.readLayoutRect?[2] == 80)
        #expect(rt.state.readPresentedRect?[2] == 80)
        #expect(rt.state.readElementsCount >= 3)
    }

    @Test func pickDropTargetsFiltersByDropHandlers() {
        struct S {}
        let rt = Runtime(state: S(), viewport: Vec2(200, 200)) { _, _ in
            el().key("root").w(200).h(200)
                .child(
                    el().key("dropzone").absolute(x: 10, y: 10).w(100).h(100)
                        .bg(Self.green)
                        .onDropFiles { _, _, _ in }
                )
                .child(
                    el().key("overlay").absolute(x: 10, y: 10).w(100).h(100)
                        .bg(Self.blue)
                )
        }
        _ = rt.renderFrame(at: 0)
        let drops = rt.elementsAtWith(50, 50, pick: Pick().dropTargets(true))
        #expect(drops.first?.key == "dropzone")
    }

    // MARK: - Anchor Boundary (`anchorRectIn`, `anchoredIn`, `Cx.anchorPlacement`)

    @Test func anchoredInClampsToBoundaryAndRecordsPlacement() {
        struct S { var placement: (side: Side, align: Align)? = nil }
        let rt = Runtime(state: S(), viewport: Vec2(400, 400)) { _, cx in
            let _ = cx.anchorPlacement("menu")
            return el().key("root").w(400).h(400)
                .child(
                    el().key("panel").absolute(x: 0, y: 0).w(180).h(120)
                        .child(
                            el().key("trigger").absolute(x: 20, y: 90).w(40).h(20).bg(Self.blue)
                        )
                )
                .child(
                    el().key("menu").w(60).h(50).bg(Self.red)
                        .anchored("trigger", side: .bottom, align: .start, gap: 4)
                        .anchoredIn("panel")
                )
        }
        _ = rt.renderFrame(at: 0)
        let info = rt.elements().first(where: { $0.key == "menu" })
        #expect(info != nil)
        // Trigger is at y=90..110 inside panel 0..120; bottom placement (114..164) overflows panel,
        // so anchoredIn flips menu above trigger inside panel!
        #expect((info?.rect[1] ?? 999) < 90)

        let direct = anchorRectIn(
            trigger: MotionRect(left: 20, top: 90, right: 60, bottom: 110),
            size: Vec2(60, 50),
            side: .bottom,
            align: .start,
            gap: 4,
            bounds: MotionRect(left: 0, top: 0, right: 180, bottom: 120)
        )
        #expect(direct.y < 90)
    }

    // MARK: - VirtualItems, `scrollKeyCenterAt`, `stopScroll`, `ScrollSource`

    @Test func virtualItemsMaterializesVisibleRangeAndScrollKeyCenterAtCentersTarget() {
        final class TestItems: VirtualItems {
            typealias State = Int
            let count = 100
            func key(at index: Int) -> String { "row-\(index)" }
            func estimatedHeight(at index: Int) -> Float { 30 }
            func build(at index: Int) -> El<Int> {
                text("Item \(index)").key("row-\(index)").w(200).h(30)
            }
        }
        let items = TestItems()
        let rt = Runtime(state: 0, viewport: Vec2(220, 150)) { _, _ in
            col().key("list").w(200).h(150).scrollY()
                .virtualOverscan(60, 20)
                .virtualItems(items)
        }
        _ = rt.renderFrame(at: 0)
        let mountedKeys = Set(rt.elements().compactMap(\.key))
        #expect(mountedKeys.contains("row-0"))
        #expect(!mountedKeys.contains("row-99"))

        rt.update(at: 0.1) { _, tx in
            tx.scrollKeyCenterAt("row-50", centerY: 75)
        }
        _ = rt.renderFrame(at: 0.1)
        let offsetY = rt.scrollOffset(forKey: "list").y
        #expect(offsetY > 1000)

        rt.stopScroll("list")
        #expect(rt.scrollSource(for: "list") == .direct)
    }

    // MARK: - `bindPath`, `onMount`, `liveRotation`, `pressOffset`, `loopTimes`, `ElementInfo`

    @Test func bindPathAndOnMountAndElementInfoFieldsWork() {
        struct S {
            var mountedCount = 0
        }
        final class BindCapture: @unchecked Sendable {
            var boundPaths: [String] = []
            var pointerMoved = false
        }
        let capture = BindCapture()
        let rot = Live<Float>(0.5)
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ in
            col().key("root").w(300).h(200).layerOpacity(0.8)
                .child(
                    el().key("box").w(100).h(40).bg(Self.blue).border(2, .white).rounded(8).p(6)
                        .clip().raise().backdropBlur(4)
                        .liveRotation(rot)
                        .pressOffset(2, 3)
                        .looping(LoopSpec.opacity(period: 0.2, low: 0.5, high: 1.0))
                        .loopTimes(2)
                        .onMount { s, _ in s.mountedCount += 1 }
                        .bindPath { path, bind in
                            capture.boundPaths.append(path)
                            bind.onPointerMoveAny { _, _ in
                                capture.pointerMoved = true
                            }
                            bind.child(el().key("bound-overlay").w(10).h(10))
                        }
                )
                .child(
                    hairline(Self.gray).key("line").w(100)
                )
                .child(
                    canvasWith { size, _ in
                        Shape().rect([0, 0, size.x, size.y], color: Self.green)
                    }.key("dyn").w(50).h(20)
                )
                .child(
                    positionedText(PositionedText(entries: [
                        PositionedText.Entry(text: "Hello", x: 4, y: 2, style: TextStyle(size: 14))
                    ])).key("postext").w(100).h(24)
                )
                .child(
                    text("Wrapped sample text").key("lbl").w(120).wrap(.wrap).truncate()
                )
        }
        _ = rt.renderFrame(at: 0)
        #expect(rt.state.mountedCount == 1)
        #expect(rt.elements().contains(where: { $0.key == "bound-overlay" }))

        // Second commit should not re-fire onMount for already-mounted node
        rt.update(at: 0.1) { _, tx in tx.commit() }
        _ = rt.renderFrame(at: 0.1)
        #expect(rt.state.mountedCount == 1)

        // Move inside box -> fires bindPath's onPointerMoveAny
        let boxInfo = rt.elements().first(where: { $0.key == "box" })
        #expect(boxInfo != nil)
        #expect(abs((boxInfo?.layerOpacity ?? 0) - 0.8) < 0.01)
        #expect(boxInfo?.backdropBlur == 4)
        #expect(boxInfo?.cornerRadii == [8, 8, 8, 8])
        #expect(boxInfo?.borderColor == .white)
        #expect(boxInfo?.inset == [8, 8, 8, 8])
        #expect(boxInfo?.clips == true)
        #expect(boxInfo?.raised == true)

        let bx = (boxInfo?.rect[0] ?? 0) + 10
        let by = (boxInfo?.rect[1] ?? 0) + 10
        // A turned element reports its bounding box. The top corner is above
        // the viewport and must not trigger a handler. Its center is inside.
        #expect(by < 0)
        rt.pointerMove(to: Vec2(bx, by), at: 0.2)
        #expect(!capture.pointerMoved)
        if let box = boxInfo?.rect {
            rt.pointerMove(to: Vec2(box[0] + box[2] / 2, box[1] + box[3] / 2), at: 0.21)
        }
        #expect(capture.pointerMoved)
        #expect(capture.boundPaths.first?.contains("@box") == true)

        // Hairline snaps to 1 device pixel (0.5pt at 2x default scale)
        let lineInfo = rt.elements().first(where: { $0.key == "line" })
        #expect((lineInfo?.rect[3] ?? 99) <= 1.01)

        // Label ElementInfo typography & flags
        let lblInfo = rt.elements().first(where: { $0.key == "lbl" })
        #expect(lblInfo?.textStyle != nil)
        // One-line truncation overrides an earlier wrap request.
        #expect(lblInfo?.wrap == false)
        #expect(lblInfo?.truncate == true)
        #expect(lblInfo?.textSize != nil)

        // textOffsetAt & textLine on label & positionedText
        let offset = rt.textOffsetAt("lbl", x: (lblInfo?.rect[0] ?? 0) + 10, y: (lblInfo?.rect[1] ?? 0) + 5)
        #expect(offset != nil)
        let tLine = rt.textLine("lbl", byteOffset: 0)
        #expect(tLine != nil)
        #expect(tLine?.start == 0)
        let posInfo = rt.elements().first(where: { $0.key == "postext" })
        let posOff = rt.textOffsetAt("postext", x: (posInfo?.rect[0] ?? 0) + 12, y: (posInfo?.rect[1] ?? 0) + 6)
        #expect(posOff != nil)
    }

    // MARK: - Responsive Grid (`autoFitColumns` / `autoFillColumns`) & `TaffyBridge.fitRoomStyle`

    @Test func autoFitFillColumnsAndFitRoomCrossMaxFix() {
        struct S {}
        let rt = Runtime(state: S(), viewport: Vec2(300, 200)) { _, _ in
            el().key("grid").w(300).autoFitColumns(90).gap(10)
                .child(el().key("c1").h(30).bg(Self.red))
                .child(el().key("c2").h(30).bg(Self.green))
                .child(el().key("c3").h(30).bg(Self.blue))
                .child(el().key("c4").h(30).bg(Self.yellow))
        }
        _ = rt.renderFrame(at: 0)
        let c1 = rt.elements().first(where: { $0.key == "c1" })
        let c3 = rt.elements().first(where: { $0.key == "c3" })
        let c4 = rt.elements().first(where: { $0.key == "c4" })
        #expect(c1 != nil && c3 != nil && c4 != nil)
        // 300px wide with min 90px + 10px gap fits 3 columns on row 1, c4 wraps to row 2
        #expect(abs((c1?.rect[1] ?? 0) - (c3?.rect[1] ?? -1)) < 1.0)
        #expect((c4?.rect[1] ?? 0) > (c1?.rect[1] ?? 0) + 20)

        // Upstream dec2e9f08: fitRoomStyle leaves cross size `.auto` instead of clamping to cross maxSize
        var raw = TaffyStyle()
        raw.maxSize = RuneTaffy.Size(width: .length(400), height: .length(500))
        let rowRoom = TaffyBridge.fitRoomStyle(raw: raw, parentRow: true)
        #expect(rowRoom.size.width == .length(400))
        #expect(rowRoom.size.height == .auto)
        let colRoom = TaffyBridge.fitRoomStyle(raw: raw, parentRow: false)
        #expect(colRoom.size.width == .auto)
        #expect(colRoom.size.height == .length(500))
    }

    // MARK: - Window Request Drains (`Runtime.take*`), `RestHooks`, `LayoutSeed`

    @Test func windowRequestDrainsAndRestAndLayoutSeed() {
        struct S {
            var openedUrlOk: Bool? = nil
            var openedFileCount: Int = 0
        }
        let rt = Runtime(state: S(), viewport: Vec2(320, 240)) { _, cx in
            _ = cx.layout("card")
            return el().key("card").w(160).h(80).bg(Self.blue)
        }
        rt.trimHeapAtRest = true
        rt.trimCHeapAtRest = true
        rt.settleReady = true
        #expect(rt.trimHeapAtRest)
        #expect(rt.trimCHeapAtRest)
        #expect(rt.settleReady)

        rt.setSafeArea(top: 44, right: 0, bottom: 34, left: 0)
        #expect(rt.safeArea == [44, 0, 34, 0])

        rt.setEmojiFamily("Apple Color Emoji")
        rt.setWheelLine(48)
        rt.setWheelGlide(true)
        rt.setMediaKeys(true)
        #expect(rt.mediaKeysEnabled)

        _ = rt.renderFrame(at: 0)
        let seed = rt.layoutSeed()
        #expect(seed != nil)
        #expect(seed?.rects["card"] != nil)
        #expect(rt.firstLayoutSeed != nil)
        #expect(rt.firstLayoutSeed?.rects["card"] != nil)

        // Offering a seed before commit 1 populates firstLayoutSeed on commit 1.
        let rtSeeded = Runtime(state: S(), viewport: Vec2(300, 200)) { _, cx in
            _ = cx.layout("card")
            return el().key("root").w(300).h(200)
                .child(el().key("card").w(120).h(60).bg(Self.blue))
        }
        if let seed {
            rtSeeded.offerLayoutSeed(seed)
        }
        _ = rtSeeded.renderFrame(at: 0)
        #expect(rtSeeded.firstLayoutSeed != nil)
        #expect(rtSeeded.firstLayoutSeed?.rects["card"] != nil)

        rt.update(at: 0.1) { _, tx in
            tx.haptic(.selection)
            tx.haptic(.impact(.medium))
            _ = tx.openPath("/tmp/a.txt")
            _ = tx.revealPath("/tmp/b.txt")
            tx.dragResizeWindow(.southEast)
            tx.setWindowSizeLimits(min: (200, 150), max: (800, 600))
            tx.setWindowAspectRatio((16, 9))
            tx.setColorScheme(.dark)
            tx.setWindowBackdrop(.mica)
            tx.setResizeAnchor(.center)
            tx.setFullScreen(true)
            tx.setDocumentEdited(true)
            tx.setRepresentedFile(URL(fileURLWithPath: "/tmp/doc.md"))
            tx.holdFrame(maxSeconds: 0.25)
            tx.requestUrgentFrame()
            _ = try? tx.openUrlThen("https://example.com") { (s: inout S, res: Result<Void, OpenUrlError>, _) in
                if case .success = res { s.openedUrlOk = true } else { s.openedUrlOk = false }
            }
            tx.openFiles(FileDialogOptions(allowsMultipleSelection: true)) { (s: inout S, res: FileDialogFilesResult, _) in
                if case .success(let paths) = res { s.openedFileCount = paths?.count ?? 0 }
            }
        }

        #expect(rt.takeHaptics() == [.selection, .impact(.medium)])
        #expect(rt.takeHaptics().isEmpty)
        let paths = rt.takePathRequests()
        #expect(paths.count == 2)
        #expect(paths[0] == PathRequest(path: "/tmp/a.txt", action: .open))
        #expect(paths[1] == PathRequest(path: "/tmp/b.txt", action: .reveal))
        #expect(rt.takeResizeAction() == .southEast)
        #expect(rt.takeResizeAction() == nil)
        let limits = rt.takeWindowSizeLimits()
        #expect(limits?.min?.0 == 200 && limits?.min?.1 == 150)
        #expect(limits?.max?.0 == 800 && limits?.max?.1 == 600)
        let aspect = rt.takeWindowAspectRatio()
        #expect(aspect != nil)
        #expect(rt.takeColorScheme() == .dark)
        #expect(rt.takeWindowBackdrop() == .mica)
        #expect(rt.takeResizeAnchor() == .center)
        #expect(rt.takeSetFullScreen() == true)
        #expect(rt.takeDocumentEdited() == true)
        let rep = rt.takeRepresentedFile()
        #expect(rep??.path == "/tmp/doc.md")
        #expect(rt.takeHoldFrame() != nil)
        #expect(rt.takeUrgentFrame() == true)

        // `takeOpenUrlThen` drains queue on first call without eagerly double-opening in `urlOpener`.
        #expect(rt.takeUrlRequests().isEmpty)
        let pendingUrls = rt.takeOpenUrlThen()
        #expect(pendingUrls.count == 1)
        #expect(rt.takeOpenUrlThen().isEmpty)
        rt.resolveOpenUrlThen(pendingUrls[0].id, result: .success(()), at: 0.2)
        #expect(rt.state.openedUrlOk == true)

        // `takeOpenFiles` drains queue on first call while keeping in-flight callback resolvable.
        let pendingFiles = rt.takeOpenFiles()
        #expect(pendingFiles.count == 1)
        #expect(rt.takeOpenFiles().isEmpty)
        rt.resolveOpenFiles(pendingFiles[0].id, result: .success(["/a", "/b"]), at: 0.2)
        #expect(rt.state.openedFileCount == 2)

        nonisolated(unsafe) var restHookFired = false
        let hookID = RuntimeRestHooks.register { restHookFired = true }
        defer { RuntimeRestHooks.unregister(hookID) }
        rt.rest(at: 1.0)
        #expect(restHookFired)
    }
}
