import Testing
@testable import Rune

@Suite("Reusable erased runtime handlers")
@MainActor
struct ErasedRuntimeHandlerTests {
    private struct Surface {
        var drag: [DragPhase] = []
        var dragData: [Float] = []
        var anyPresses = 0
        var visible: [Range<Int>] = []
        var atBottom: [Bool] = []
        var far: [Bool] = []
        var movements: [Vec2] = []
        var presses = 0
        var actions = 0
        var hovered: [Bool] = []
        var layout: [Float]?
    }
    private struct Wrapper { var child = Surface() }

    private static func surface<S>(_ state: inout S, _ body: (inout Surface) -> Void) {
        StateAccess.one(&state) { access in
            if access.cast(Surface.self, body) == nil {
                access.downcast(Wrapper.self) { body(&$0.child) }
            }
        }
    }

    @Test func compactHandlersAndMutableEdgeDrag() {
        let word = MemoryLayout<UnsafeRawPointer>.size
        #expect(MemoryLayout<DragHandler>.stride == word)
        #expect(MemoryLayout<TxHandler>.stride == word)
        #expect(MemoryLayout<PhysicalInputHandler>.stride == word)
        #expect(MemoryLayout<LayoutHandler>.stride == word)
        #expect(MemoryLayout<SelectionChangeHandler>.stride == word)
        #expect(MemoryLayout<VisibleRowsHandler>.stride == word)
        #expect(MemoryLayout<ScrollBoolHandler>.stride == word)
        #expect(MemoryLayout<FieldMenuBuildHandler>.stride == word)
        #expect(MemoryLayout<InputCopyHandler>.stride == word)
        #expect(MemoryLayout<InputPasteHandler>.stride == word)
        #expect(MemoryLayout<PillPressHandler>.stride == word)
        #expect(MemoryLayout<PairEventHandler<String, Int, Bool>>.stride == word)
        let left = DragHandler.fromErased { state, drag, _ in
            state.downcast(Surface.self) {
                $0.drag.append(drag.phase)
                $0.dragData.append(drag.data)
                drag.data += 7
            }
        }
        let copy = left
        #expect(left.ptrEq(copy))
        let right = DragHandler.any { _, _ in Issue.record("Unrelated right edge fired") }
        #expect(!left.ptrEq(right))
        let makeRoot = { () -> El<Surface> in
            el().key("root").size(300, 200)
                .onAnyPressHandler(.fromErased { state, _, _, _ in
                    state.downcast(Surface.self) { $0.anyPresses += 1 }
                })
                .onEdgeDragHandler(.left, width: 24, left)
                .onEdgeDragHandler(.right, width: .nan, right)
        }
        #expect(makeRoot().handlers.edgeDrags[.right]?.width == 0)
        let rt = Runtime(state: Surface(), viewport: Vec2(300, 200)) { _, _ in makeRoot() }
        rt.setSafeArea(top: 0, right: 0, bottom: 0, left: 10)
        rt.frame(at: 0)
        rt.pointerDown(at: Vec2(28, 100), at: 0.1)
        rt.pointerMove(to: Vec2(80, 100), at: 0.15)
        rt.pointerUp(at: Vec2(110, 100), at: 0.2)
        #expect(rt.state.anyPresses == 1)
        #expect(rt.state.drag == [.down, .move, .up])
        #expect(rt.state.dragData == [0, 7, 14])
    }

    @Test func oneSurfaceDispatchesThroughUnrelatedStateModels() {
        func drive<S>(_ initial: S, result: (S) -> Surface) {
            let rt = Runtime(state: initial, viewport: Vec2(200, 150)) { _, _ -> El<S> in
                let button: El<S> = el().key("button").size(80, 40).absolute(x: 12, y: 20)
                    .onPointerMoveLocalHandler(.fromErased { access, point, _ in
                        if access.cast(Surface.self, { $0.movements.append(Vec2(point.x, point.y)) }) == nil {
                            access.downcast(Wrapper.self) { $0.child.movements.append(Vec2(point.x, point.y)) }
                        }
                    })
                    .onPress(TxHandler.new { (s: inout S, _: inout Tx) in
                        Self.surface(&s) { $0.presses += 1 }
                    })
                    .chainOnPress(TxHandler.new { (s: inout S, _: inout Tx) in
                        Self.surface(&s) { $0.actions += 1 }
                    })
                    .onHoverChangeHandler(.new { (s: inout S, hovered: Bool, _: inout Tx) in
                        Self.surface(&s) { $0.hovered.append(hovered) }
                    })
                    .onScreenLayoutHandler(.new { (s: inout S, rect: [Float], tx: inout Tx) in
                        Self.surface(&s) { $0.layout = rect }
                        tx.liveOnly()
                    })
                return el().sizeFull().child(button)
            }
            rt.frame(at: 0)
            rt.pointerMove(to: Vec2(23, 37), at: 0.1)
            rt.pointerDown(at: Vec2(23, 37), at: 0.2)
            rt.pointerUp(at: Vec2(23, 37), at: 0.3)
            rt.pointerMove(to: Vec2(100, 100), at: 0.4)
            rt.frame(at: 0.5)
            let observed = result(rt.state)
            #expect(observed.movements.first == Vec2(11, 17))
            #expect(observed.presses == 1 && observed.actions == 1)
            #expect(observed.hovered == [true, false])
            #expect(observed.layout == [12, 20, 80, 40])
        }
        drive(Surface()) { $0 }
        drive(Wrapper()) { $0.child }
    }

