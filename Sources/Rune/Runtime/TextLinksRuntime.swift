import Foundation
import RuneMotion

/// Identifies a specific UTF-8 link range within a text element by path and index.
internal struct TextLinkTarget: Sendable, Equatable {
    var path: String
    var key: String?
    var linkIndex: Int
    var button: PointerButton = .primary
    var fieldID: String? = nil
}

/// Cached window/target hit boxes and sliced text for one `TextLink` attached to a text node.
internal struct TextLinkBox: Sendable {
    var linkIndex: Int
    var link: TextLink
    /// Per-line window-space boxes `[x, y, width, height]` (in unturned window logical points).
    var windowRects: [SIMD4<Float>]
    /// Unturned target-space union box `[x, y, width, height]`.
    var targetUnion: SIMD4<Float>
    /// Presented window-space union box `[x, y, width, height]`.
    var windowUnion: SIMD4<Float>
    /// Clipped visible union box `[x, y, width, height]`.
    var visibleUnion: SIMD4<Float>
    /// UTF-8 slice for `link.byteRange`.
    var sliceText: String
}

/// Optional ink color override per link byte range returned to glyph emission.
internal struct TextLinkInkRange {
    var color: Color
    var rects: [SIMD4<Float>]

    func color(for glyph: PositionedGlyph) -> Color? {
        let cx = glyph.rect.x + glyph.rect.z * 0.5
        let cy = glyph.rect.y + glyph.rect.w * 0.5
        for r in rects {
            if cx >= r.x - 0.5 && cx <= r.x + r.z + 0.5 && cy >= r.y - 0.5 && cy <= r.y + r.w + 0.5 {
                return color
            }
        }
        return nil
    }
}

private func unionXYWH(_ a: SIMD4<Float>?, _ b: SIMD4<Float>) -> SIMD4<Float> {
    guard let a else { return b }
    let minX = min(a.x, b.x)
    let minY = min(a.y, b.y)
    let maxX = max(a.x + a.z, b.x + b.z)
    let maxY = max(a.y + a.w, b.y + b.w)
    return SIMD4<Float>(minX, minY, max(0, maxX - minX), max(0, maxY - minY))
}

internal extension Runtime {
    /// True when this element hosts active interactive `TextLink` ranges.
    /// Text inputs and `.secure()` elements ignore `El.link(_:)`.
    func hasActiveTextLinks(_ el: borrowing El<State>) -> Bool {
        !el.textLinks.isEmpty && !el.isSecure && el.handlers.editLens == nil
    }

    /// Document owners paint their own ink. Keep one hit box per run here
    /// so the inter-column gap of a page never becomes a tappable link.
    func recordPositionedLinks(_ page: PositionedText, node: FlatNode, inset: Sides,
                               transform: PositionedTransform, clip: SIMD4<Float>, px: Float,
                               links: inout [String: [TextLinkBox]],
                               recordHit: (TextLink, Int, SIMD4<Float>) -> Void) {
        let target = PositionedTransform.pageBox(page, inset: inset, rect: node.targetRect, scale: Vec2(1, 1))
        let visible = MotionRect.fromXYWH(clip.x / px, clip.y / px, clip.z / px, clip.w / px)
        let bytes = page.text.utf8
        for (index, link) in node.el.textLinks.enumerated() {
            let range = link.byteRange.clamped(to: 0..<page.len)
            guard !range.isEmpty else { continue }
            var winRects = [SIMD4<Float>]()
            var winUnion: SIMD4<Float>?
            var tgtUnion: SIMD4<Float>?
            var visUnion: SIMD4<Float>?
            page.forEachRangeBox(range) { r in
                let w = transform.rectXYWH(r)
                let rect = SIMD4(w[0], w[1], w[2], w[3]) / px
                guard rect.z > 0, rect.w > 0 else { return }
                winRects.append(rect)
                winUnion = unionXYWH(winUnion, rect)
                let t = target.rectXYWH(r)
                tgtUnion = unionXYWH(tgtUnion, SIMD4(t[0], t[1], t[2], t[3]))
                let vis = intersectRects(visible, .fromXYWH(rect.x, rect.y, rect.z, rect.w))
                if vis.width > 0, vis.height > 0 {
                    visUnion = unionXYWH(visUnion, SIMD4(vis.x, vis.y, vis.width, vis.height))
                    if !node.effectiveInert, node.el.opacity > 0.001 {
                        recordHit(link, index, SIMD4(vis.x, vis.y, vis.right, vis.bottom))
                    }
                }
            }
            guard let winUnion, let tgtUnion else { continue }
            let slice = bytes.dropFirst(range.lowerBound).prefix(range.count)
            links[node.path, default: []].append(TextLinkBox(
                linkIndex: index, link: link, windowRects: winRects, targetUnion: tgtUnion,
                windowUnion: winUnion, visibleUnion: visUnion ?? .zero,
                sliceText: String(decoding: slice, as: UTF8.self)))
        }
    }

