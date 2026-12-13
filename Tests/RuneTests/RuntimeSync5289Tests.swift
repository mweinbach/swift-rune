import Foundation
import RuneMotion
import Testing
@testable import Rune

@Suite("Runtime and geometry updates through #5289")
struct RuntimeSync5289Tests {
    @Test func touchLiftReportsOnlyNewPositions() {
        func drag(end: Float, move: Float? = nil) -> [Drag] {
            let rt = Runtime(state: [Drag](), viewport: Vec2(300, 300), pixelScale: 1) { _, _ in
                el().key("pad").sizeFull().touchDragsAtOnce().onDrag { state, drag, _ in
                    state.append(drag)
                }
            }
            _ = rt.frame(at: 0)
            rt.touch(phase: .started, at: Vec2(100, 100), time: 1)
            if let move { rt.touch(phase: .moved, at: Vec2(move, 100), time: 1.016) }
            rt.touch(phase: .ended, at: Vec2(end, 100), time: 1.032)
            return rt.state
        }
        #expect(drag(end: 100).map(\.phase) == [.down, .up])
        #expect(drag(end: 140, move: 140).map(\.phase) == [.down, .move, .up])
        let lifted = drag(end: 160, move: 140)
        #expect(lifted.map(\.phase) == [.down, .move, .move, .up])
        #expect(lifted.map { $0.window.x } == [100, 140, 160, 160])
    }

    @Test func bothLobesOfZeroSignedAreaContoursSurvive() {
        let bowtie = [Vec2(0, 0), Vec2(30, 30), Vec2(30, 0), Vec2(0, 30)]
        let pinched = [Vec2(0, 0), Vec2(15, 15), Vec2(30, 0), Vec2(30, 30), Vec2(15, 15), Vec2(0, 30)]
        for rule in [FillRule.nonZero, .evenOdd] {
            for contour in [bowtie, pinched] {
                let (pts, tris) = ShapeTriangulate.triangulateCompound([contour], rule: rule)
                var area: Float = 0
                for (idx, _) in tris {
                    let a = pts[idx[0]], b = pts[idx[1]], c = pts[idx[2]]
                    area += abs((b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)) / 2
                }
                #expect(abs(area - 450) < 0.01)
                #expect(tris.reduce(0) { $0 + $1.aaMask.nonzeroBitCount } == 6)
            }
            let collapsed = [Vec2(0, 0), Vec2(10, 10), Vec2(20, 20)]
            #expect(ShapeTriangulate.triangulateCompound([collapsed], rule: rule).triangles.isEmpty)
        }
    }

    @Test func centeredRotationAndActualBounce() {
        func recording(bounce: Float, glide: Float) -> MotionGateRecording {
            let rec = MotionGateRecording(size: (400, 400), hz: 120)
            rec.frames = 90
            let index = rec.track("chevron")
            let track = rec.tracks[index]
            for k in 0..<90 {
                let t = min(max(Float(k - 15) / 40, 0), 1)
                let p = t * t * (3 - 2 * t)
                let angle = p * Float.pi / 2
                let side = 12 * (abs(cos(angle)) + abs(sin(angle)))
                let y = 106 - glide * p - bounce * sin(Float.pi * p)
                let rect: [Float] = [106 - side / 2, y - side / 2, side, side]
                track.frames.append((k, MotionGateSnap(rect: rect, vis: rect, op: 1, scale: 1, flags: MotionGateSnapFlags.ink)))
            }
            return rec
        }
        for glide: Float in [0, 30] {
            let rec = recording(bounce: 0, glide: glide)
            #expect((MotionGateExcursion.maxTrackExcursion(rec, rec.tracks[0])?.0 ?? 0) < 0.001)
            #expect(motionGateCheck(rec).isEmpty)
        }
        let bounce = recording(bounce: 6, glide: 0)
        #expect(motionGateCheck(bounce).contains { $0.kind == "excursion" && $0.detail.contains("12.0 pt") })
    }

