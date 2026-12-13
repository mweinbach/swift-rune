import RuneMotion
import RuneRef
import Testing
@testable import Rune

@Suite("Typed payload previews")
struct AppDragPreviewTests {
    private final class Observations {
        var builds = 0
        var views = 0
        var sawPointer: Vec2?
        var stateOnly = false
    }

    private struct Row {
        var watch = Observations()
        var count = 0
        var chip = false
        var hidden = false
        var alpha: Float? = 0.95
        var started = false
        var drops: [Int] = []
        var ends: [PayloadDragOutcome] = []
        var txPointer: Vec2?
        var hovered = false
    }

    private func custom(_ row: Row, scale: Float = 1) -> Runtime<Row> {
        let rt = Runtime(state: row, viewport: Vec2(560, 360), pixelScale: scale) { state, cx in
            state.watch.views += 1
            if state.watch.stateOnly {
                _ = cx.isAppDragging()
            }
            var page: El<Row> = el().key("page").sizeFull()
            if !state.hidden {
                var source: El<Row> = el().key("row").absolute(x: 20, y: 40).size(240, 36)
                    .bg(.black).opacity(state.started ? 0.5 : 1)
                    .dragPayload(42).dragThreshold(5).dragGhostOffset(6, -4)
                    .dragPreview { value in
                        value.watch.builds += 1
                        let ghost: El<Row> = el().key("preview").bg(Color(r: 0.2, g: 0.6, b: 0.9))
                            .onClick { (state: inout Row) in state.drops.append(-1) }
                            .child(text("Selected \(value.count)"))
                        return value.chip ? ghost.size(80 + 10 * Float(value.count), 28)
                            : ghost.wFull().hFull()
                    }
                    .onPayloadDragStart { value, _, tx in
                        value.started = tx.isAppDragging()
                        value.txPointer = tx.activeAppDrag()?.pointer()
                        value.count = 3
                    }
                    .onPayloadDragEnd { value, outcome, _ in
                        value.started = false
                        value.ends.append(outcome)
                    }
                if let opacity = state.alpha { source = source.dragPreviewOpacity(opacity) }
                page = page.child(source)
            }
            let target: El<Row> = el().key("target").absolute(x: 320, y: 120).size(160, 120)
                .onPayloadHover { value, hover, tx in
                    value.txPointer = tx.activeAppDrag()?.pointer()
                    value.hovered = hover.over()
                    if hover.entered() { value.count = 5 }
                }
                .onPayloadDropAs(Int.self) { value, id, _, _ in value.drops.append(id) }
            return el().sizeFull().children([page, target])
        }
        return rt
    }

    @Test func metadataAndMotionFollowTheOriginalGrabWithoutInterceptingDropHits() throws {
        let rt = custom(Row())
        let baseline = rt.renderFrame(at: 0)
        #expect(rt.appDragPreviewRect() == nil)
        rt.pointerDown(at: Vec2(80, 55), at: 0.01)
        _ = rt.observePointer(at: Vec2(82, 55), at: 0.02)
        #expect(!rt.isAppDragging())
        #expect(rt.observePointer(at: Vec2(140, 110), at: 0.03))
        let first = rt.renderFrame(at: 0.04)
        let info = try #require(rt.activeAppDrag())
        #expect(info.grabOffset() == Vec2(60, 15))
        #expect(info.sourceSize() == Vec2(240, 36))
        #expect(info.pointer() == Vec2(140, 110))
        #expect(info.previewOpacity() == 0.95)
        #expect(!info.canDragOut())
        #expect(rt.appDragPreviewRect() == [86, 91, 240, 36])
        #expect(rt.state.started)
        #expect(rt.state.txPointer == Vec2(140, 110))
        #expect(rt.state.watch.builds == 1)
        #expect(first.instances.count > baseline.instances.count)
        #expect(first.instances.contains { $0.primitiveKind == .layer && abs($0.fill.w - 0.95) < 0.001 })
        #expect(first.instances.contains { $0.primitiveKind == .rect && $0.rect == SIMD4(86, 91, 240, 36) })
        #expect(rt.element(byKey: "preview") == nil)
        #expect(rt.drawnAbove("page").contains { $0.rect == [86, 91, 240, 36] && $0.alpha == 0.95 })
        let commits = rt.viewCommitCount
        #expect(rt.observePointer(at: Vec2(210, 175), at: 0.05))
        let second = rt.renderFrame(at: 0.06)
        #expect(rt.viewCommitCount == commits)
        #expect(rt.state.watch.builds == 1)
        #expect(rt.appDragPreviewRect() == [156, 156, 240, 36])
        #expect(second.instances.contains { $0.primitiveKind == .rect && $0.rect == SIMD4(156, 156, 240, 36) })
        rt.pointerMove(to: Vec2(360, 160), at: 0.07)
        _ = rt.renderFrame(at: 0.08)
        #expect(rt.appDragHovered() == "target")
        #expect(rt.state.txPointer == Vec2(360, 160))
        rt.pointerUp(at: Vec2(360, 160), at: 0.09)
        _ = rt.renderFrame(at: 0.10)
        #expect(rt.state.drops == [42])
        #expect(rt.state.ends == [.dropped])
        #expect(rt.appDragPreviewRect() == nil)
        #expect(rt.drawnAbove("page").isEmpty)
    }