    /// Computes per-link geometry, records help hits and hit boxes, and emits `LinkPaint`
    /// backgrounds, underlines, and rings in the same shaped coordinates as the glyphs.
    func recordAndEmitTextLinks(
        snap: borrowing FlatNode,
        el: borrowing El<State>,
        text: String,
        authoredText: String? = nil,
        caseMap: TextCaseMapping? = nil,
        shaped: inout ShapedText,
        pills: [PillChip] = [],
        textOriginX: Float,
        textOriginY: Float,
        scaleVec: Vec2,
        pxScale: Float,
        shapeScale: Float,
        localAlpha: Float,
        defaultTextColor: Color,
        isFocused: Bool,
        isExiting: Bool,
        shouldEmit: Bool,
        visClip: MotionRect,
        linkBoxes: inout [String: [TextLinkBox]],
        recordHit: (_ link: TextLink, _ index: Int, _ edges: SIMD4<Float>) -> Void = { _, _, _ in },
        decorations: inout LinkDecorations
    ) -> [TextLinkInkRange] {
        guard hasActiveTextLinks(el), !isExiting else { return [] }
        let elided = shaped.elided
        let chips = shaped.pillChips.isEmpty ? [] : (elided?.pills(pills) ?? pills)
        let rawString = authoredText ?? text
        let utf8Bytes = Array(rawString.utf8)
        let len = utf8Bytes.count
        guard len > 0 else { return [] }

        let inset = textInsets(snap)
        let targetOriginX = snap.targetRect.x + inset.left
        let targetOriginY = snap.targetRect.y + inset.top

        var nodeBoxes: [TextLinkBox] = []
        var inkRanges: [TextLinkInkRange] = []

        let drawnText = elided != nil ? shaped.drawnText : rawString
        let drawnBytes = Array(drawnText.utf8)
        let drawnLen = drawnBytes.count
        let mappedLinks: [(origIndex: Int, link: TextLink)] = elided.map { elision in
            let displayedLinks: [TextLink] = caseMap.map { cm in
                el.textLinks.map { lk in
                    var copy = lk
                    copy.byteRange = cm.displayedRange(forSourceUTF8Range: lk.byteRange)
                    return copy
                }
            } ?? el.textLinks
            return elision.mapLinks(displayedLinks, contentLength: text.utf8.count)
        } ?? Array(el.textLinks.enumerated()).map { ($0.offset, $0.element) }

        for (k, link) in mappedLinks {
            let a = max(0, min(link.byteRange.lowerBound, drawnLen))
            let b = max(a, min(link.byteRange.upperBound, drawnLen))
            guard a < b else { continue }
            let shapeRange = (elided != nil) ? (a..<b) : (caseMap?.displayedRange(forSourceUTF8Range: a..<b) ?? (a..<b))
            // The leading thumbnail and both pads belong to a link covering
            // the whole chip. Use each wrapped visual box, never the union
            // across lines, so clicks in the gap do not activate the link.
            var matching = [Int]()
            for (index, chip) in shaped.pillChips.enumerated() where chips.indices.contains(chip.pillIndex) {
                if chips[chip.pillIndex].range == shapeRange { matching.append(index) }
            }
            let localBoxes = matching.isEmpty
                ? textSystem.selectionRects(in: shaped, utf8Range: shapeRange, pixelScale: shapeScale)
                : matching.map { shaped.pillChips[$0].rect }
            guard !localBoxes.isEmpty else { continue }

            var winRects: [SIMD4<Float>] = []
            winRects.reserveCapacity(localBoxes.count)
            var winUnion: SIMD4<Float>? = nil
            var tgtUnion: SIMD4<Float>? = nil
            var visUnion: SIMD4<Float>? = nil

            for r in localBoxes where r.z > 0 && r.w > 0 {
                let wx = textOriginX + r.x * scaleVec.x
                let wy = textOriginY + r.y * scaleVec.y
                let ww = r.z * scaleVec.x
                let wh = r.w * scaleVec.y
                let wBox = SIMD4<Float>(wx, wy, ww, wh)
                winRects.append(wBox)
                winUnion = unionXYWH(winUnion, wBox)

                let tBox = SIMD4<Float>(targetOriginX + r.x, targetOriginY + r.y, r.z, r.w)
                tgtUnion = unionXYWH(tgtUnion, tBox)

                let vis = intersectRects(visClip, MotionRect.fromXYWH(wx, wy, ww, wh))
                if vis.width > 0 && vis.height > 0 {
                    visUnion = unionXYWH(visUnion, SIMD4<Float>(vis.x, vis.y, vis.width, vis.height))
                    if !snap.effectiveInert && el.opacity > 0.001 {
                        recordHit(link, k, SIMD4(vis.x, vis.y, vis.right, vis.bottom))
                    }
                }
            }

            guard !winRects.isEmpty, let resolvedWinUnion = winUnion, let resolvedTgtUnion = tgtUnion else {
                continue
            }
            let sliceText = String(decoding: drawnBytes[a..<b], as: UTF8.self)
            nodeBoxes.append(TextLinkBox(
                linkIndex: k,
                link: link,
                windowRects: winRects,
                targetUnion: resolvedTgtUnion,
                windowUnion: resolvedWinUnion,
                visibleUnion: visUnion ?? .zero,
                sliceText: sliceText
            ))

            guard shouldEmit && localAlpha > 0.0005 else { continue }
            let activeLinkIdx = focusedLinkIndex ?? 0
            let isLinkHovered = !snap.effectiveInert
                && hoveredPath == snap.path
                && hoveredLink?.path == snap.path
                && hoveredLink?.linkIndex == k
            let isLinkPressed = !snap.effectiveInert && activeLinkPress(on: snap.path) == k
            let isLinkFocused = isFocused
                && activeLinkIdx == k
                && focusVisible

            guard isLinkHovered || isLinkPressed || isLinkFocused else { continue }

            var paint = link.effectivePaint(
                hovered: isLinkHovered,
                pressed: isLinkPressed,
                focused: isLinkFocused
            )
            var fallbackUnderlineColor: Color? = nil
            if isLinkFocused && !isLinkHovered && !isLinkPressed && paint.isEmpty {
                var spanColor: Color? = nil
                if let spans = el.richSpans {
                    var offset = 0
                    for sp in spans {
                        let nextOffset = offset + sp.text.utf8.count
                        if offset <= a && nextOffset > a, let col = sp.color {
                            spanColor = col
                            break
                        }
                        offset = nextOffset
                    }
                }
                fallbackUnderlineColor = spanColor ?? defaultTextColor
                paint.underline = true
            }

            if !matching.isEmpty {
                // Repaint the chip in place. A second background rectangle
                // would flatten the rounded corners and cover the thumbnail.
                for i in matching {
                    if let bg = paint.background { shaped.pillChips[i].background = bg }
                    if let ring = paint.ring { shaped.pillChips[i].ring = ring }
                    if let fg = paint.color { shaped.pillChips[i].iconColor = fg }
                }
                paint.background = nil
                paint.ring = nil
            }
            let underline: Color? = paint.underline == true
                ? (paint.underlineColor ?? paint.color ?? fallbackUnderlineColor ?? defaultTextColor)
                : nil
            if paint.background != nil || paint.ring != nil || underline != nil {
                decorations.effects.append(LinkDecorations.Effect(
                    range: shapeRange, boxes: localBoxes, paint: paint, underline: underline))
            }
            if let recorder = snapshotRecorder {
                recorder.linkEffects.append((shapeRange, paint))
                continue
            }

            if let ink = paint.color {
                inkRanges.append(TextLinkInkRange(color: ink, rects: localBoxes))
            }
        }

        if !nodeBoxes.isEmpty {
            linkBoxes[snap.path] = nodeBoxes
        }
        return inkRanges
    }