    @Test func structuredDuplicateKeysAreScopedToTheCommitAndRuntime() {
        func app() -> Runtime<Bool> {
            Runtime(state: true, viewport: Vec2(200, 200), pixelScale: 1) { duplicate, _ in
                let children: [El<Bool>] = [el().key("row"), el(), el().key("row#dup1")]
                return col().key("cards").children(duplicate ? children + [el().key("row"), el().key("row")] : children)
            }.strictKeys(false)
        }
        let a = app(), b = app()
        a.enableKeyWarnings()
        _ = a.frame(at: 0)
        _ = b.frame(at: 0)
        let duplicates = a.takeDuplicateKeys()
        #expect(duplicates == b.duplicateKeys)
        #expect(a.duplicateKeys.isEmpty)
        #expect(duplicates.count == 2)
        #expect(duplicates.allSatisfy { $0.parentPath == "cards" && $0.key == "row" && $0.siblingCount == 5 })
        #expect(a.elements().contains { $0.key == "row#dup3" })
        a.update { value, _ in value = false }
        _ = a.frame(at: 1)
        #expect(a.keyWarnings.isEmpty)
        #expect(a.duplicateKeys.isEmpty)
        #expect(KeyDiagnostics.strictKeysEnabled(environment: ["RUNE_KEYS_STRICT": " YES "]))
        #expect(!KeyDiagnostics.strictKeysEnabled(environment: ["RUNE_STRICT_KEYS": "0", "RUNE_KEYS_STRICT": "1"]))
    }

    @Test func turningASharedFieldSecureEvictsItsFormerPlaintext() throws {
        struct State { var field = TextEdit("ordinary field", multiline: false) }
        let rt = Runtime(state: State(), viewport: Vec2(200, 80), pixelScale: 1) { _, _ in
            textInput(key: "field", \State.field).size(200, 40).autofocus()
        }
        _ = rt.frame(at: 0)
        let id = try #require(rt.flatNodes.first { $0.key == "field" }?.nodeId)
        let key = try #require(rt.nodeTextLayouts[id]?.box.shapeKey)
        #expect(rt.textSystem.cachedLayoutBox(for: key) != nil)
        rt.update { s, _ in s.field.isSecure = true }
        _ = rt.frame(at: 1)
        #expect(rt.nodeTextLayouts[id] == nil)
        #expect(rt.textSystem.cachedLayoutBox(for: key) == nil)
        #expect(rt.focusedImeSnapshot() == nil)
    }

    @Test func retainedShapesCopyOrVerifyAgainstFreshPaint() {
        let rt = Runtime(state: false, viewport: Vec2(60, 60), pixelScale: 1) { changed, _ in
            let triangle = Shape().fill([Vec2(2, 2), Vec2(32, 2), Vec2(22, 30)], color: changed ? .black : .white)
            return el().size(50, 50).shape(triangle)
        }
        let first = rt.frame(at: 0).primitives
        #expect(!first.isEmpty)
        rt.setPaintKeepStrict(true)
        for (index, copies) in [false, true, false].enumerated() {
            rt.setPaintKeepCopies(copies)
            #expect(rt.frame(at: Double(index + 1) / 60).primitives == first)
            #expect(rt.paintKeepLastKept == 1)
            #expect(rt.paintKeepMismatches == 0)
        }
        rt.update { changed, tx in changed = true; tx.instant() }
        #expect(rt.frame(at: 1).primitives != first)
        #expect(rt.paintKeepLastMisses == 1)
    }
}

extension RuntimeSync5289Tests {
    @Test func intersectionTracksThresholdsWithinNamedRootMargin() {
        let spec = IntersectionSpec().root("scroll").rootMargin([0, 0, 20, 0])
            .thresholds([1, 0.5, 0, 0.5, .nan])
        #expect(spec.thresholds == [0, 0.5, 1])
        let rt = Runtime(state: [IntersectionEntry](), viewport: Vec2(400, 200), pixelScale: 1) { _, _ in
            col().key("scroll").size(400, 200).scrollY()
                .child(col().wFull().h(300))
                .child(col().key("watched").wFull().h(100).onIntersection(spec) { log, entry, _ in
                    log.append(entry)
                })
                .child(col().wFull().h(400))
        }
        _ = rt.frame(at: 0)
        #expect(rt.state.isEmpty)
        for (i, offset) in [90, 100, 140, 200, 300, 410].enumerated() {
            let t = Double(i + 1)
            rt.update(at: t) { _, tx in tx.scrollToInstant("scroll", x: 0, y: Float(offset)) }
            _ = rt.frame(at: t + 0.01)
        }
        #expect(rt.state.map(\.intersectionRatio) == [0.1, 0.6, 1, 0])
        #expect(rt.state.first?.rootRect == [0, 0, 400, 220])
        #expect(rt.state.last?.isIntersecting == false)
    }