    @Test func virtualObserversReceiveOnlyTransitions() {
        let visible = VisibleRowsHandler.fromErased { access, range in
            access.downcast(Surface.self) { $0.visible.append(range) }
            return false
        }
        let bottom = ScrollBoolHandler.new { (state: inout Surface, value: Bool) in
            state.atBottom.append(value)
            return false
        }
        let rt = Runtime(state: Surface(), viewport: Vec2(200, 80)) { _, _ in
            let list: El<Surface> = col().key("rows").wFull()
                .virtualRowsErased(count: 100, estimatedRowHeight: 20,
                    key: { _, row in "r\(row)" }) { _, _ in el().wFull().h(20) }
                .onVisibleRowsHandler(visible)
            return col().key("vp").size(200, 80).scrollY(stickBottom: false)
                .onAtBottomHandler(bottom)
                .onFarFromBottomHandler(100, .fromErased { access, value in
                    access.downcast(Surface.self) { $0.far.append(value) }
                    return false
                })
                .child(list)
        }
        rt.frame(at: 0)
        rt.frame(at: 0.01)
        #expect(rt.state.visible == [0..<4])
        #expect(rt.state.atBottom == [false] && rt.state.far == [true])
        rt.update(at: 0.02) { _, tx in tx.scrollToYF64("vp", 1920) }
        rt.frame(at: 0.03)
        rt.settleAll()
        rt.frame(at: 0.04)
        #expect(rt.state.visible.last == 96..<100)
        #expect(rt.state.atBottom == [false, true])
        #expect(rt.state.far == [true, false])
        let bottomState = rt.state
        rt.frame(at: 0.05)
        #expect(bottomState.atBottom == rt.state.atBottom && bottomState.visible == rt.state.visible)
    }

    @Test func copyAndPasteThroughReusableEditorCallbacks() {
        struct Editor {
            var edit = TextEdit("original")
            var copies: [Bool] = []
            var pastes: [String] = []
        }
        var start = Editor()
        start.edit.selectAll()
        let board = Clipboard(kind: .memory)
        let copy = InputCopyHandler.fromErased { access, cut, _ in
            access.downcast(Editor.self) { $0.copies.append(cut) }
            return ClipboardContent("custom")
        }
        let paste = InputPasteHandler.new { (s: inout Editor, content: ClipboardContent, _: inout Tx) in
            s.pastes.append(content.text)
            return content.html != nil
        }
        let rt = Runtime(state: start, viewport: Vec2(250, 80)) { _, _ in
            textInput(key: "field", \Editor.edit).sizeFull()
                .onInputCopyHandler(copy).onInputPasteHandler(paste)
        }
        rt.useClipboard(board)
        rt.setKeyPlatform(.linux)
        rt.frame(at: 0)
        rt.update(at: 0.01) { _, tx in tx.focus("field") }
        rt.frame(at: 0.02)
        #expect(rt.keyDown(KeyEvent(key: .command("c"), mods: Mods(cmd: true)), at: 0.03))
        #expect(board.readRich(sanitizeUntrustedHTML: false).content.text == "custom")
        #expect(rt.state.copies == [false] && rt.state.edit.hasSelection)
        rt.paste(ClipboardContent("rich", html: "<b>rich</b>"), at: 0.04)
        #expect(rt.state.pastes == ["rich"] && rt.state.edit.text == "original")
        rt.paste(ClipboardContent("plain"), at: 0.05)
        #expect(rt.state.pastes == ["rich", "plain"] && rt.state.edit.text == "plain")
    }

    @Test func erasedCaptureUsesCurrentStateAndReportsMissingKeys() throws {
        struct App {
            var image: Pixels?
            var missing = false
            var calls: [String] = []
        }
        let rt = Runtime(state: App(), viewport: Vec2(100, 90), pixelScale: 2) { _, _ in
            el().sizeFull().child(el().key("card").size(30, 20).bg(.white))
        }
        rt.renderFrame(at: 0)
        rt.update { _, tx in
            tx.captureSubtreeErased("card") { access, result, _ in
                access.downcast(App.self) { $0.image = try? result.get(); $0.calls.append("image") }
            }
            tx.captureSubtreeErased("missing") { access, result, _ in
                if case .failure(let error) = result {
                    access.downcast(App.self) { $0.missing = error.message.contains("no mounted element"); $0.calls.append("error") }
                }
            }
        }
        rt.renderFrame(at: 0)
        #expect(rt.state.calls.isEmpty)
        rt.renderFrame(at: 0)
        let image = try #require(rt.state.image)
        #expect(image.size.width == 60 && image.size.height == 40)
        #expect(rt.state.missing && rt.state.calls == ["image", "error"])
        rt.renderFrame(at: 0.1)
        #expect(rt.state.calls.count == 2)
    }
}