    /// Resolves any link glyph ink color override at a shaped glyph's center.
    func linkInkColor(for glyph: PositionedGlyph, ranges: [TextLinkInkRange]) -> Color? {
        guard !ranges.isEmpty else { return nil }
        for entry in ranges {
            if let col = entry.color(for: glyph) {
                return col
            }
        }
        return nil
    }

    /// Clears `focusable`/`focused`/`focusVisible` on link-bearing text nodes and emits
    /// individual `<parentPath>#link-<k>` `ElementInfo` entries (`links.rs:313-362`).
    func appendLinkElements(to infos: inout [ElementInfo]) {
        guard !linkBoxesByPath.isEmpty else { return }
        let baseCount = infos.count
        appendLinkElements(
            baseCount: baseCount,
            path: { infos[$0].path },
            report: { infos[$0] },
            replaceParent: { infos[$0] = $1 },
            appendChild: { infos.append($0) }
        )
    }

    func appendLinkElements(to reports: inout NativeFrameReports<State>, poses: [String: RawPoseNodeData]) {
        guard !linkBoxesByPath.isEmpty else { return }
        let baseCount = reports.painted.count
        appendLinkElements(
            baseCount: baseCount,
            path: { reports.path(at: $0) },
            report: { reports.report(at: $0, poses: poses) },
            replaceParent: { reports.captured[$0] = CapturedElementReport($1) },
            appendChild: { reports.trailing.append(CapturedElementReport($0)) }
        )
    }