    @Test func emptyIntersectionAxesArePoints() {
        func intersect(_ y: Float) -> IntersectionEntry {
            VisibleGeometry.intersection(target: .fromXYWH(10, y, 50, 0),
                root: .fromXYWH(0, 0, 80, 100), clip: nil, margin: [0, 0, 0, 0], opaque: true)
        }
        #expect(intersect(100).intersectionRatio == 1)
        #expect(intersect(100).intersectionRect == [10, 100, 50, 0])
        #expect(!intersect(101).isIntersecting)
        let tiny = VisibleGeometry.intersection(target: .fromXYWH(0, 0, 1e-24, 1e-24),
            root: .fromXYWH(0, 0, 80, 100), clip: nil, margin: [0, 0, 0, 0], opaque: true)
        #expect(tiny.intersectionRatio == 1)
    }

    @Test func editedNoWrapRangesFollowConcealmentAndReplacement() {
        struct Model { var field = TextEdit("abc hello world", multiline: true) }
        let label = textInput(key: "field", \Model.field)
            .noWrapRanges([4..<9, 10..<15])
            .conceal([0..<4])
            .replaceRange(9..<10, " + ")
        let resolved = ElDisplayResolver.resolveInput(el: label, edit: Model().field)
        #expect(resolved.displayString == "hello + world")
        #expect(resolved.style.noWrapRanges == [0..<5, 8..<13])
        let hidden = ElDisplayResolver.resolveInput(el: label.secure(), edit: Model().field)
        #expect(hidden.style.noWrapRanges.isEmpty)
    }

    @Test func inlineBoxesReserveSpaceAndMountChildNodes() throws {
        let label: El<Int> = rich([TextSpan("abc ", weight: 700), TextSpan("icon"), TextSpan(" end")])
            .inline(at: 4, slot: .init(width: 24, height: 12, align: .middle), child: el().key("first"))
            .replaceRange(4..<8, "\u{2060}")
            .inline(at: 4, slot: .init(width: 16, height: 12, align: .middle), child: el().key("second"))
        let resolved = ElDisplayResolver.resolveText(el: label, rawText: nil, isSecure: false)
        #expect(resolved.authoredText == "abc icon end")
        #expect(resolved.displayedText == "abc \u{2060} end")
        #expect(resolved.spans?.map(\.text) == ["abc ", "\u{2060}", " end"])
        let rt = Runtime(state: 0, viewport: Vec2(300, 100), pixelScale: 1) { _, _ in
            col().child(label.key("label"))
        }
        _ = rt.frame(at: 0)
        let first = try #require(rt.element(byKey: "first")?.target)
        let second = try #require(rt.element(byKey: "second")?.target)
        let textBounds = try #require(rt.element(byKey: "label")?.target)
        #expect(first[0] > textBounds[0] + 1)
        #expect(first[2] == 24 && first[3] == 12)
        #expect(second[0] == first[0] + 24)
        #expect(second[2] == 16 && second[3] == 12)
        #expect(textBounds[2] >= second[0] - textBounds[0] + second[2])
        let copy = try #require(label.selectable().selectableContent)
        #expect(copy.displayed == resolved.displayedText)
        #expect(CopyJoin.copySlice(in: copy.displayed, range: 4..<7, uncopied: [], source: copy.source) == "icon")
        let excluded = try #require(label.selectable().uncopied(4..<8).selectableContent)
        #expect(excluded.uncopied == [4..<7])
        let reused = label.setContent("other")
        #expect(reused.children.isEmpty)
        #expect(reused.replacementsOverride == nil)
    }

