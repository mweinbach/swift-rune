import Foundation
import Testing
@testable import Rune

extension FrameSnapshot {
    func textRuns(_ key: String) -> [PaintTextRun] {
        commands.compactMap {
            if case .text(let run) = $0, run.key == key { return run }
            return nil
        }
    }

    func fills(_ role: String = "surface") -> [PaintFill] {
        commands.compactMap {
            if case .fill(let fill) = $0, fill.role == role { return fill }
            return nil
        }
    }

    func checkBalanced() {
        var depth = 0
        for command in commands {
            switch command {
            case .pushTransform, .pushClip, .pushOpacityGroup: depth += 1
            case .pop: depth -= 1
            default: break
            }
            #expect(depth >= 0)
        }
        #expect(depth == 0)
    }
}

@MainActor
@Suite("Pre-raster paint snapshots")
struct FrameSnapshotTests {
    @Test func imageCommandsKeepTheOriginalPixelsAndVisibleSourceWindow() throws {
        let pixels = Pixels()
        let bytes = Array(repeating: [UInt8](0..<16), count: 2).flatMap { $0 }
        pixels.set(width: 4, height: 2, rgba: bytes)
        let runtime = Runtime(state: (), viewport: Vec2(200, 260), pixelScale: 2) { _, _ in
            let square: El<Void> = el().size(40, 40)
            let fill = square.pixelsFit(pixels, .fill)
            return col().sizeFull()
                .child(fill.key("center"))
                .child(fill.key("start").surfaceAnchor(.start, .center))
                .child(fill.key("end").surfaceAnchor(.end, .center))
                .child(square.key("fit").pixelsFit(pixels, .fit))
                .child(square.key("stretch").pixelsFit(pixels, .stretch))
                .child(square.key("plain").pixels(pixels))
        }
        let snapshot = runtime.frameSnapshot(at: 0).snapshot
        snapshot.checkBalanced()
        #expect(snapshot.diagnostics.isEmpty)
        let elements = runtime.elements()
        var images: [String: PaintImage] = [:]
        for case .image(let image) in snapshot.commands {
            let index = try #require(image.elementIndex)
            let key = try #require(elements[index].key)
            images[key] = image
            #expect(image.sizePx == SIMD2(4, 2))
            #expect(image.rgba8 == bytes)
            #expect(image.rect.z == 40)
            #expect(image.rect.w == (key == "fit" ? 20 : 40))
        }
        #expect(images.count == 6)
        #expect(images["center"]?.crop == SIMD4(0.25, 0, 0.75, 1))
        #expect(images["start"]?.crop == SIMD4(0, 0, 0.5, 1))
        #expect(images["end"]?.crop == SIMD4(0.5, 0, 1, 1))
        for key in ["fit", "stretch", "plain"] {
            #expect(images[key]?.crop == SIMD4(0, 0, 1, 1))
        }

        let native = Runtime(state: (), viewport: Vec2(40, 40), pixelScale: 1) { _, _ in
            col().sizeFull().child(el().size(2, 2).pixelsFit(pixels, .fit).surfaceUnscaled())
        }
        let commands = native.frameSnapshot(at: 0).snapshot.commands
        let image = try #require(commands.compactMap { if case .image(let image) = $0 { image } else { nil } }.first)
        #expect(image.rect.z == 2 && image.rect.w == 2)
        #expect(image.crop == SIMD4(0.25, 0, 0.75, 1))
    }

    @Test func stickyHeadersAndExitsFollowTheSameFrameClock() throws {
        func make() -> Runtime<Bool> {
            Runtime(state: true, viewport: Vec2(160, 80), pixelScale: 1) { show, _ in
                var list: El<Bool> = col().key("list").size(160, 80).scroll()
                    .child(el().key("hdr").size(160, 20).bg(.white).stickyTop())
                    .child(el().key("row1").size(160, 40).bg(.black))
                    .child(el().key("row2").size(160, 40).bg(.black))
                if show {
                    list = list.child(el().key("badge").size(40, 20).bg(.white).transition(.offset(x: 0, y: 12)))
                }
                return col().size(160, 80).child(list)
            }
        }
        let capture = make(), reference = make()
        let first = capture.frameSnapshot(at: 0)
        _ = reference.frame(at: 0)
        #expect(first.animating == reference.isAnimating)
        first.snapshot.checkBalanced()
        let keys = first.snapshot.fills().compactMap(\.key)
        let header = try #require(keys.firstIndex(of: "hdr"))
        let row = try #require(keys.firstIndex(of: "row1"))
        #expect(header > row)
        capture.update(at: 0) { show, _ in show = false }
        reference.update(at: 0) { show, _ in show = false }
        let mid = capture.frameSnapshot(at: 1 / 60)
        _ = reference.frame(at: 1 / 60)
        #expect(mid.animating == reference.isAnimating)
        mid.snapshot.checkBalanced()
    }

