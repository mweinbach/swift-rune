import Foundation
import Rune

private let pdfPageW: UInt32 = 480
private let pdfPageH: UInt32 = 300

public struct PositionedPdfDemo: Sendable {
    public var bitmap: Pixels
    public var page: PositionedText
    public var zoom: Live<Float>
    public var zoomLabel: Float
    public var selected: String
    public var linkClicked: String

    public init() {
        let (bitmap, page) = generateTwoColumnPage()
        self.bitmap = bitmap
        self.page = page
        self.zoom = Live<Float>(1.0)
        self.zoomLabel = 1.0
        self.selected = ""
        self.linkClicked = ""
    }
}

private func fillPdfRect(
    _ rgba: inout [UInt8],
    x0: Float,
    y0: Float,
    w: Float,
    h: Float,
    color: (UInt8, UInt8, UInt8, UInt8)
) {
    let ix0 = UInt32(min(max(0, Int32(x0.rounded())), Int32(pdfPageW)))
    let iy0 = UInt32(min(max(0, Int32(y0.rounded())), Int32(pdfPageH)))
    let ix1 = UInt32(min(max(0, Int32((x0 + w).rounded())), Int32(pdfPageW)))
    let iy1 = UInt32(min(max(0, Int32((y0 + h).rounded())), Int32(pdfPageH)))
    guard iy0 < iy1, ix0 < ix1 else { return }
    for y in iy0..<iy1 {
        for x in ix0..<ix1 {
            let off = Int((y * pdfPageW + x) * 4)
            rgba[off] = color.0
            rgba[off + 1] = color.1
            rgba[off + 2] = color.2
            rgba[off + 3] = color.3
        }
    }
}

private func pushPdfLine(
    _ rgba: inout [UInt8],
    content: inout String,
    rects: inout [[Float]],
    line: String,
    origin: (Float, Float),
    cell: (Float, Float),
    ink: (UInt8, UInt8, UInt8, UInt8)
) {
    var cx = origin.0
    let y = origin.1
    let (cw, ch) = cell
    for sc in line.unicodeScalars {
        let chVal = Character(sc)
        content.unicodeScalars.append(sc)
        rects.append([cx, y, cw, ch])
        if !chVal.isWhitespace {
            let inset: Float = chVal.isUppercase ? 1.0 : 3.0
            fillPdfRect(&rgba, x0: cx + 0.5, y0: y + inset, w: max(1.0, cw - 1.5), h: max(2.0, ch - inset - 2.0), color: ink)
        }
        cx += cw
    }
    content.append("\n")
    rects.append([0, 0, 0, 0])
}

/// Generates a crisp two-column page bitmap plus matching 1:1 `PositionedText` character boxes.
public func generateTwoColumnPage() -> (Pixels, PositionedText) {
    var rgba = [UInt8](repeating: 248, count: Int(pdfPageW * pdfPageH * 4))
    for i in stride(from: 0, to: rgba.count, by: 4) {
        rgba[i] = 250
        rgba[i + 1] = 249
        rgba[i + 2] = 246
        rgba[i + 3] = 255
    }

    // Header rule and vertical column divider.
    fillPdfRect(&rgba, x0: 24, y0: 44, w: 432, h: 1, color: (205, 208, 214, 255))
    fillPdfRect(&rgba, x0: 239, y0: 56, w: 1, h: 214, color: (224, 226, 232, 255))

    var content = ""
    var rects: [[Float]] = []
    let ink: (UInt8, UInt8, UInt8, UInt8) = (52, 58, 68, 255)
    let linkInk: (UInt8, UInt8, UInt8, UInt8) = (30, 110, 210, 255)

    pushPdfLine(&rgba, content: &content, rects: &rects, line: "RUNE PDF LAYER - TWO-COLUMN SPECIMEN", origin: (24, 20), cell: (7.0, 14.0), ink: (36, 40, 48, 255))

    // Column 1 (x = 24..224).
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "Column one shows selectable", origin: (24, 62), cell: (6.5, 12.0), ink: ink)
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "glyph boxes over a bitmap.", origin: (24, 80), cell: (6.5, 12.0), ink: ink)
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "Short end.", origin: (24, 98), cell: (6.5, 12.0), ink: ink)
    // Paragraph gap in Column 1 (y = 110..146) opposite active Column 2 lines.
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "Second paragraph after gap", origin: (24, 146), cell: (6.5, 12.0), ink: ink)
    // Ligature `"fi"` sharing one identical rect.
    var cx: Float = 24.0
    for sc in "Fine ".unicodeScalars {
        content.unicodeScalars.append(sc)
        rects.append([cx, 164.0, 6.5, 12.0])
        if !Character(sc).isWhitespace {
            fillPdfRect(&rgba, x0: cx + 0.5, y0: 167.0, w: 5.0, h: 7.0, color: ink)
        }
        cx += 6.5
    }
    let ligRect: [Float] = [cx, 164.0, 11.0, 12.0]
    for sc in "fi".unicodeScalars {
        content.unicodeScalars.append(sc)
        rects.append(ligRect)
    }
    fillPdfRect(&rgba, x0: cx + 0.5, y0: 166.0, w: 9.5, h: 8.0, color: linkInk)
    cx += 11.0
    for sc in "lter & zoom.".unicodeScalars {
        content.unicodeScalars.append(sc)
        rects.append([cx, 164.0, 6.5, 12.0])
        if !Character(sc).isWhitespace {
            fillPdfRect(&rgba, x0: cx + 0.5, y0: 167.0, w: 5.0, h: 7.0, color: ink)
        }
        cx += 6.5
    }
    content.append("\n")
    rects.append([0, 0, 0, 0])

    // Column 2 (x = 254..456).
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "Column two stays separate", origin: (254, 62), cell: (6.5, 12.0), ink: ink)
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "because lines split only on", origin: (254, 80), cell: (6.5, 12.0), ink: ink)
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "explicit newline markers.", origin: (254, 98), cell: (6.5, 12.0), ink: ink)
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "Line beside col-1 para gap", origin: (254, 122), cell: (6.5, 12.0), ink: ink)
    pushPdfLine(&rgba, content: &content, rects: &rects, line: "See https://rune.dev docs.", origin: (254, 146), cell: (6.5, 12.0), ink: linkInk)

    let pixels = Pixels()
    pixels.set(width: pdfPageW, height: pdfPageH, rgba: rgba)
    let page = PositionedText.new(content, rects: rects).viewBox(Float(pdfPageW), Float(pdfPageH))
    return (pixels, page)
}

