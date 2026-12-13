// rune/src/runtime/selection/overlap_tests.rs
import Testing
import RuneRef
@testable import Rune

@MainActor
@Suite("Selection paint across line seams")
struct SelectionPaintOverlapTests {
    @Test func shiftsAndRollbacksTrackLayerAndShapeEdits() {
        var indices = SelectionRectIndices()
        for index in [2, 5, 8, 12] { indices.record(index) }
        indices.shift(from: 5, by: 1)
        #expect(indices.slots == [2, 6, 9, 13])
        indices.shift(from: 0, by: 2)
        indices.shift(from: 8, by: -2)
        indices.shift(from: 13, by: -1)
        indices.shift(from: 6, by: 3)
        #expect(indices.slots == [4, 9, 12, 15])
        indices.truncate(at: 12)
        #expect(indices.slots == [4, 9])
    }

    @Test func trimCrossesHundredsOfGlyphsButIgnoresBackgroundsAndDifferentClips() {
        var indices = SelectionRectIndices()
        let color = SIMD4<Float>(0, 0, 1, 0.5)
        func rect(_ x: Float, _ y: Float, _ h: Float) -> RenderInstance {
            RenderInstance(rect: SIMD4(x, y, 80, h), fill: color, params: SIMD4(0, KIND_RECT, 0, 1))
        }
        var out = [rect(0, 4, 14)] // same ink, ordinary background
        indices.append(rect(0, 14, 14), into: &out)
        #expect(out[1].rect == SIMD4(0, 14, 80, 14))
        out.append(contentsOf: repeatElement(RenderInstance(), count: 300))
        indices.append(rect(0, 27, 14), into: &out)
        #expect(out.last?.rect == SIMD4(0, 28, 80, 13))
        indices.append(rect(0, 1, 14), into: &out)
        #expect(out.last?.rect == SIMD4(0, 1, 80, 13))
        indices.append(rect(80, 27, 14), into: &out)
        #expect(out.last?.rect == SIMD4(80, 27, 80, 14))
        var clipped = rect(0, 27, 14)
        clipped.clip = SIMD4(10, 0, 50, 50)
        indices.append(clipped, into: &out)
        #expect(out.last?.rect == clipped.rect)
    }

    private func check(_ rects: [SIMD4<Float>], _ source: String, minimum: Int = 3) {
        #expect(rects.count >= minimum, "\(source) produced \(rects.count) selection fills")
        for (i, a) in rects.enumerated() {
            for b in rects.dropFirst(i + 1) {
                let w = min(a.x + a.z, b.x + b.z) - max(a.x, b.x)
                let h = min(a.y + a.w, b.y + b.w) - max(a.y, b.y)
                #expect(w <= 0.001 || h <= 0.001, "Overlapping selection fills \(a), \(b)")
            }
        }
    }

    private static let prose = "Selected text highlighting must never overlap vertically between "
        + "consecutive wrapped lines or create bright double-blended seams across fractional DPI scales "
        + "when rendering wrapped paragraphs and editable multiline fields."
    private nonisolated static let blue = Color(r: 0, g: 0.45, b: 1, a: 0.35)