    @Test func revealFadesPillAndBareIconsAcrossParagraphs() throws {
        let mono = SVGIcon(paths: ["M3 10L8 15L21 3"])
        let color = SVGIcon(body: "<path d=\"M2 2H20V20H2Z\" fill=\"#ee8844\"/>")
        let fg = Color(r: 0.3, g: 0.9, b: 0.55, a: 1)
        let bg = Color(r: 0.2, g: 0.22, b: 0.26, a: 1)
        let rt = Runtime(state: "Lead @p1\n", viewport: Vec2(360, 160), pixelScale: 2) { value, _ in
            var label: El<String> = text(value).w(360).wrap(.wrap).byLine().reveal(0.24)
            func location(_ token: String) -> Int? {
                value.range(of: token).map { value[..<$0.lowerBound].utf8.count }
            }
            for token in ["@p1", "@p2", "@col"] {
                if let start = location(token) {
                    let style = PillStyle.default.icon(token == "@col" ? color : mono).bg(bg).fg(fg)
                    label = label.pill(start..<(start + token.utf8.count), style)
                }
            }
            if let start = location("baremono") {
                label = label.inlineIcon(at: start, .glyph(mono).color(fg).size(14))
            }
            if let start = location("barecol") {
                label = label.inlineIcon(at: start, .glyph(color).size(14))
            }
            return col().w(360).child(label)
        }
        func icons(_ snapshot: FrameSnapshot) -> [(alpha: Float, tinted: Bool, grouped: Bool)] {
            var stack = [Float?]()
            var result = [(Float, Bool, Bool)]()
            for cmd in snapshot.commands {
                switch cmd {
                case .pushOpacityGroup(let opacity): stack.append(opacity)
                case .pushClip, .pushTransform: stack.append(nil)
                case .pop: _ = stack.popLast()
                case .icon(let icon):
                    let groups = stack.compactMap { $0 }
                    result.append((groups.reduce(icon.tint?.a ?? 1, *), icon.tint != nil, !groups.isEmpty))
                default: break
                }
            }
            return result
        }
        _ = rt.frameSnapshot(at: 0)
        for i in 1...40 { _ = rt.frameSnapshot(at: Double(i) / 120) }
        rt.update(at: 40 / 120) { content, _ in content += "Next @p2 @col baremono barecol" }
        let first = rt.frameSnapshot(at: 40 / 120).snapshot
        first.checkBalanced()
        let early = icons(first)
        #expect(early.count == 1)
        #expect(early.first?.alpha == 1)
        var sawRamp = false
        for i in 41...80 {
            let snapshot = rt.frameSnapshot(at: Double(i) / 120).snapshot
            let current = icons(snapshot)
            if current.count == 5, current.dropFirst().allSatisfy({ $0.alpha > 0.02 && $0.alpha < 0.98 }) {
                snapshot.checkBalanced()
                #expect(current.dropFirst().filter(\.tinted).count == 2)
                #expect(current.dropFirst().allSatisfy { $0.grouped != $0.tinted })
                sawRamp = true
                break
            }
        }
        #expect(sawRamp)
        let last = rt.frameSnapshot(at: 1).snapshot
        let settled = icons(last)
        #expect(settled.count == 5)
        #expect(settled.allSatisfy { $0.alpha == 1 })
        #expect(last.fills("pill").count == 3)
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
    }