    private func appendLinkElements(
        baseCount: Int,
        path: (Int) -> String,
        report: (Int) -> ElementInfo,
        replaceParent: (Int, ElementInfo) -> Void,
        appendChild: (ElementInfo) -> Void
    ) {
        for parentIdx in 0..<baseCount {
            guard let boxes = linkBoxesByPath[path(parentIdx)], !boxes.isEmpty else { continue }
            var parent = report(parentIdx)
            // Keep the owner’s real hit boxes for input, but never expose a
            // count, range or synthetic focus child from protected content.
            guard !parent.secure else { continue }
            let parentFocused = (focusedPath == parent.path) && !parent.exiting
            let parentFocusable = parent.focusable
            parent.focusable = false
            parent.focused = false
            parent.focusVisible = false
            replaceParent(parentIdx, parent)

            let activeIdx = focusedLinkIndex ?? 0
            for box in boxes {
                let isLinkFocused = parentFocused && (activeIdx == box.linkIndex)
                let isLinkFocusable = parentFocusable && !parent.inert && !parent.exiting && box.windowUnion.z > 0 && box.windowUnion.w > 0
                let isLinkHovered = !parent.inert && !parent.exiting
                    && hoveredPath == parent.path
                    && hoveredLink?.path == parent.path
                    && hoveredLink?.linkIndex == box.linkIndex
                let isLinkPressed = !parent.inert && !parent.exiting && activeLinkPress(on: parent.path) == box.linkIndex
                let words = box.sliceText
                let name = currentNodeIndex(parent.path).flatMap { index -> String? in
                    let el = flatNodes[index].el
                    guard !parent.secure, !el.isSecure, !el.inheritsSecureText else { return nil }
                    return box.link.label ?? A11ySpokenText.spokenSlice(for: el, range: box.link.byteRange)
                }

                appendChild(ElementInfo(
                    path: "\(parent.path)#link-\(box.linkIndex)",
                    key: box.link.id,
                    parentIndex: parentIdx,
                    role: box.link.role,
                    geometry: .arrays(
                        rect: [box.windowUnion.x, box.windowUnion.y, box.windowUnion.z, box.windowUnion.w],
                        target: [box.targetUnion.x, box.targetUnion.y, box.targetUnion.z, box.targetUnion.w],
                        visible: [box.visibleUnion.x, box.visibleUnion.y, box.visibleUnion.z, box.visibleUnion.w]
                    ),
                    committedLayoutTarget: parent.committedTextTarget(.fromXYWH(box.targetUnion.x, box.targetUnion.y, box.targetUnion.z, box.targetUnion.w)),
                    opacity: parent.opacity,
                    scale: parent.scale,
                    blur: parent.blur,
                    radius: 0,
                    fill: .transparent,
                    textColor: parent.textColor,
                    text: words,
                    label: box.link.label ?? words,
                    accessibleName: name,
                    help: box.link.help.map(runeHelpWords),
                    selected: nil,
                    expanded: nil,
                    level: nil,
                    itemSelected: false,
                    focusable: isLinkFocusable,
                    focused: isLinkFocused,
                    focusVisible: isLinkFocused && focusVisible,
                    inert: parent.inert,
                    moving: parent.moving,
                    exiting: parent.exiting,
                    hover: isLinkHovered ? 1.0 : 0.0,
                    press: isLinkPressed ? 1.0 : 0.0,
                    scrolled: parent.scrolled,
                    carriedScrolled: parent.carriedScrolled,
                    caret: nil,
                    secure: parent.secure,
                    disabled: parent.disabled,
                    checked: nil,
                    a11yValue: nil,
                    a11yDescription: nil,
                    a11yHidden: parent.a11yHidden
                ))
            }
        }
    }

