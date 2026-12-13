import RuneMotion
#if canImport(CoreText) && canImport(CoreGraphics)
import CoreText
import CoreGraphics
#endif

/// Selection geometry uses the layout that produced the text and the transform
/// that presented it. The application zoom factor is applied exactly once at
/// the window API boundary.
struct WindowSelectionLayout {
    var flow: BrowseFlow
    let box: MotionRect
    let clip: MotionRect
    let scale: Vec2
    let zoom: Float
    let pixelScale: Float

    func direction(_ byte: Int, affinity: TextAffinity, cluster: Bool) -> Direction {
        guard let shaped = flow.shaped, shaped.custom == nil, shaped.cursorLineCount > 0 else { return .ltr }
        let at = flow.drawn(byte)
        let line = shaped.lineIndex(forUTF8Offset: at, affinity: affinity)
        if cluster {
            let bounds = shaped.lineUTF8Range(at: line)
            let index = max(bounds.lowerBound, min(bounds.upperBound - 1, affinity == .upstream ? at - 1 : at))
            if let cell = shaped.portableBidiCells[line]?.first(where: { $0.pillEdge == nil && $0.range.contains(index) }) {
                return cell.rtl ? .rtl : .ltr
            }
            #if canImport(CoreText) && canImport(CoreGraphics)
            if shaped.lineStrings.indices.contains(line), let ctLine = shaped.lineStrings[line].ctLine {
                let rec = shaped.lineStrings[line]
                let localByte = max(0, index - rec.utf8Start)
                let boundary = SelectionMath.floorCharBoundary(in: rec.text, offset: min(localByte, rec.text.utf8.count))
                let position = CTLineGetStringRange(ctLine).location + String(decoding: rec.text.utf8.prefix(boundary), as: UTF8.self).utf16.count
                if let runs = CTLineGetGlyphRuns(ctLine) as? [CTRun] {
                    for run in runs {
                        let range = CTRunGetStringRange(run)
                        if position >= range.location && position < range.location + range.length {
                            return CTRunGetStatus(run).contains(.rightToLeft) ? .rtl : .ltr
                        }
                    }
                }
            }
            #endif
        }
        return shaped.lineIsRTL(at: line) ? .rtl : .ltr
    }

    func hit(_ point: Vec2, using system: TextSystem) -> BrowseLanding {
        let x = (point.x - flow.origin.x) / scale.x
        let y = (point.y - flow.origin.y) / scale.y
        if let positioned = flow.positioned {
            let localX = x / max(0.0001, flow.scale.x), localY = y / max(0.0001, flow.scale.y)
            let result = positioned.hit(x: localX, y: localY)
            return BrowseLanding(flow.index, flow.content(result.caretByte))
        }
        guard let shaped = flow.shaped, shaped.cursorLineCount > 0 else { return BrowseLanding(flow.index, 0) }
        let row = shaped.custom?.lineIndex(y: y) ?? shaped.lineIndex(atLocalY: y, lineCount: shaped.cursorLineCount, localX: x)
        let hit = system.caretHit(in: shaped, on: row, atX: x, pixelScale: pixelScale)
        return BrowseLanding(flow.index, flow.content(hit.utf8Offset), hit.affinity)
    }

    func clipped(_ rect: MotionRect) -> SIMD4<Float>? {
        let r = intersectRects(clip, rect)
        guard r.width > 0, r.height > 0 else { return nil }
        return SIMD4(r.left, r.top, r.width, r.height) * zoom
    }

