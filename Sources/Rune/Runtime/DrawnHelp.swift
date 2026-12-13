import RuneMotion

/// Tags for a text target never collide with a link index on 32-bit hosts.
/// Integer byte offsets elsewhere in the text engine remain unmodified.
enum HelpAddress {
    static let text = Int.max / 3
    static let icon = text * 2
}

extension Runtime {
    func helpDelay(for target: HelpTarget) -> Double? {
        guard let i = nodeByPath[target.path], flatNodes.indices.contains(i) else { return nil }
        let el = flatNodes[i].el
        if let tag = target.link, tag >= HelpAddress.text, tag < HelpAddress.icon {
            let entries = el.textHelpRanges
            let index = tag - HelpAddress.text
            if entries.indices.contains(index), let delay = entries[index].hoverDelay { return delay }
        }
        return el._cold?.helpDelaySeconds
    }

    private func textWasCut(_ i: Int) -> Bool {
        let n = flatNodes[i]
        if n.elided != nil { return true }
        guard let cached = nodeTextLayouts[n.nodeId], !cached.isInput else { return false }
        let shaped = cached.box.shaped
        if shaped.wasTruncated || shaped.elided != nil { return true }
        let pad = textInsets(n)
        let available = max(0, n.targetRect.width - pad.left - pad.right)
        return n.el.isTruncateFadeEnabled && (shaped.size.x - available) * pixelScale > 0.5
    }

    func helpTargetTruncated(_ index: Int, target: String?, geometry: FrameGeometry<HitGeometry>) -> Bool {
        guard flatNodes.indices.contains(index) else { return false }
        guard let target else { return textWasCut(index) }
        guard !target.isEmpty else { return false }
        let parent = flatNodes[index].path
        // Paths carry a Swift-only @ prefix on authored components. Keep
        // the relative path exact, including all structural components.
        let prefix = parent.isEmpty ? "" : parent + "/"
        let rootIndex = nodeByPath[prefix + target] ?? {
            let keyed = target.split(separator: "/", omittingEmptySubsequences: false).map {
                $0.hasPrefix("@") ? String($0) : "@" + $0
            }.joined(separator: "/")
            return nodeByPath[prefix + keyed]
        }()
        guard let root = rootIndex, root > index, flatNodes.indices.contains(root),
              !subtreeExiting(root), !flatNodes[root].isHidden else { return false }
        var best: Int?
        var opacity: Float = 0.001
        for i in root..<flatNodes.count {
            let node = flatNodes[i]
            if i > root && (node.parentIndex ?? -1) < root { break }
            guard !node.isHidden, !subtreeExiting(i),
                  node.el.plainText != nil || node.el.richSpans != nil || node.el.liveText != nil,
                  let hit = geometry[node.path], !hit.isExiting, hit.opacity > 0.001, hit.opacity >= opacity else { continue }
            best = i
            opacity = hit.opacity
        }
        return best.map(textWasCut) ?? false
    }

    func nodeHelpText(_ i: Int, geometry: FrameGeometry<HitGeometry>) -> String? {
        let el = flatNodes[i].el
        guard let value = el.a11yHelp, !value.isEmpty else { return nil }
        guard el.isHelpWhenTruncated else { return value }
        let descendant = el.descendantHelp
        if helpTargetTruncated(i, target: descendant?.target, geometry: geometry) { return value }
        guard let descendant, descendant.hasDetail else { return nil }
        let row = value.dropFirst(descendant.title.count + 1)
        return row.isEmpty ? nil : String(row)
    }

    /// The exiting card keeps a copy of its icons after the owner unmounts.
    func helpKeycaps(for hit: HelpHitRecord, node: Int) -> [HelpKey] {
        guard hit.linkIndex == nil, var chips = flatNodes[node].el._cold?.helpKeyChips,
              chips.contains(where: { $0.icon != nil }) else { return [] }
        let el = flatNodes[node].el
        if let descendant = el.descendantHelp, hit.text.utf8.count < (el.a11yHelp?.utf8.count ?? 0) {
            let skip = descendant.title.lazy.filter { $0 == runeHelpKeySeparator }.count
            if skip > 0 { chips.removeFirst(min(skip, chips.count)) }
        }
        return chips
    }

    func preferredHelpSide(_ hit: HelpHitRecord, node: Int, look: HelpLook) -> Side {
        if let explicit = hit.side { return explicit }
        let side = look.defaultSide ?? .bottom
        guard flatNodes[node].flow == .rtl else { return side }
        return side == .left ? .right : side == .right ? .left : side
    }