    @Test func pillThumbnailsAndReplacingImagesFitAndUseLatestPixels() throws {
        let thumb = Pixels.fromRGBA(width: 2, height: 1, rgba: [1, 2, 3, 255, 4, 5, 6, 255])
        let replacement = Pixels.fromRGBA(width: 1, height: 1, rgba: [8, 9, 10, 255])
        let styled = PillStyle.default.icon(SVGIcon(paths: ["M1 1L4 4"])).radius(3).padX(8).marginX(0)
        let rt = Runtime(state: 0, viewport: Vec2(360, 120), pixelScale: 2) { _, _ in
            text("@one and @two").key("label").w(340)
                .pillWithImage(0..<4, styled, thumb)
                .inlineImage(9..<13, InlineImage(pixels: replacement, width: 18, ascent: 10, descent: 2))
        }
        func images(_ frame: FrameSnapshot) -> [PaintImage] {
            frame.commands.compactMap { if case .image(let image) = $0 { image } else { nil } }
        }
        let first = rt.frameSnapshot(at: 0).snapshot
        first.checkBalanced()
        #expect(first.fills("pill").count == 1)
        #expect(first.fills("pill").first?.shape.radii.x == 3)
        #expect(!first.commands.contains { if case .icon = $0 { true } else { false } })
        #expect(images(first).count == 2)
        let banner = try #require(images(first).first { $0.sizePx.x == 2 })
        let square = try #require(images(first).first { $0.sizePx.x == 1 })
        #expect(abs(banner.rect.z - 2 * banner.rect.w) < 0.01)
        #expect(abs(square.rect.z - square.rect.w) < 0.01)
        #expect(square.rgba8 == [8, 9, 10, 255])
        #expect(!rt.livePending)
        replacement.set(width: 1, height: 1, rgba: [10, 0, 20, 255])
        #expect(rt.livePending)
        let next = rt.frameSnapshot(at: 0.1).snapshot
        #expect(images(next).first { $0.sizePx.x == 1 }?.rgba8 == [10, 0, 20, 255])
        #expect(!rt.livePending)
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
        #expect(rt.state == 0)
    }

    @Test func inputPillLookupPrecedenceAndReplacementKeepSourceText() {
        struct State {
            var edit: TextEdit
        }
        var edit = TextEdit("hi ", multiline: true).rich()
        edit.insertPill(id: "app", label: "@mail")
        edit.insert(" and ")
        edit.insertPill(id: "photo", label: "[pic]")
        let thumb = Pixels.fromRGBA(width: 1, height: 1, rgba: [30, 40, 60, 255])
        let replacement = Pixels.fromRGBA(width: 1, height: 1, rgba: [50, 70, 90, 255])
        let rt = Runtime(state: State(edit: edit), viewport: Vec2(340, 120), pixelScale: 1) { _, _ in
            textInput(key: "field", \State.edit).size(320, 50)
                .pillInlineImage { id in
                    id == "photo" ? InlineImage(pixels: replacement, width: 12, ascent: 9, descent: 3) : nil
                }
                .pillImage { _ in thumb }
                .pillIcon { _ in SVGIcon(paths: ["M1 1L10 10"]) }
                .pillStyle { _ in PillStyle.default.padX(7).marginX(2).radius(2) }
        }
        let frame = rt.frameSnapshot(at: 0).snapshot
        let images = frame.commands.compactMap { command -> PaintImage? in
            if case .image(let image) = command { return image }
            return nil
        }
        #expect(images.count == 2)
        #expect(images.allSatisfy { $0.crop == SIMD4(0, 0, 1, 1) })
        #expect(images.contains { $0.rgba8 == [50, 70, 90, 255] })
        #expect(images.contains { $0.rgba8 == [30, 40, 60, 255] })
        #expect(frame.fills("pill").count == 1)
        #expect(frame.fills("pill").first?.shape.radii.x == 2)
        #expect(!frame.commands.contains { if case .icon = $0 { true } else { false } })
        #expect(rt.state.edit.text == edit.text)
        #expect(rt.state.edit.displayPills().count == 2)
    }

    @Test func emptyFrame() {
        let rt = Runtime(state: 0, viewport: Vec2(100, 75), pixelScale: 2) { _, _ in el() }
        let frame = rt.frameSnapshot(at: 0)
        #expect(!frame.animating)
        #expect(frame.snapshot.commands.isEmpty)
        #expect(frame.snapshot.viewport == Vec2(100, 75))
        #expect(frame.snapshot.deviceScale == 2)
        #expect(frame.snapshot.diagnostics.isEmpty)
    }