    func geometry(_ byte: Int, affinity: TextAffinity, using system: TextSystem) -> VirtualEndpointGeometry {
        let direction = direction(byte, affinity: affinity, cluster: true)
        let hidden = VirtualEndpointGeometry(caretRect: .zero, lineRect: .zero, visible: false, direction: direction,
                                             affinity: affinity, clampedByteOffset: byte)
        guard clip.width > 0, clip.height > 0, box.width > 0, box.height > 0 else { return hidden }
        var x: Float, y: Float, h: Float
        var minX = box.left, maxX = box.right
        if let pt = flow.positioned {
            guard let caret = pt.caret(at: byte) else { return hidden }
            x = flow.origin.x + caret[0] * flow.scale.x * scale.x
            y = flow.origin.y + caret[1] * flow.scale.y * scale.y
            h = max(1, caret[3] * flow.scale.y * scale.y)
        } else if let shaped = flow.shaped {
            let drawn = flow.drawn(byte)
            let caret = system.caretRect(in: shaped, utf8Offset: drawn, affinity: affinity, pixelScale: pixelScale)
            x = flow.origin.x + caret.x * scale.x
            y = flow.origin.y + caret.y * scale.y
            h = (caret.w > 0 ? caret.w : shaped.lineHeight) * scale.y
            if let bounds = shaped.custom?.lineXBounds(at: drawn, side: affinity) {
                minX = flow.origin.x + bounds.0 / pixelScale * scale.x
                maxX = flow.origin.x + bounds.1 / pixelScale * scale.x
            } else if shaped.cursorLineCount > 0 {
                let row = shaped.lineIndex(forUTF8Offset: drawn, affinity: affinity)
                if shaped.lineAdvancesPx.indices.contains(row) {
                    minX = flow.origin.x + shaped.lineOriginXPt(at: row) * scale.x
                    maxX = minX + max(0, shaped.lineAdvancesPx[row].widthPx) * scale.x / pixelScale
                }
            }
        } else { return hidden }
        guard x >= clip.left - 1, x <= clip.right + 1, y + h > clip.top, y < clip.bottom else { return hidden }
        let top = max(y, clip.top), bottom = min(y + h, clip.bottom)
        guard top < bottom else { return hidden }
        let width = min(clip.width, 2 * scale.x)
        let left = min(max(x, clip.left), max(clip.left, clip.right - width))
        let caret = SIMD4(left, top, width, bottom - top) * zoom
        let line = clipped(.init(left: minX, top: top, right: maxX, bottom: bottom))
            ?? SIMD4(left, top, 0, bottom - top) * zoom
        return VirtualEndpointGeometry(caretRect: caret, lineRect: line, visible: true, direction: direction,
                                       affinity: affinity, clampedByteOffset: byte)
    }

    func rangeBoxes(_ bytes: Range<Int>, using system: TextSystem) -> [MotionRect] {
        guard !bytes.isEmpty, box.width > 0, box.height > 0 else { return [] }
        if let pt = flow.positioned {
            let sx = scale.x * flow.scale.x, sy = scale.y * flow.scale.y
            return pt.rangeBoxes(bytes).map { r in
                MotionRect.fromXYWH(flow.origin.x + r[0] * sx, flow.origin.y + r[1] * sy, r[2] * sx, r[3] * sy)
            }
        }
        guard let shaped = flow.shaped else { return [] }
        let drawn = shaped.elided?.selectionRange(bytes) ?? bytes
        return system.selectionRects(in: shaped, utf8Range: drawn, pixelScale: pixelScale).map { r in
            MotionRect.fromXYWH(flow.origin.x + r.x * scale.x, flow.origin.y + r.y * scale.y, r.z * scale.x, r.w * scale.y)
        }
    }
}

extension Runtime {
    func windowSelectionLayout(_ i: Int) -> WindowSelectionLayout {
        let node = flatNodes[i]
        let hit = hitGeometryByPath[node.path]
        let box = hit?.rect ?? presentedRectByPath[node.path] ?? node.targetRect
        let clip = hit?.parentScreenClip ?? hit?.clipRect ?? node.clipRect
        let viewport = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
        var flow = browseFlow(i)
        var scale = presentedScales[node.path] ?? Vec2(1, 1)
        scale.x = max(0.0001, scale.x)
        scale.y = max(0.0001, scale.y)
        flow.origin = Vec2(box.left + (flow.origin.x - node.unscrolledRect.left) * scale.x,
                           box.top + (flow.origin.y - node.unscrolledRect.top) * scale.y)
        return WindowSelectionLayout(flow: flow, box: box, clip: intersectRects(clip, viewport), scale: scale,
                                     zoom: max(0.0001, zoom()), pixelScale: max(0.0001, pixelScale))
    }