    @Test func intrinsicGridTrackBounds() {
        #expect(TaffyBridge.mapTrack(.fitContent(100)) == .fitContent(.length(100)))
        #expect(TaffyBridge.mapTrack(.fitContent(.nan)) == .fitContent(.length(0)))
        #expect(TaffyBridge.mapTrack(.minmax(.minContent, .fitContent(40))) == .minmax(.minContent, .length(40)))
        var grid: El<Int> = el().gridColumns([.fitContent(100), .fr(1)])
        grid.setGridRows([.minContent, .maxContent])
        #expect(grid.layout.grid?.templateColumns == [.fitContent(100), .fr(1)])
        #expect(grid.layout.grid?.templateRows == [.minContent, .maxContent])
    }
}

extension RuntimeSync5289Tests {
    @Test func focusSyncRedactsAllPreviouslyMeasuredParagraphsBeforeTheNextFrame() throws {
        let original = "ordinary draft that is becoming secret\nsecond paragraph"
        let rt = Runtime(state: TextEdit(original, multiline: true), viewport: Vec2(320, 140), pixelScale: 1) { _, _ in
            textInput(key: "field", \TextEdit.self).dirByParagraph().size(300, 120)
        }
        _ = rt.frame(at: 0)
        let field = try #require(rt.flatNodes.first { $0.key == "field" })
        let layout = try #require(rt.nodeTextLayouts[field.nodeId]?.box)
        let paragraphs = try #require(layout.paragraphs)
        let st = rt.textSystem.paragraphState
        #expect(st.fields[field.nodeId.rawValue] != nil)
        #expect(rt.element(byKey: "field")?.text == original)
        // Probe a second style with the same plaintext and a separate, unrelated string.
        let variant = rt.textSystem.layoutKeyed(text: original, style: TextStyle(size: 18),
            maxWidth: 210, pixelScale: 1, emitGlyphs: false)
        let other = rt.textSystem.layoutKeyed(text: "unrelated", style: TextStyle(size: 18),
            maxWidth: 210, pixelScale: 1, emitGlyphs: false)
        rt.state.isSecure = true
        rt.setFocus(path: field.path, keyboard: true, at: 0.01)
        #expect(rt.nodeTextLayouts[field.nodeId] == nil)
        #expect(rt.element(byKey: "field")?.text == nil)
        #expect(rt.element(byKey: "field")?.secure == true)
        #expect(rt.textSystem.cachedLayoutBox(for: variant.shapeKey) == nil)
        #expect(rt.textSystem.cachedLayoutBox(for: other.shapeKey) != nil)
        #expect(st.fields[field.nodeId.rawValue] == nil)
        #expect(!st.cache.values.contains { $0.layout.whole == paragraphs.whole })
        // Borrowed layout readers keep a consistent pre-sync snapshot until they release it.
        #expect(String(decoding: paragraphs.content, as: UTF8.self) == original)
        #expect(rt.state.text == original)
        #expect(rt.focusedImeSnapshot() == nil)
    }

    @Test func plainFocusUsesTheShrunkenModelWithoutReplacingItsBuffer() throws {
        let rt = Runtime(state: TextEdit(String(repeating: "ab", count: 256)),
                         viewport: Vec2(260, 60), pixelScale: 1) { _, _ in
            textInput(key: "field", \TextEdit.self).size(250, 30).singleLine()
        }
        _ = rt.frame(at: 0)
        let field = try #require(rt.flatNodes.first { $0.key == "field" })
        let layout = try #require(rt.nodeTextLayouts[field.nodeId]?.box)
        let draft = String(repeating: "draft ", count: 12)
        rt.state.setText(draft)
        var before = rt.state.text
        rt.setFocus(path: field.path, keyboard: true, at: 0.01)
        var after = rt.state.text
        #expect(!rt.state.multiline)
        #expect(after == draft)
        #expect(layout.authText.utf8.count == 512)
        let shared = before.withUTF8 { old in after.withUTF8 { new in old.baseAddress == new.baseAddress } }
        #expect(shared)
    }
}