    @Test func smallChipClampsGrabAndReadsCommittedSourceStateAfterStartAndHover() throws {
        var state = Row()
        state.chip = true
        let rt = custom(state)
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(240, 72), at: 0.01)
        rt.pointerMove(to: Vec2(280, 105), at: 0.02)
        let first = rt.frame(at: 0.03)
        try first.validate()
        #expect(rt.appDragPreviewRect() == [176, 73, 110, 28])
        rt.pointerMove(to: Vec2(340, 146), at: 0.04)
        let second = rt.frame(at: 0.05)
        try second.validate()
        #expect(rt.appDragPreviewRect() == [216, 114, 130, 28])
        #expect(rt.state.watch.builds == 2)
        rt.update(at: 0.06) { row, _ in row.hidden = true }
        _ = rt.frame(at: 0.07)
        #expect(rt.find("row") == nil)
        #expect(rt.appDragPreviewRect() == [216, 114, 130, 28])
        rt.cancelPointer(at: 0.08)
    }

    @Test func labelPillUsesOffsetAndZeroOpacityKeepsMetadata() throws {
        let preview = AppDragPreview().opacity(-0.2).opacity(.nan)
        #expect(preview.previewOpacity() == 0)
        #expect(preview.opacity(1.2).previewOpacity() == 1)
        let rt = Runtime(state: false, viewport: Vec2(420, 240), pixelScale: 1) { suppressed, _ in
            let row: El<Bool> = el().size(140, 50).dragPayload("card").dragPreviewLabel("Item").dragGhostOffset(4, 6)
            return el().sizeFull().child(suppressed ? row.dragPreviewOpacity(0) : row)
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(20, 25), at: 0.01)
        rt.pointerMove(to: Vec2(130, 82), at: 0.02)
        let scene = rt.frame(at: 0.03)
        try scene.validate()
        let box = try #require(rt.appDragPreviewRect())
        #expect(box[0] == 134 && box[1] == 88)
        #expect(box[2] > 32 && box[2] < 100 && box[3] >= 28)
        #expect(scene.primitives.contains { $0.kind == .glyph })
        #expect(scene.primitives.contains { $0.kind == .layerBegin && $0.params.x == 0.95 })
        rt.pointerUp(at: Vec2(130, 82), at: 0.04)
        rt.update(at: 0.05) { value, _ in value = true }
        _ = rt.frame(at: 0.06)
        rt.pointerDown(at: Vec2(20, 25), at: 0.07)
        rt.pointerMove(to: Vec2(130, 82), at: 0.08)
        let suppressed = rt.frame(at: 0.09)
        #expect(rt.activeAppDrag()?.previewOpacity() == 0)
        #expect(rt.appDragPreviewRect() == nil)
        #expect(!suppressed.primitives.contains { $0.kind == .glyph })
        rt.cancelPointer(at: 0.10)
    }

    @Test func sourceSnapshotSurvivesDimmingAndUnmountWithoutRepublishingNativeMaterials() throws {
        let rt = Runtime(state: 0, viewport: Vec2(480, 280), pixelScale: 1) { status, _ in
            var window: El<Int> = el().sizeFull()
            if status < 2 {
                let source: El<Int> = el().key("row").absolute(x: 20, y: 40).size(180, 40)
                    .rounded(8).systemMaterial(.glass).bg(.white)
                    .opacity(status == 0 ? 1 : 0.2).child(text("Row"))
                    .dragPayload(9).onPayloadDragStart { value, _, _ in value = 1 }
                window = window.child(source)
            }
            return window
        }
        rt.nativeMaterials = true
        let initial = rt.renderFrame(at: 0)
        #expect(initial.materials.count == 1)
        rt.pointerDown(at: Vec2(60, 50), at: 0.01)
        rt.pointerMove(to: Vec2(140, 120), at: 0.02)
        let ghost = rt.renderFrame(at: 0.03)
        #expect(rt.appDragPreviewRect() == [100, 110, 180, 40])
        #expect(ghost.materials.count == 1)
        #expect(ghost.materials.first?.rect == initial.materials.first?.rect)
        #expect(ghost.instances.contains { $0.primitiveKind == .layer && $0.fill.w == defaultDragPreviewOpacity })
        rt.update(at: 0.04) { status, _ in status = 2 }
        rt.pointerMove(to: Vec2(240, 170), at: 0.05)
        let afterRemoval = rt.renderFrame(at: 0.06)
        #expect(rt.appDragPreviewRect() == [200, 160, 180, 40])
        // The outgoing row is still fading at its original position. The
        // moving preview must never register a second native material.
        #expect(afterRemoval.materials.count == 1)
        #expect(afterRemoval.materials.first?.rect == initial.materials.first?.rect)
        #expect(afterRemoval.instances.contains { $0.primitiveKind == .glyph && $0.rect.x >= 200 })
        let settled = rt.renderFrame(at: 2)
        #expect(rt.appDragPreviewRect() == [200, 160, 180, 40])
        #expect(settled.materials.isEmpty)
        #expect(settled.instances.contains { $0.primitiveKind == .glyph && $0.rect.x >= 200 })
        #expect(rt.paintKeepMismatches == 0)
        rt.cancelPointer(at: 2.01)
    }

    @Test func previewPixelsAndWindowPixelsShareThePublishedAtlas() throws {
        let live = Pixels()
        let preview = Pixels()
        let red: [UInt8] = [255, 0, 0, 255]
        let blue: [UInt8] = [0, 0, 255, 255]
        live.set(width: 1, height: 1, rgba: red)
        preview.set(width: 1, height: 1, rgba: blue)
        let rt = Runtime(state: (), viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            let source: El<Void> = el().size(40, 40).pixels(live)
                .dragPayload(7).dragPreviewOpacity(1)
                .dragPreview { _ in el().size(40, 40).pixels(preview) }
            return el().sizeFull().child(source)
        }
        _ = rt.renderFrame(at: 0)
        rt.pointerDown(at: Vec2(10, 10), at: 0.01)
        defer { rt.cancelPointer(at: 0.07) }
        rt.pointerMove(to: Vec2(120, 10), at: 0.02)
        let frame = rt.renderFrame(at: 0.03)
        let sprites = frame.instances.filter { $0.params.y == KIND_IMAGE }.sorted { $0.rect.x < $1.rect.x }
        #expect(sprites.map { $0.rect.x } == [0, 110])
        let atlas = frame.images
        let rgba = sprites.map { image in
            let start = 4 * (Int(image.uv.y) * atlas.width + Int(image.uv.x))
            return Array(atlas.texels[start..<(start + 4)])
        }
        #expect(rgba == [red, blue])
        let painted = try RuneRef.render(rt.frame(at: 0.04))
        #expect(painted.pixel(x: 20, y: 20) == SIMD4<UInt8>(255, 0, 0, 255))
        #expect(painted.pixel(x: 130, y: 20) == SIMD4<UInt8>(0, 0, 255, 255))
    }

    @Test(arguments: [false, true])
    func previewFreezesMaskedFieldTextAndDiscardsTheEditLens(singleLine: Bool) throws {
        struct Form {
            var pin = TextEdit("315741")
        }
        let rt = Runtime(state: Form(), viewport: Vec2(240, 100), pixelScale: 1) { _, _ in
            el().sizeFull().child(
                el().size(80, 40).dragPayload(7)
                    .dragPreview { _ in textInput(key: "pin", \Form.pin).singleLine(singleLine).secure().size(80, 40) }
            )
        }
        _ = rt.renderFrame(at: 0)
        rt.pointerDown(at: Vec2(10, 10), at: 0.01)
        defer { rt.cancelPointer(at: 0.04) }
        rt.pointerMove(to: Vec2(120, 10), at: 0.02)
        _ = rt.renderFrame(at: 0.03)
        let element = try #require(rt.appDragState.store.peek()?.prepared?.element)
        var masked = rt.state.pin
        masked.isSecure = true
        masked.multiline = !singleLine
        #expect(element.plainText == masked.displayString)
        #expect(element.plainText != rt.state.pin.displayString)
        #expect(element.handlers.editLens == nil)
        #expect(!element.focusable && element.isInert && !element.isHit)
    }

    @Test func pointerAndIdentityDependenciesAreDistinct() {
        let watch = Observations()
        let rt = Runtime(state: false, viewport: Vec2(300, 250), pixelScale: 1) { stateOnly, cx in
            watch.views += 1
            if stateOnly { watch.stateOnly = cx.isAppDragging() }
            else { watch.sawPointer = cx.activeAppDrag()?.pointer() }
            return el().sizeFull().child(el().size(80, 40).dragPayload(11))
        }
        _ = rt.frame(at: 0)
        rt.pointerDown(at: Vec2(20, 20), at: 0.01)
        rt.pointerMove(to: Vec2(60, 25), at: 0.02)
        _ = rt.frame(at: 0.03)
        #expect(watch.sawPointer == Vec2(60, 25))
        rt.pointerMove(to: Vec2(170, 120), at: 0.04)
        _ = rt.frame(at: 0.05)
        #expect(watch.sawPointer == Vec2(170, 120))
        rt.update(at: 0.06) { state, _ in state = true }
        _ = rt.frame(at: 0.07)
        let before = watch.views
        #expect(watch.stateOnly)
        rt.pointerMove(to: Vec2(180, 135), at: 0.08)
        _ = rt.frame(at: 0.09)
        #expect(watch.views == before)
        rt.pointerUp(at: Vec2(180, 135), at: 0.10)
        _ = rt.frame(at: 0.11)
        #expect(!watch.stateOnly)
    }

    @Test func crossWindowTransferUsesTheReceivingScaleAndInvalidatesAStalePreview() throws {
        let a = custom(Row(), scale: 2)
        let b = Runtime(state: 1, viewport: Vec2(460, 300), pixelScale: 1) { _, _ in el().sizeFull() }
        _ = a.renderFrame(at: 0)
        _ = b.frame(at: 0)
        a.pointerDown(at: Vec2(80, 55), at: 0.01)
        a.pointerMove(to: Vec2(140, 110), at: 0.02)
        let source = a.renderFrame(at: 0.03)
        #expect(source.instances.contains { $0.primitiveKind == .rect && $0.rect == SIMD4(172, 182, 480, 72) })
        a.pointerLeave(at: 0.04)
        _ = a.renderFrame(at: 0.05)
        #expect(a.appDragPreviewRect() == nil)
        #expect(a.activeAppDrag()?.pointer() == nil)
        b.pointerMove(to: Vec2(100, 70), at: 0.06)
        let peer = b.frame(at: 0.07)
        try peer.validate()
        #expect(b.appDragPreviewRect() == [46, 51, 240, 36])
        #expect(peer.primitives.contains { $0.kind == .glyph })
        #expect(b.element(byKey: "preview") == nil)
        #expect(a.keyDown(KeyEvent(key: .escape, mods: .none), at: 0.08))
        #expect(b.hasAppDragPending)
        _ = b.frame(at: 0.09)
        #expect(b.appDragPreviewRect() == nil)
        #expect(!b.hasAppDragPending)
    }
}