    /// Touch presses have no hover. A pending contact can leave a narrow link
    /// inside the pan threshold even though the mouse pointer never moved.
    func activeLinkPress(on path: String) -> Int? {
        guard let press = pressedLink, press.path == path, press.button == .primary,
              let index = nodeByPath[path], !flatNodes[index].effectiveInert, !subtreeExiting(index)
        else { return nil }
        let point: Vec2
        if let finger = slice2State.touchFinger {
            guard case .pending = finger.mode, !scopedModalBlocksHit(at: finger.position) else { return nil }
            if let geometry = hitGeometryByPath[path] {
                if geometry.isExiting || geometry.opacity <= 0.001 { return nil }
            } else if nativeOverlay { return nil }
            point = finger.position
        } else {
            guard hoveredPath == path, hoveredLink?.path == path, hoveredLink?.linkIndex == press.linkIndex,
                  inputMachines.currentDoubleClickPair?.moved != true else { return nil }
            point = pointerPosition
        }
        return linkIndex(atPath: path, at: point) == press.linkIndex ? press.linkIndex : nil
    }

    /// Returns the `linkIndex` under `pos` for `path`, or `nil` when outside all link line boxes.
    func linkIndex(atPath path: String, at pos: Vec2) -> Int? {
        guard let boxes = linkBoxesByPath[path], !boxes.isEmpty else { return nil }
        if let geom = hitGeometryByPath[path] {
            guard let localPos = geom.unturnedLocalPoint(for: pos) else { return nil }
            for box in boxes {
                for r in box.windowRects {
                    if localPos.x >= r.x && localPos.x < r.x + r.z && localPos.y >= r.y && localPos.y < r.y + r.w {
                        return box.linkIndex
                    }
                }
            }
            return nil
        }
        for box in boxes {
            for r in box.windowRects {
                if pos.x >= r.x && pos.x < r.x + r.z && pos.y >= r.y && pos.y < r.y + r.w {
                    return box.linkIndex
                }
            }
        }
        return nil
    }