    @Test func logicalRadiiSidesAndDash() throws {
        let rt = Runtime(state: 0, viewport: Vec2(220, 140), pixelScale: 2) { _, _ in
            col()
                .child(el().key("sides").size(80, 30).bg(.white).rounded(5)
                    .borderSides(top: 1, right: 2, bottom: 3, left: 4, color: .black)
                    .outline(width: 1.5, offset: 3, color: .white))
                .child(el().key("dash").size(50, 20).dashedBorder(2, .white, dash: 6, gap: 3))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        let fill = try #require(snap.fills().first)
        #expect(fill.key == "sides")
        #expect(fill.shape.rect == SIMD4(0, 0, 80, 30))
        #expect(fill.shape.radii == SIMD4(repeating: 5))
        let borders: [PaintBorder] = snap.commands.compactMap { if case .border(let b) = $0 { b } else { nil } }
        #expect(borders.map(\.widths) == [SIMD4(1, 2, 3, 4), SIMD4(repeating: 2)])
        #expect(borders.last?.dash == Vec2(6, 3))
        let outlines: [PaintOutline] = snap.commands.compactMap { if case .outline(let b) = $0 { b } else { nil } }
        let outline = try #require(outlines.first)
        #expect(outline.width == 1.5)
        #expect(outline.offset == 3)
        #expect(outline.elementIndex == fill.elementIndex)
        #expect(outline.shape == fill.shape)
    }

    @Test func clippedRotatedRaisedOverlayReplaysAncestors() throws {
        let rt = Runtime(state: 0, viewport: Vec2(220, 140), pixelScale: 1) { _, _ in
            col().size(180, 120).clipRounded(7).rotate(0.3)
                .child(el().size(25, 24).bg(.white).key("raised").raise())
                .child(el().size(25, 24).bg(.black).key("above").paintOrder(2))
                .child(el().size(25, 24).bg(.black).key("below").paintOrder(-1))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        #expect(snap.fills().compactMap(\.key) == ["below", "above", "raised"])
        var active = [PaintCommand]()
        for command in snap.commands {
            switch command {
            case .pushTransform, .pushClip, .pushOpacityGroup: active.append(command)
            case .pop: _ = active.popLast()
            case .fill(let fill):
                #expect(active.contains { if case .pushTransform = $0 { true } else { false } })
                #expect(active.contains {
                    if case .pushClip(let box) = $0 { box.radii.x == 7 } else { false }
                })
                let index = try #require(fill.elementIndex)
                #expect(rt.elements()[index].key == fill.key)
            default: break
            }
        }
    }

    @Test func isolatedOpacityPreservesInk() {
        let rt = Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { _, _ in
            col().size(100, 60).layerOpacity(0.5).bg(.white)
                .child(el().size(30, 20).bg(.black))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.commands.contains(.pushOpacityGroup(0.5)))
        #expect(snap.fills().map(\.color.a) == [1, 1])
        #expect(snap.fills().first?.elementIndex != snap.fills().last?.elementIndex)
    }