public func positionedPdfStory() -> Story<PositionedPdfDemo> {
    Story(path: "Text/Positioned PDF", { PositionedPdfDemo() }, positionedPdfView)
        .trigger("z", "Cycle zoom (1x / 1.25x / 1.5x)") { s, _ in
            s.zoomLabel = s.zoomLabel < 1.1 ? 1.25 : (s.zoomLabel < 1.4 ? 1.5 : 1.0)
            s.zoom.set(s.zoomLabel)
        }
        .variant("100% zoom") { _, _ in }
        .variant("125% live zoom") { s, _ in
            s.zoomLabel = 1.25
            s.zoom.set(1.25)
        }
}

public func positionedPdfView(_ s: PositionedPdfDemo, _ cx: inout Cx<PositionedPdfDemo>) -> El<PositionedPdfDemo> {
    let t = Tok.theme(dark: cx.systemDark)
    let accent = Tok.accent(0, dark: cx.systemDark)
    let selBg = oklch(0.65, 0.16, 250.0).alpha(0.35)
    let pageText = s.page.text
    let urlStart: Int
    if let range = pageText.range(of: "https://rune.dev") {
        urlStart = pageText.utf8.distance(from: pageText.startIndex, to: range.lowerBound)
    } else {
        urlStart = 0
    }
    let urlEnd = urlStart + "https://rune.dev".utf8.count

    func zoomBtn(_ key: String, _ label: String, _ z: Float) -> El<PositionedPdfDemo> {
        let on = abs(s.zoomLabel - z) < 0.05
        return row()
            .key(key)
            .h(26)
            .px(10)
            .center()
            .rounded(Tok.Radius.sm)
            .bg(on ? accent : t.controlTrack)
            .hover(on ? accent : t.hover)
            .keepsTextSelection()
            .child(text(label).font(Tok.Typography.label).color(on ? .white : t.text))
            .onClick { state, tx in
                state.zoom.set(z)
                tx.liveOnly()
            }
    }

    let status: String
    if !s.selected.isEmpty {
        status = "Selected: \"\(String(s.selected.prefix(48)))\""
    } else if !s.linkClicked.isEmpty {
        status = "Clicked link: \(s.linkClicked)"
    } else {
        status = "Drag across columns, double-click a word, Cmd/Ctrl+C to copy, or zoom without rebuilds."
    }

    return col()
        .gap(10)
        .px(12)
        .py(12)
        .child(
            row()
                .gap(6)
                .centerY()
                .child(zoomBtn("z100", "100%", 1.0))
                .child(zoomBtn("z125", "125%", 1.25))
                .child(zoomBtn("z150", "150%", 1.5))
                .child(text(status).key("pdf-status").font(Tok.Typography.label).color(t.textSecondary).pl(8))
        )
        .child(
            col()
                .gap(8)
                .selectionGroup(true)
                .caretBrowsing(true)
                .onSelectionChange { state, change, _ in
                    state.selected = change.selection?.text ?? ""
                }
                .child(
                    el()
                        .key("pdf-viewport")
                        .size(Float(pdfPageW), Float(pdfPageH))
                        .clipSoft(0.0)
                        .rounded(Tok.Radius.md)
                        .border(1, t.cardBorder)
                        .child(
                            el()
                                .key("pdf-page")
                                .size(Float(pdfPageW), Float(pdfPageH))
                                .origin(0.0, 0.0)
                                .liveScale(s.zoom.binding)
                                .pixels(s.bitmap)
                                .child(
                                    positionedText(s.page)
                                        .key("pdf-layer")
                                        .wFull()
                                        .hFull()
                                        .selectionColor(selBg)
                                        .textHighlight(TextHighlight(0..<4, bg: oklch(0.9, 0.14, 95.0).alpha(0.45)))
                                        .link(TextLink(urlStart..<urlEnd, id: "https://rune.dev"))
                                        .onLink { state, id, _ in
                                            state.linkClicked = id
                                        }
                                )
                        )
                )
                .child(
                    text("Caption: ordinary selectable text sharing the same selection_group.")
                        .key("pdf-caption")
                        .font(Tok.Typography.label)
                        .color(t.textSecondary)
                        .selectable(true)
                )
        )
}