    private func checkScene<State>(
        _ rt: Runtime<State>, role: String = "selection", minimum: Int, long: Bool = false
    ) throws {
        let ref = rt.frame(at: 0.02)
        let frame = rt.renderFrame(at: 0.03)
        if long { #expect(frame.instances.count > 300) }
        let fills = frame.instances.filter {
            $0.params.y == KIND_RECT && $0.params.x == 0 && $0.fill.w > 0.05
                && $0.fill.w < 0.95 && $0.fill.z > $0.fill.x
        }
        check(fills.map(\.rect), "native", minimum: minimum)
        let reference = ref.primitives.filter {
            $0.kind == .roundedRect && $0.fill.w > 0.05 && $0.fill.w < 0.95 && $0.fill.z > $0.fill.x
        }
        check(reference.map(\.rect), "reference", minimum: minimum)
        let snapshot = rt.frameSnapshot(at: 0.04).snapshot
        check(snapshot.commands.compactMap {
            if case .fill(let command) = $0, command.role == role { return command.shape.rect }
            return nil
        }, "snapshot", minimum: minimum)

        // A complete CPU frame over black may not contain a brighter seam
        // than the same selection paint applied once in the interior of a tile.
        var sample = try #require(fills.first)
        sample.rect = SIMD4(0, 0, 16, 16)
        sample.radii = .zero
        sample.clip = NO_CLIP
        sample.fade = .zero
        let swatch = CpuBootScene(instances: [sample], size: (16, 16), srgbBlend: frame.srgbBlend)
        var tile = CpuBootTarget(width: 16, height: 16)
        _ = try CpuBoot.paint(swatch, into: &tile, threads: 1)
        let center = (8 * 16 + 8) * 4
        let single = Int(tile.pixels[center..<(center + 3)].max() ?? 0)
        #expect(single > 20)
        var target = CpuBootTarget(width: frame.width, height: frame.height)
        _ = try CpuBoot.paint(CpuBootScene(frame: frame), into: &target, threads: 1)
        let maxSeen = target.pixels.withUnsafeBufferPointer { bytes in
            var peak: UInt8 = 0
            for i in stride(from: 0, to: bytes.count, by: 4) {
                peak = max(peak, bytes[i], bytes[i + 1], bytes[i + 2])
            }
            return Int(peak)
        }
        #expect(abs(single - maxSeen) <= 2)
    }

    @Test(arguments: [false, true])
    func wrappedAndMarkedParagraphsHaveNoBrightSeams(mark: Bool) throws {
        let textValue = mark
            ? "First marked paragraph wraps onto a second line cleanly.\nSecond marked paragraph also wraps onto another line here."
            : Self.prose
        let size = mark ? Vec2(280, 260) : Vec2(320, 320)
        let steps: [(Float, Float)] = mark ? [(23, 1)] : [(23, 1), (22.4, 1), (23, 1.1)]
        for (height, zoom) in steps {
            let rt = Runtime(state: [SelectionMark](), viewport: size, pixelScale: 1.5) { marks, cx in
                cx.markTexts(marks)
                // Text labels default to no wrapping. This fixture needs
                // real soft lines in addition to explicit paragraph breaks.
                var label: El<[SelectionMark]> = text(textValue).key("prose")
                    .font(TextStyle(size: 14.5, weight: 400, lineHeight: height))
                    .w(mark ? 180 : 210).wrap(.wrap).color(.black)
                    .selectable().selectionColor(Self.blue)
                if zoom != 1 { label = label.scale(zoom) }
                return col().sizeFull().fill(.black).p(mark ? 12 : 20).child(label)
            }
            _ = rt.frame(at: 0)
            rt.dispatchFocus(true, at: 0.01)
            let path = rt.element(byKey: "prose")?.path
            let key = try #require(path)
            rt.update { marks, tx in
                if mark { marks = [SelectionMark(path: key, range: 0..<textValue.utf8.count, text: textValue)] }
                else { tx.selectAllText("prose") }
            }
            try checkScene(rt, role: mark ? "highlight" : "selection", minimum: mark ? 4 : 5)
        }
    }

    @Test func longGroupStillClampsTheSecondLabelAcrossHundredsOfGlyphs() throws {
        let paragraph = "This first selectable paragraph contains well over three hundred visible characters "
            + "so its emitted glyph instances far exceed any fixed 256-instance tail scan window "
            + "before the next stacked selectable text element in the same selection group begins "
            + "painting directly beneath it with zero gap and fractional DPI scaling enabled across "
            + "every single wrapped line of prose in this long container."
        let rt = Runtime(state: (), viewport: Vec2(320, 500), pixelScale: 1.5) { _, _ in
            func paragraphLabel(_ value: String, key: String) -> El<Void> {
                text(value).key(key).font(TextStyle(size: 14.5, weight: 400, lineHeight: 23))
                    .w(260).wrap(.wrap).color(.black).selectable().selectionColor(Self.blue)
            }
            return col().key("group").sizeFull().fill(.black).p(12).gap(0).selectionGroup()
                .child(paragraphLabel(paragraph, key: "p1"))
                .child(paragraphLabel("Second text after long paragraph", key: "p2"))
        }
        _ = rt.frame(at: 0)
        rt.dispatchFocus(true, at: 0.001)
        let first = try #require(rt.element(byKey: "p1")?.rect)
        let second = try #require(rt.element(byKey: "p2")?.rect)
        let end = Vec2(second[0] + second[2] - 2, second[1] + second[3] - 6)
        rt.pointerDown(at: Vec2(first[0] + 2, first[1] + 10), at: 0.002)
        rt.pointerMove(to: end, at: 0.008)
        rt.pointerUp(at: end, at: 0.01)
        let selected = rt.selectedText()
        #expect(selected?.contains("Second text after long paragraph") == true)
        try checkScene(rt, minimum: 8, long: true)
    }

    @Test func multilineEditorHasNoBrightSeams() throws {
        struct Editor { var value: TextEdit }
        var edit = TextEdit(Self.prose)
        edit.focused = true
        edit.setSelection(anchor: 0, focus: Self.prose.utf8.count)
        let rt = Runtime(state: Editor(value: edit), viewport: Vec2(320, 320), pixelScale: 1.5) { _, _ in
            let field = textInput(key: "editor", \Editor.value).font(TextStyle(size: 14.5, weight: 400, lineHeight: 23))
                .size(220, 280).color(.black).selectionColor(Self.blue).autofocus()
            return col().sizeFull().fill(.black).p(12).child(field)
        }
        _ = rt.frame(at: 0)
        rt.dispatchFocus(true, at: 0.01)
        try checkScene(rt, minimum: 5)
    }

    @Test(arguments: [false, true])
    func wrappedSelectionsAndMarksPaintOneLayerOfInk(_ mark: Bool) throws {
        let prose = "The narrow column has several long words and an explicit line break.\nAnother sentence wraps across two more lines of text."
        let blue = Color.rgba8(0, 0, 255, 128)
        for (lineHeight, zoom): (Float, Float) in [(23, 1), (22.4, 1), (23, 1.1)] {
            let runtime = Runtime(state: [SelectionMark](), viewport: Vec2(320, 320), pixelScale: 1.5) { marks, cx in
                cx.markTexts(marks)
                let style = TextStyle(size: 14.5, lineHeight: lineHeight)
                var label: El<[SelectionMark]> = text(prose).key("prose").font(style).w(210)
                    .wrap(.wrap).selectable().selectionColor(blue)
                if zoom != 1 { label = label.scale(zoom) }
                return col().size(320, 320).p(20).child(label)
            }
            _ = runtime.frame(at: 0)
            runtime.dispatchFocus(true, at: 0.01)
            let node = try #require(runtime.element(byKey: "prose"))
            runtime.update { marks, tx in
                if mark { marks = [SelectionMark(path: node.path, range: 0..<prose.utf8.count, text: prose)] }
                else { tx.selectAllText("prose") }
            }
            var ref = runtime.frame(at: 0.02)
            let frame = runtime.renderFrame(at: 0.03)
            let ink = blue.simd4(srgb: frame.srgbBlend)
            let premul = ink * SIMD4(ink.w, ink.w, ink.w, 1)
            let selected = frame.instances.filter { $0.params.y == KIND_RECT && $0.fill == premul }
            check(selected.map(\.rect), "native")
            ref.primitives = ref.primitives.filter { $0.kind == .roundedRect && $0.fill.w > 0.49 && $0.fill.w < 0.51 }
            check(ref.primitives.map(\.rect), "reference")
            ref.clearColor = .zero
            let rgba = try RuneRef.render(ref).rgba
            let peak = stride(from: 3, to: rgba.count, by: 4).map { rgba[$0] }.max() ?? 0
            #expect(peak >= 126 && peak <= 130)
            let snapshot = runtime.frameSnapshot(at: 0.04).snapshot
            let role = mark ? "highlight" : "selection"
            check(snapshot.commands.compactMap {
                if case .fill(let fill) = $0, fill.role == role { return fill.shape.rect }
                return nil
            }, "snapshot")
        }
    }
}