    @Test func mediaNoAtlasOrReraster() throws {
        let pixels = Pixels.fromRGBA(width: 1, height: 1, rgba: [90, 120, 200, 255])
        let rt = Runtime(state: 0, viewport: Vec2(220, 140), pixelScale: 2) { _, _ in
            col().child(icon(SVGIcon(paths: ["M2 2L12 12"]), size: 18).key("icon"))
                .child(el().pixels(pixels).size(24, 24).key("photo"))
                .child(text("Hello!").key("label"))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        let icons: [PaintIcon] = snap.commands.compactMap { if case .icon(let i) = $0 { i } else { nil } }
        let images: [PaintImage] = snap.commands.compactMap { if case .image(let i) = $0 { i } else { nil } }
        #expect(icons.first?.svg.contains("M2 2L12 12") == true)
        #expect(images.first?.rgba8 == [90, 120, 200, 255])
        let label = try #require(snap.textRuns("label").first)
        #expect(label.display == "Hello!")
        #expect(!label.clusters.isEmpty)
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
        #expect(!rt.textSystem.glyphAtlas.hasAllocatedBacking)
        let warm = rt.frameSnapshot(at: 0.1).snapshot
        #expect(snap.commands == warm.commands)
        _ = rt.frame(at: 0.2)
        #expect(rt.textSystem.glyphAtlas.rasterized > 0)
        #expect(rt.frameSnapshot(at: 0.3).snapshot.commands == warm.commands)
    }

    @Test func redactionAndMeaningfulLinkRanges() throws {
        struct Form { var edit = TextEdit("password"); var empty = TextEdit() }
        let rt = Runtime(state: Form(), viewport: Vec2(300, 220), pixelScale: 2) { _, _ in
            col()
                .child(text("Open docs").key("label")
                    .href("https://example.org/")
                    .link(TextLink(5..<9, id: "link", href: "https://example.org/docs")))
                .child(textInput(key: "field", \Form.edit).singleLine().size(200, 36).secure().revealed(true)
                    .href("https://example.org/private"))
                .child(textInput(key: "blank", \Form.empty).size(200, 36).placeholder("Type here"))
                .child(textInput(key: "multiline", \Form.edit).size(200, 36).singleLine(false).secure())
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        let labels = snap.textRuns("label")
        #expect(labels.first?.linkURL == "https://example.org/")
        #expect(labels.last?.linkURL == "https://example.org/docs")
        let field = try #require(snap.textRuns("field").first)
        #expect(field.redacted)
        #expect(field.display == TextEdit.multilineSecureMask)
        #expect(field.linkURL == nil)
        let multiline = try #require(snap.textRuns("multiline").first)
        #expect(multiline.redacted)
        #expect(multiline.display == TextEdit.multilineSecureMask)
        let blank = try #require(snap.textRuns("blank").first)
        #expect(blank.placeholder)
        #expect(blank.display == "Type here")
        #expect(!String(describing: snap).contains("password"))
        #expect(!String(describing: snap).contains("/private"))
    }

    @Test func unsupportedFeaturesDiagnosed() {
        let rt = Runtime(state: 0, viewport: Vec2(180, 120), pixelScale: 1) { _, _ in
            el().key("fx").size(80, 40).bg(.white).shadow(y: 3, blur: 4, color: .black).backdropBlur(2)
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.fills().first?.key == "fx")
        #expect(snap.diagnostics.contains(.init(feature: "shadow", elementKey: "fx")))
        #expect(snap.diagnostics.contains(.init(feature: "backdrop_blur", elementKey: "fx")))
    }
}

extension FrameSnapshotTests {
    @Test func numberedListsAndCodeGuttersCarryOriginalLineIndices() throws {
        struct State {
            var edit = TextEdit.fromRichParts(
                text: "top\nnested\ndeep\nfirst\nsecond\nsub\nbreak\nrestart\nlet a = 1\nlet b = 2",
                blocks: [.bullet(0), .bullet(1), .bullet(2), .numbered(0), .numbered(0), .numbered(1),
                         .paragraph, .numbered(0), .code, .code])
        }
        let rt = Runtime(state: State(), viewport: Vec2(360, 340), pixelScale: 1) { _, _ in
            col().child(el().size(20, 10))
                .child(textInput(key: "rich", \State.edit).size(340, 320).codeLineNumbers(true))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        snap.checkBalanced()
        #expect(snap.diagnostics.isEmpty)
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
        let runs = snap.textRuns("rich")
        let markers = runs.filter(\.marker)
        #expect(markers.map(\.display) == ["1", "2", "•", "◦", "▪", "1.", "2.", "1.", "1."])
        #expect(markers.map(\.lineIndex) == [8, 9, 0, 1, 2, 3, 4, 5, 7])
        #expect(markers.prefix(2).allSatisfy { $0.style.family == .monospace })
        for mark in markers {
            let line = try #require(runs.first { !$0.marker && $0.lineIndex == mark.lineIndex })
            #expect(mark.baselineOrigin.x < line.baselineOrigin.x)
            #expect(abs(mark.baselineOrigin.y - line.baselineOrigin.y) <= 1)
            #expect(mark.elementIndex == line.elementIndex)
            #expect(mark.linkURL == nil)
        }
    }

    @Test func emptyListsAndCodeHaveInitialMarkers() {
        struct Form {
            var bullet = TextEdit.fromRichParts(text: "", blocks: [.bullet(0)])
            var code = TextEdit.fromRichParts(text: "", blocks: [.code])
        }
        let rt = Runtime(state: Form(), viewport: Vec2(300, 100), pixelScale: 2) { _, _ in
            col().child(textInput(key: "bullet", \Form.bullet).size(220, 40))
                .child(textInput(key: "code", \Form.code).size(220, 40).codeLineNumbers(true))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        #expect(snap.textRuns("bullet").filter(\.marker).map(\.display) == ["•"])
        #expect(snap.textRuns("code").filter(\.marker).map(\.display) == ["1"])
        #expect(snap.diagnostics.isEmpty)
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
    }

    @Test func URLsRejectUnsafeSchemesAndOpaqueIdentifiers() {
        let rt = Runtime(state: 0, viewport: Vec2(220, 200), pixelScale: 1) { _, _ in
            col()
                .child(text("one").key("relative").link(TextLink(0..<3, id: "open", href: "/docs/42")))
                .child(text("two").key("opaque").link(TextLink(0..<3, id: "command")))
                .child(text("new").key("button").link(TextLink(0..<3, id: "https://example.org/", role: .button)))
                .child(text("bad").key("bad").href("javascript:void(0)"))
                .child(col().href("https://example.org/guide").child(text("child").key("inherited")))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        #expect(snap.textRuns("relative").first?.linkURL == "/docs/42")
        #expect(snap.textRuns("opaque").first?.linkURL == nil)
        #expect(snap.textRuns("button").first?.linkURL == nil)
        #expect(snap.textRuns("bad").first?.linkURL == nil)
        #expect(snap.textRuns("inherited").first?.linkURL == "https://example.org/guide")
    }

    @Test func materialFallbackIsVisibleInPaintAndInspection() throws {
        let rt = Runtime(state: 0, viewport: Vec2(200, 100), pixelScale: 1) { _, _ in
            col().child(el().key("plain").size(80, 20))
                .child(el().key("glass").size(80, 24).systemMaterial(.glass))
        }
        let snap = rt.frameSnapshot(at: 0).snapshot
        #expect(snap.diagnostics.contains(.init(feature: "system_material", elementKey: "glass")))
        let glass = try #require(rt.elements().first { $0.key == "glass" })
        #expect(glass.materialFallback)
        #expect(glass.effectiveFill != nil)
        #expect(glass.effectiveFill == snap.fills().first(where: { $0.key == "glass" })?.color)
        #expect(rt.elements().first(where: { $0.key == "plain" })?.effectiveFill == nil)
    }

    @Test func perLineDecorationAndCaretProvenance() throws {
        struct Form { var edit = TextEdit("hello world") }
        let style = CaretStyle(width: 2.5, inset: 2, radius: 1, pulse: 0.5)
        let rt = Runtime(state: Form(), viewport: Vec2(260, 180), pixelScale: 2) { _, _ in
            col()
                .child(text("hello\nworld").key("decorated").size(200, 60)
                    .textDecoration(.underline(0..<5).wavy())
                    .textDecoration(.overline(6..<11).dotted()))
                .child(textInput(key: "field", \Form.edit).size(220, 44).caretStyle(style))
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frameSnapshot(at: 0)
        rt.update(at: 0.1) { state, tx in
            tx.focus("field")
            state.edit.setSelection(anchor: 3, focus: 3)
            _ = state.edit.addSelection(anchor: 8, focus: 8)
        }
        let snap = rt.frameSnapshot(at: 0.1).snapshot
        snap.checkBalanced()
        let rows = snap.textRuns("decorated")
        #expect(rows.first?.underline == .wavy)
        #expect(rows.last?.overline == .dotted)
        let first = try #require(snap.fills("underline").first)
        let second = try #require(snap.fills("overline").first)
        #expect(first.decorationStyle == .wavy)
        #expect(second.decorationStyle == .dotted)
        #expect(first.textLineIndex == 0)
        #expect(second.textLineIndex == 1)
        #expect(first.elementIndex == rows.first?.elementIndex)
        let carets: [PaintCaret] = snap.commands.compactMap { if case .caret(let c) = $0 { c } else { nil } }
        #expect(carets.map(\.style) == [style, style])
        #expect(carets.map(\.kind) == [.primary, .secondary])
        let field = try #require(snap.textRuns("field").first)
        #expect(carets.allSatisfy { $0.elementIndex == field.elementIndex })
    }
}

extension FrameSnapshotTests {
    @Test func fullSemanticOutputSurvivesMemoCacheAndNativeFrames() throws {
        final class Counter { var views = 0 }
        func make(_ counter: Counter) -> Runtime<Int> {
            Runtime(state: 0, viewport: Vec2(200, 120), pixelScale: 1) { value, _ in
                counter.views += 1
                let stable: El<Int> = memo("stable", 0) {
                    col().key("cached").size(100, 40).cache()
                        .child(el().key("inner").size(80, 20).bg(.white))
                        .child(text("Stable label").key("lbl").color(.black))
                }
                return col().key("root").size(200, 120).bg(.black)
                    .child(stable)
                    .child(text("n=\(value)").key("count").color(.white))
            }
        }
        let a = Counter(), b = Counter()
        let rt = make(a), graphics = make(b)
        let cold = rt.frameSnapshot(at: 0).snapshot
        let warm = rt.frameSnapshot(at: 1 / 60).snapshot
        _ = graphics.renderFrame(at: 0)
        _ = graphics.renderFrame(at: 1 / 60)
        #expect(a.views == b.views)
        #expect(cold == warm)
        #expect(!warm.textRuns("lbl").isEmpty)
        #expect(warm.fills().contains { $0.key == "inner" })
        #expect(rt.textSystem.glyphAtlas.rasterized == 0)
        let frame = rt.renderFrame(at: 2 / 60)
        #expect(!frame.instances.isEmpty)
        let atlas = rt.textSystem.glyphAtlas.rasterized
        #expect(atlas > 0)
        let after = rt.frameSnapshot(at: 3 / 60).snapshot
        #expect(rt.textSystem.glyphAtlas.rasterized == atlas)
        #expect(after == cold)
    }

    @Test func selectedPrimaryCaretAndBrowseCaretHaveDistinctOwners() throws {
        struct Form { var edit = TextEdit("alpha beta gamma") }
        let ink = Color(r: 1, g: 0.2, b: 0.3, a: 1)
        let style = CaretStyle(width: 2.5, inset: 1, radius: 1.25)
        let rt = Runtime(state: Form(), viewport: Vec2(310, 180), pixelScale: 2) { _, _ in
            col().itemsStart()
                .child(textInput(key: "field", \Form.edit).size(230, 32).caret(ink))
                .child(text("read-only text").key("label").size(200, 30)
                    .selectable(true).caretBrowsing(true).caret(ink).caretStyle(style))
        }
        rt.dispatchFocus(true, at: 0)
        _ = rt.frameSnapshot(at: 0)
        rt.update(at: 0.01) { state, tx in
            tx.focus("field")
            state.edit.setSelection(anchor: 0, focus: 5)
            _ = state.edit.addSelection(anchor: 10, focus: 10)
        }
        func carets(_ snap: FrameSnapshot) -> [PaintCaret] {
            snap.commands.compactMap { if case .caret(let c) = $0 { c } else { nil } }
        }
        let selected = rt.frameSnapshot(at: 0.02).snapshot
        #expect(carets(selected).map(\.kind) == [.secondary])
        #expect(carets(selected).first?.style == .default)
        #expect(carets(selected).first?.elementIndex == selected.textRuns("field").first?.elementIndex)
        let rect = try #require(rt.element(byKey: "label")).rect
        let point = Vec2(rect[0] + 2, rect[1] + rect[3] * 0.5)
        rt.pointerDown(at: point, at: 0.03)
        rt.pointerUp(at: point, at: 0.04)
        let browse = rt.frameSnapshot(at: 0.05).snapshot
        #expect(carets(browse).map(\.kind) == [.browse])
        let cursor = try #require(carets(browse).first)
        #expect(cursor.style == style)
        #expect(cursor.color == ink)
        #expect(cursor.elementIndex == browse.textRuns("label").first?.elementIndex)
    }
}