    public func virtualSelectionHitTest(_ group: String, windowX: Float, windowY: Float) -> VirtualSelectionHit? {
        guard windowX.isFinite, windowY.isFinite, let g = resolveSelectionGroup(group) else { return nil }
        let k = max(zoom(), 0.0001)
        let point = Vec2(windowX / k, windowY / k)
        guard point.x >= 0, point.y >= 0, point.x <= viewport.x, point.y <= viewport.y else { return nil }
        for i in selectionGroupTexts(g).reversed() {
            let n = flatNodes[i]
            let p: Vec2
            if let hit = hitGeometryByPath[n.path] {
                guard let local = hit.unturnedLocalPoint(for: point) else { continue }
                p = local
            } else {
                let visible = intersectRects(n.targetRect, n.clipRect)
                guard point.x >= visible.left, point.x <= visible.right,
                      point.y >= visible.top, point.y <= visible.bottom else { continue }
                p = point
            }
            guard var pin = virtualEnd(forPath: n.path, offset: 0) else { continue }
            let layout = windowSelectionLayout(i)
            guard p.x >= layout.box.left, p.x <= layout.box.right, p.y >= layout.box.top, p.y <= layout.box.bottom else { continue }
            let hit = layout.hit(p, using: textSystem)
            pin.offset = hit.byte
            let direction = layout.direction(hit.byte, affinity: hit.affinity, cluster: true)
            return VirtualSelectionHit(endpoint: .init(pin, offset: hit.byte), affinity: hit.affinity, direction: direction)
        }
        return nil
    }

    public func virtualSelectionHitTest(_ group: String, _ point: Vec2) -> VirtualSelectionHit? {
        virtualSelectionHitTest(group, windowX: point.x, windowY: point.y)
    }

    public func virtualSelectionEndpointGeometry(_ endpoint: VirtualSelectionEndpoint,
                                                  affinity: VirtualSelectionAffinity = .downstream)
        -> VirtualSelectionQuery<VirtualEndpointGeometry> {
        guard let address = resolveHostEndpoint(endpoint) else { return .missing }
        guard let i = address.mounted else { return .unmounted }
        return .ready(windowSelectionLayout(i).geometry(address.pin.offset, affinity: affinity, using: textSystem))
    }

    public func virtualSelectionRangeGeometry(_ anchor: VirtualSelectionEndpoint,
                                              _ focus: VirtualSelectionEndpoint) -> VirtualRangeGeometry {
        let a = resolveHostEndpoint(anchor), b = resolveHostEndpoint(focus)
        guard let a, let b else {
            return VirtualRangeGeometry(rects: [], startState: a?.state ?? .missing, endState: b?.state ?? .missing, backward: false)
        }
        guard a.list == b.list else { return VirtualRangeGeometry(rects: [], startState: .missing, endState: .missing, backward: false) }
        guard let order = compareVirtualEndpoints(anchor, focus).ready() else {
            return VirtualRangeGeometry(rects: [], startState: a.state, endState: b.state, backward: false)
        }
        let backward = order == .orderedDescending
        let (first, last) = backward ? (b, a) : (a, b)
        let (start, end) = backward ? (focus, anchor) : (anchor, focus)
        var rects: [VirtualSelectionRect] = []
        for (i, bytes) in hostMountedRanges(start, end) {
            let layout = windowSelectionLayout(i)
            let direction = layout.direction(bytes.lowerBound, affinity: .downstream, cluster: false)
            let boxes = layout.rangeBoxes(bytes, using: textSystem)
            for (index, box) in boxes.enumerated() {
                guard let rect = layout.clipped(box) else { continue }
                rects.append(VirtualSelectionRect(rect: rect, containsStart: first.mounted == i && index == 0,
                    containsEnd: last.mounted == i && index == boxes.count - 1, direction: direction))
            }
        }
        return VirtualRangeGeometry(rects: rects, startState: first.state, endState: last.state, backward: backward)
    }
}