    /// Resolves link cursor shape (`El.linkCursor` if set, else `.pointer` unless overridden by `.cursor(...)` other than `.text`).
    func linkCursor(atPath path: String, at pos: Vec2) -> Cursor? {
        guard let idx = nodeByPath[path], !flatNodes[idx].effectiveInert else { return nil }
        let el = flatNodes[idx].el
        guard hasActiveTextLinks(el), linkIndex(atPath: path, at: pos) != nil else { return nil }
        if !el.isSelectable, let cursor = el.attachedCursor { return cursor }
        return el._cold?.linkCursor ?? .pointer
    }

    /// First drawn line box `[x, y, w, h]` of link `linkIdx` on `path` (`Tx::link_rect`, #2097).
    func firstLinkLineRect(atPath path: String, linkIndex: Int) -> [Float]? {
        drawnLinkRect(atPath: path, linkIndex: linkIndex, point: nil)
    }

    /// Keeps `focusedLinkIndex` and `focusedKey` synchronized with `focusedPath`.
    func syncFocusedLinkIndex() {
        guard let fPath = focusedPath,
              let idx = currentNodeIndex(fPath),
              !flatNodes[idx].effectiveInert,
              hasActiveTextLinks(flatNodes[idx].el) else {
            focusedLinkIndex = nil
            return
        }
        let links = flatNodes[idx].el.textLinks
        let next = min(max(0, focusedLinkIndex ?? 0), links.count - 1)
        focusedLinkIndex = next
        focusedKey = links[next].id
    }

    /// Steps Tab / Shift+Tab across multiple links inside the currently focused text node.
    func linkTab(backward: Bool) -> Bool {
        guard let fPath = focusedPath,
              let idx = nodeByPath[fPath],
              !flatNodes[idx].effectiveInert,
              hasActiveTextLinks(flatNodes[idx].el) else {
            return false
        }
        let links = flatNodes[idx].el.textLinks
        guard links.count > 1 else { return false }
        let cur = min(max(0, focusedLinkIndex ?? 0), links.count - 1)
        if !backward && cur + 1 < links.count {
            let next = cur + 1
            focusedLinkIndex = next
            focusedKey = links[next].id
            return true
        }
        if backward && cur > 0 {
            let next = cur - 1
            focusedLinkIndex = next
            focusedKey = links[next].id
            return true
        }
        return false
    }

    /// Activates the currently focused text link on Return / Space.
    func activateFocusedLink(at now: Double) -> Bool {
        guard let fPath = focusedPath,
              let idx = nodeByPath[fPath],
              !flatNodes[idx].effectiveInert,
              hasActiveTextLinks(flatNodes[idx].el) else {
            return false
        }
        let links = flatNodes[idx].el.textLinks
        let k = min(max(0, focusedLinkIndex ?? 0), links.count - 1)
        guard let onLink = flatNodes[idx].el.handlers.onLink else { return false }
        focusVisible = true
        let prevLinkRect = sync2921.activeLinkRectForTx
        sync2921.activeLinkRectForTx = firstLinkLineRect(atPath: fPath, linkIndex: k)
        defer { sync2921.activeLinkRectForTx = prevLinkRect }
        var tx = makeTx(at: now, source: idx)
        let traceTiming = beginInteraction("on_link", 3, flatNodes[idx].path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx, element: flatNodes[idx].path) { state, tx in onLink(&state, links[k].id, &tx) }
        applyTx(tx, at: now)
        return true
    }