    /// Rebuild clipped regions once in the order used to draw the frame.
    /// A label, its links, UTF-8 ranges and icon squares have increasing
    /// precedence. Text-only help adds no pointer hit or accessibility child.
    @inline(never)
    func publishDrawnHelp(
        geometry: FrameGeometry<HitGeometry>, scales: PresentedScales, links: [String: [TextLinkBox]],
        count: Int, nodeAt: (Int) -> Int?
    ) {
        helpState.hits.removeAll(keepingCapacity: true)
        helpState.interactiveHits.removeAll(keepingCapacity: true)
        helpState.heldNodeId = nil
        guard layoutObservers.hasDrawnHelp else { return }
        for entry in 0..<count {
            guard let i = nodeAt(entry), flatNodes.indices.contains(i) else { continue }
            let node = flatNodes[i]
            guard !node.isHidden, let hit = geometry[node.path], !hit.isExiting, hit.opacity > 0.001 else { continue }
            let el = node.el
            let outer = hit.turn?.inverseBounds(hit.outerClip) ?? hit.outerClip
            let clip = intersectRects(hit.clipRect, outer)
            let visible = intersectRects(hit.rect.expandedHorizontally(hit.textOutset), clip)
            guard visible.width > 0 && visible.height > 0 else { continue }
            let seq = helpState.interactiveHits.count
            func edges(_ r: MotionRect) -> SIMD4<Float> { SIMD4(r.left, r.top, r.right, r.bottom) }
            func record(_ id: Int?, _ value: String, _ side: Side?, _ rect: MotionRect) {
                // A bare icon can be taller than the line box. Its own
                // square is clipped by the paint stack, just like its ink.
                let bounds = (id ?? -1) >= HelpAddress.icon ? clip : visible
                let area = intersectRects(rect, bounds)
                guard area.width > 0 && area.height > 0 else { return }
                helpState.hits.append(HelpHitRecord(path: node.path, key: node.key, rect: edges(area),
                                                    seq: seq, text: value, side: id == nil ? el.helpSide : side, linkIndex: id))
            }
            if let label = nodeHelpText(i, geometry: geometry) {
                record(nil, label, nil, visible)
                if helpState.heldNodeId == nil, el.isHelpOpen, hoverAllowed(i) { helpState.heldNodeId = node.nodeId }
            }
            if !el.isSecure, !el.hasEditLens, el._cold != nil, hoverAllowed(i),
               !isTextHiddenForHelp(i, element: el) {
                if let spans = links[node.path] {
                    for span in spans {
                        for box in span.windowRects {
                            let rect = MotionRect.fromXYWH(box.x, box.y, box.z, box.w)
                            if let label = span.link.help, !label.isEmpty { record(span.linkIndex, label, nil, rect) }
                            let area = intersectRects(rect, visible)
                            if area.width > 0 && area.height > 0 {
                                helpState.interactiveHits.append(.init(path: node.path, rect: edges(area)))
                            }
                        }
                    }
                }
                let spans = el.textHelpRanges
                let icons = el.inlineIcons
                let iconHelp = icons.contains { $0.help != nil }
                if !spans.isEmpty || iconHelp {
                    let boxes = highlightBoxes(node: node, boxRect: hit.rect,
                                               scale: scales[node.path] ?? Vec2(1, 1),
                                               helpRanges: spans, includeIcons: iconHelp)
                    for (index, rect) in boxes {
                        if index < spans.count {
                            record(HelpAddress.text + index, spans[index].text, spans[index].preferredSide, rect)
                        } else if let k = icons.firstIndex(where: { $0.byteOffset == index - spans.count }),
                                  let label = icons[k].help {
                            record(HelpAddress.icon + k, label, nil, rect)
                        }
                    }
                }
            }
            if !node.effectiveInert, hit.isInteractiveBlocker || el.hoverBg != nil || el.pressBg != nil ||
                el.focusable || el.isHoverGroup || el.isHoverAlone {
                helpState.interactiveHits.append(.init(path: node.path, rect: edges(visible)))
            }
        }
    }

    private func isTextHiddenForHelp(_ index: Int, element: borrowing El<State>) -> Bool {
        if element.textLinks.isEmpty, element.textHelpRanges.isEmpty, element.inlineIcons.isEmpty { return true }
        return isTextHidden(index)
    }

    func helpRangeAnchor(_ hit: HelpHitRecord, geometry: FrameGeometry<HitGeometry>) -> MotionRect {
        var union = hit.rect
        for row in helpState.hits where row.path == hit.path && row.linkIndex == hit.linkIndex {
            union.x = min(union.x, row.rect.x)
            union.y = min(union.y, row.rect.y)
            union.z = max(union.z, row.rect.z)
            union.w = max(union.w, row.rect.w)
        }
        let box = MotionRect(left: union.x, top: union.y, right: union.z, bottom: union.w)
        return geometry[hit.path]?.turn?.bbox(box) ?? box
    }
}