    /// Opens the secondary menu for the currently focused text link (`Key.contextMenu` -> bottom-left of link).
    func resolveOnLinkSecondary(from startIdx: Int) -> ((inout State, String, PointerPress, inout Tx) -> Void)? {
        var cur: Int? = startIdx
        while let i = cur, i < flatNodes.count {
            if let fn = flatNodes[i].el.handlers.onLinkSecondary {
                return fn
            }
            cur = flatNodes[i].ancestorIndex
        }
        return nil
    }

    func activateFocusedLinkSecondary(at now: Double) -> Bool {
        guard let fPath = focusedPath,
              let idx = nodeByPath[fPath],
              !flatNodes[idx].effectiveInert,
              hasActiveTextLinks(flatNodes[idx].el) else {
            return false
        }
        let links = flatNodes[idx].el.textLinks
        let k = min(max(0, focusedLinkIndex ?? 0), links.count - 1)
        return activateLinkSecondary(at: idx, linkIndex: k, at: now)
    }

    private func linkMenuURL(_ node: FlatNode, link: TextLink) -> String? {
        guard node.el._cold?.linkMenuEnabled != false, !node.el.isSecure else { return nil }
        // An explicit invalid href must never fall through to an unrelated identifier.
        return try? UrlOpener.validate(link.href ?? node.el.a11yHref ?? link.id)
    }

    func supportsLinkSecondary(_ node: FlatNode, link: TextLink) -> Bool {
        guard !node.effectiveInert, !isNodeDisabled(node.index), !node.el.isSecure else { return false }
        return resolveOnLinkSecondary(from: node.index) != nil || linkMenuURL(node, link: link) != nil
    }

    func activateLinkSecondary(at idx: Int, linkIndex k: Int, at now: Double) -> Bool {
        guard flatNodes.indices.contains(idx) else { return false }
        let node = flatNodes[idx]
        let links = node.el.textLinks
        guard links.indices.contains(k), supportsLinkSecondary(node, link: links[k]),
              let box = firstLinkLineRect(atPath: node.path, linkIndex: k) else { return false }
        let rect = presentedRectByPath[node.path] ?? node.targetRect
        let winPos = Vec2(box[0], box[1] + box[3])
        guard let onSec = resolveOnLinkSecondary(from: idx) else {
            guard let href = linkMenuURL(node, link: links[k]) else { return false }
            return openDefaultLinkMenuIfApplicable(node: node, href: href, at: winPos, at: now)
        }
        let previous = sync2921.activeLinkRectForTx
        sync2921.activeLinkRectForTx = box
        defer { sync2921.activeLinkRectForTx = previous }
        let press = PointerPress(
            window: winPos,
            local: Vec2(winPos.x - rect.x, winPos.y - rect.y),
            elementSize: Vec2(rect.width, rect.height),
            button: .secondary,
            mods: .none,
            clicks: 1
        ).withTelemetry(currentPointerTelemetry)
        var tx = makeTx(at: now, button: .secondary, source: idx)
        let traceTiming = beginInteraction("on_link_secondary", 3, flatNodes[idx].path)
        defer { endInteraction(traceTiming) }
        invokeInputHandler(&tx, element: flatNodes[idx].path) { state, tx in onSec(&state, links[k].id, press, &tx) }
        applyTx(tx, at: now)
        return true
    }

    /// Handles pointer press on a link range while preserving existing keyboard focus.
    func dispatchLinkDown(
        node: FlatNode,
        linkIdx: Int,
        at pos: Vec2,
        button: PointerButton,
        mods: Mods,
        at now: Double
    ) -> Bool {
        if node.el.hasEditLens {
            return captureFieldLink(node, at: pos, button: button, mods: mods, clicks: 1)
        }
        guard hasActiveTextLinks(node.el),
              linkBoxesByPath[node.path]?.contains(where: { $0.linkIndex == linkIdx }) == true else {
            return false
        }
        if button == .secondary {
            guard node.el.textLinks.indices.contains(linkIdx),
                  supportsLinkSecondary(node, link: node.el.textLinks[linkIdx]) else { return false }
            pressedLink = TextLinkTarget(path: node.path, key: node.key, linkIndex: linkIdx, button: .secondary)
            dirtyCommit(at: now, why: CommitWhy.input)
            return true
        }
        guard button == .primary || (button == .middle && node.el.handlers.onLink != nil) else { return false }
        pressedLink = TextLinkTarget(path: node.path, key: node.key, linkIndex: linkIdx, button: button)
        dirtyCommit(at: now, why: CommitWhy.input)
        return true
    }

    /// Completes a pressed link click when pointer releases inside the same link range
    /// and was not suppressed by a selectable text drag.
    func dispatchLinkUp(at pos: Vec2, button: PointerButton, mods: Mods, suppressed: Bool, at now: Double) -> Bool {
        guard let pl = pressedLink, button == pl.button else { return false }
        pressedLink = nil
        dirtyCommit(at: now, why: CommitWhy.input)
        guard !suppressed, let idx = currentNodeIndex(pl.path),
              !flatNodes[idx].effectiveInert, !isNodeDisabled(idx), !subtreeExiting(idx) else { return true }
        let link: TextLink
        if let id = pl.fieldID {
            guard let field = fieldLink(flatNodes[idx], at: pos),
                  field.index == pl.linkIndex, field.link.id == id else { return true }
            link = field.link
        } else {
            guard linkIndex(atPath: pl.path, at: pos) == pl.linkIndex,
                  let box = linkBoxesByPath[pl.path]?.first(where: { $0.linkIndex == pl.linkIndex }) else { return true }
            link = box.link
        }
        let prevLinkRect = sync2921.activeLinkRectForTx
        sync2921.activeLinkRectForTx = firstLinkLineRect(atPath: pl.path, linkIndex: pl.linkIndex)
        defer { sync2921.activeLinkRectForTx = prevLinkRect }
        if button == .secondary {
            if let onSec = resolveOnLinkSecondary(from: idx) {
                let rect = presentedRectByPath[pl.path] ?? flatNodes[idx].targetRect
                let unturnedLocal = hitGeometryByPath[pl.path]?.turn?.unturn(pos) ?? pos
                let press = PointerPress(
                    window: pos,
                    local: Vec2(unturnedLocal.x - rect.x, unturnedLocal.y - rect.y),
                    elementSize: Vec2(rect.width, rect.height),
                    button: .secondary,
                    mods: mods,
                    clicks: clickCount
                ).withTelemetry(currentPointerTelemetry)
                var tx = makePressTx(at: now, button: .secondary, source: idx)
                let traceTiming = beginInteraction("on_link_secondary", 3, flatNodes[idx].path)
                defer { endInteraction(traceTiming) }
                invokeInputHandler(&tx, element: flatNodes[idx].path) { state, tx in onSec(&state, link.id, press, &tx) }
                applyTx(tx, at: now)
            } else if let href = linkMenuURL(flatNodes[idx], link: link) {
                _ = openDefaultLinkMenuIfApplicable(node: flatNodes[idx], href: href, at: pos, at: now)
            }
        } else if (button == .primary || button == .middle), let onLink = flatNodes[idx].el.handlers.onLink {
            var tx = makePressTx(at: now, button: button, mods: mods, source: idx)
            let traceTiming = beginInteraction("on_link", 3, flatNodes[idx].path)
            defer { endInteraction(traceTiming) }
            invokeInputHandler(&tx, element: flatNodes[idx].path) { state, tx in onLink(&state, link.id, &tx) }
            applyTx(tx, at: now)
        }
        return true
    }
}
