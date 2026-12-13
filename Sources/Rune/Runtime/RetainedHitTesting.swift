import RuneMotion

struct RetainedHitGroup {
    struct Entry {
        var id: NodeId
        var path: String
        var slot: Int
        var reportIndex: Int
        var hit: HitGeometry
        var element: PaintedElement
        var links: [TextLinkBox]?
        var innerClip: MotionRect?
        var linkReports: [Int] = []
    }

    var layer: RetainedLayerId
    var origin: Vec2
    var baseClip: PresentRect
    var bounds: PresentRect
    var scroll: Bool
    var fixedScrollRoot: Int?
    var rootReport: (index: Int, offset: Vec2)?
    var fallback: FallbackPose?
    var entries: [Entry] = []
}

/// Native and reference paint use one ordered path list for pointer, wheel,
/// help, drop, titlebar, modal and accessibility queries. Reproject its slots
/// from the original immutable geometry on each sampled presentation.
extension Runtime {
    private func retainedInteractive(_ node: borrowing FlatNode) -> Bool {
        let el = node.el
        return !node.effectiveInert && (el.blocksInteractiveHits || el.hoverBg != nil || el.pressBg != nil ||
            el.focusable || el.isHoverGroup || el.isHoverAlone || el.handlers.onHoverChange != nil ||
            el.handlers.onPointerMove != nil || el.handlers.onPointerUp != nil || el.handlers.dragOut != nil)
    }

    internal func prepareRetainedHits(_ span: RetainedPaintRange, painted: [PaintedElement],
                                      geometry: FrameGeometry<HitGeometry>, links: [String: [TextLinkBox]],
                                      fallback: FallbackPose?) -> RetainedHitGroup {
        let cap = span.capture
        var group = RetainedHitGroup(layer: cap.spec.id, origin: cap.bakedScrollOffset, baseClip: cap.baseClip,
                                     bounds: cap.baseBounds, scroll: cap.spec.scroll != nil,
                                     fixedScrollRoot: cap.fixedViewportBox ? cap.nodeIndex : nil, fallback: fallback)
        let end = min(painted.count, span.hitEnd)
        guard cap.hitStart < end else { return group }
        group.entries.reserveCapacity(end - cap.hitStart)
        // Separate moving ancestor clips from the stationary viewport. An
        // intersection already clipped to the old scrollport cannot reveal
        // the hidden part of a descendant that moves into view later.
        var localChildClips: [Int: MotionRect] = [:]
        for i in cap.hitStart..<end {
            let element = painted[i]
            guard flatNodes.indices.contains(element.slot) else { continue }
            let node = flatNodes[element.slot]
            guard let hit = geometry[node.path], !hit.isExiting else { continue }
            let inherited = node.parentIndex.flatMap { localChildClips[$0] }
            let el = node.el
            if el.layout.clipOverflow || el.clipRadius != nil || el.clipCorners != nil ||
                el.clipFade != nil || el.runtimeExtra(RenderExtrasKey.clipSpec) != nil {
                localChildClips[node.index] = el.childClipAxes.intersect(inherited, hit.rect)
            } else if let inherited { localChildClips[node.index] = inherited }
            group.entries.append(.init(id: node.nodeId, path: node.path, slot: node.index, reportIndex: i,
                                       hit: hit, element: element, links: links[node.path], innerClip: inherited))
        }
        return group
    }

    internal func fillRetainedTargets(_ content: inout RetainedLayerContent, group: RetainedHitGroup,
                                      bridge: PresentBridge) {
        let offset = Vec2(group.origin.x - group.bounds.x, group.origin.y - group.bounds.y)
        for entry in group.entries {
            let node = flatNodes[entry.slot]
            guard !node.effectiveInert && entry.hit.opacity > 0.001 else { continue }
            let local = PresentRect(entry.hit.rect).translated(offset)
            if let text = node.el.a11yHelp, !text.isEmpty, !node.el.isHelpWhenTruncated || node.elided != nil {
                content.helpTargets.append((entry.id, local, content.targets.count, nil))
            }
            if retainedInteractive(node) {
                let target = TargetId(entry.id.rawValue)
                content.targets.append(RetainedTargetBinding(target: target, generation: bridge.targetGenerationFor(target),
                                                              nodeId: entry.id, localRect: local))
            }
            if node.el.handlers.onWheel != nil || !node.el.layout.scrollAxes.isEmpty {
                content.wheelTargets.append((entry.id, local))
            }
            if node.el.explicitHit || node.el.isRaised || node.el.isModal {
                content.overlayLocalRects.append(local)
            }
        }
    }

    /// Register covers after the retained layer in top-to-bottom order. A
    /// saturated list must reject the hit, even when the missing cover was
    /// just below the last recorded one.
    internal func populateRetainedOccluders(_ bridge: PresentBridge, paint: RetainedPaintState,
                                             painted: [PaintedElement], geometry: FrameGeometry<HitGeometry>) {
        var covers: [(order: Int, explicit: Bool, bounds: PresentRect)] = []
        var kept = Set<Int>()
        for group in paint.hitGroups where group.fallback == nil {
            for entry in group.entries { kept.insert(entry.slot) }
        }
        retainedOverlayHits.removeAll(keepingCapacity: true)
        for (i, item) in painted.enumerated() {
            guard flatNodes.indices.contains(item.slot) else { continue }
            let node = flatNodes[item.slot]
            guard let hit = geometry[node.path], !hit.isExiting, hit.opacity > 0.001 else { continue }
            let bounds = PresentRect(hit.rect)
            let clipped = bounds.intersect(PresentRect(hit.clipRect))?.intersect(PresentRect(hit.outerClip))
            let explicit = node.el.explicitHit || node.el.isRaised || node.el.isModal
            let interactive = retainedInteractive(node)
            guard !kept.contains(item.slot), let clipped, explicit || interactive else { continue }
            if explicit { retainedOverlayHits.append(clipped.edges) }
            covers.append((i, explicit, clipped))
        }
        for i in bridge.frameCaptures.indices {
            guard case let .eligible(spec, captured) = bridge.frameCaptures[i] else { continue }
            var content = captured
            var seen = Set<PresentRect>()
            content.overlaySlot = covers.lazy.filter { $0.order < captured.hitSlot && $0.explicit }.count
            priority: for explicit in [true, false] {
                for cover in covers.reversed() where cover.order >= content.hitSlot && cover.explicit == explicit {
                    if !seen.insert(cover.bounds).inserted { continue }
                    if content.overlayOccluders.count == MAX_OVERLAY_OCCLUDERS {
                        content.occludersOverflowed = true
                        break priority
                    }
                    content.overlayOccluders.append(cover.bounds)
                }
            }
            bridge.frameCaptures[i] = .eligible(spec: spec, content: content)
        }
    }

    internal func syncRetainedHitsForInput() {
        guard let bridge = presentBridge, !bridge.contents.isEmpty, let paint = retainedPaint,
              !paint.hitGroups.isEmpty else { return }
        let query = HitQuery.hover(.zero, eventTimeS: presentEventTimeS)
        if let frame = (try? bridge.selectFrameForQuery(query).frame) ?? bridge.latestFrame,
           paint.projected != frame.frameId || paint.projectedScene != frame.sceneGen {
            projectRetainedHitGeometry(frame)
        }
        syncPresentedScrollChromeForInput()
    }

    internal func projectRetainedHitGeometry(_ frame: PresentedFrame, plan: PosePlan? = nil) {
        syncCapturedDrawnRects(frame, plan: plan)
        guard let paint = retainedPaint, !paint.hitGroups.isEmpty else { return }
        let first = paint.projected == nil
        if first, let reports = nativeElementReports {
            var order: [Int: Int] = [:]
            for i in reports.painted.indices { order[reports.painted[i].slot] = i }
            var links: [Int: [Int]] = [:]
            for (j, child) in reports.trailing.enumerated() {
                if let parent = child.info.parentIndex { links[parent, default: []].append(reports.painted.count + j) }
            }
            for i in paint.hitGroups.indices {
                if let root = paint.hitGroups[i].fixedScrollRoot, let index = order[root] {
                    paint.hitGroups[i].rootReport = (index, reports.painted[index].scrolled)
                }
                for j in paint.hitGroups[i].entries.indices {
                    let slot = paint.hitGroups[i].entries[j].slot
                    if let index = order[slot] {
                        paint.hitGroups[i].entries[j].reportIndex = index
                        if let linked = links[index] { paint.hitGroups[i].entries[j].linkReports = linked }
                    }
                }
            }
        }
        paint.projected = frame.frameId
        paint.projectedScene = frame.sceneGen
        var reports = nativeElementReports.take()
        for group in paint.hitGroups {
            let delta: Vec2, clip: PresentRect, alpha: Float
            var scrollChange = Vec2.zero
            if let pose = group.fallback {
                let scale = presentScale(frame.dpiScale)
                delta = Vec2(((pose.translation.x - pose.scrollDelta.x) * scale).rounded() / scale,
                             ((pose.translation.y - pose.scrollDelta.y) * scale).rounded() / scale)
                clip = group.scroll ? (group.bounds.translated(pose.translation).intersect(group.baseClip) ?? .zero)
                    : group.baseClip
                alpha = pose.opacity
            } else if let sample = frame.layer(group.layer),
                      sample.generation == presentBridge?.committed[group.layer]?.generation {
                let d = sampleTranslationPx(sample, baseScrollOffset: group.origin, dpiScale: frame.dpiScale)
                delta = Vec2(d.x / frame.dpiScale, d.y / frame.dpiScale)
                let outer = group.scroll ? sample.visibleBounds : sample.clipRect
                clip = sample.isVisible ? (outer?.intersect(frame.viewport) ?? .zero) : .zero
                alpha = sample.opacity
                if group.fixedScrollRoot != nil {
                    scrollChange = Vec2(sample.scrollOffset.x - group.origin.x, sample.scrollOffset.y - group.origin.y)
                }
            } else {
                delta = .zero
                clip = .zero
                alpha = 0
            }

            if let root = group.rootReport {
                let view = Vec2(root.offset.x + scrollChange.x, root.offset.y + scrollChange.y)
                if reports?.painted.indices.contains(root.index) == true {
                    reports?.painted[root.index].scrolled = view
                    reports?.captured[root.index]?.info.scrolled = [view.x, view.y]
                } else if reports == nil, lastElements.indices.contains(root.index) {
                    lastElements[root.index].scrolled = [view.x, view.y]
                }
            }
            for entry in group.entries {
                guard nodeIndexById[entry.id] == entry.slot else { continue }
                let path = entry.path
                var hit = entry.hit
                hit.rect = hit.rect.offsetBy(delta)
                let inner = entry.innerClip?.offsetBy(delta)
                hit.clipRect = inner ?? clip.motionRect
                hit.outerClip = clip.motionRect
                hit.parentScreenClip = inner.map { intersectRects($0, clip.motionRect) } ?? clip.motionRect
                hit.opacity *= alpha
                hitGeometryByPath[path] = hit
                let rect = entry.element.rect.offsetBy(delta)
                let visible = PresentRect(rect).intersect(clip)?.intersect(PresentRect(hit.clipRect)) ?? .zero
                presentedRectByPath[path] = rect
                drawnRectByPath[path] = rect
                let i = entry.reportIndex
                let carried = Vec2(entry.element.carried.x + scrollChange.x, entry.element.carried.y + scrollChange.y)
                let scrolled = flatNodes[entry.slot].el.layout.scrollAxes.isEmpty ? carried : entry.element.scrolled
                func update(_ info: inout ElementInfo) {
                    info.rect = [rect.left, rect.top, rect.width, rect.height]
                    info.visible = [visible.x, visible.y, visible.w, visible.h]
                    info.opacity = entry.element.opacity * alpha
                    info.scrolled = [scrolled.x, scrolled.y]
                    info.carriedScrolled = [carried.x, carried.y]
                }
                if reports?.painted.indices.contains(i) == true {
                    reports?.painted[i].rect = rect
                    reports?.painted[i].visible = visible.motionRect
                    reports?.painted[i].opacity = entry.element.opacity * alpha
                    reports?.painted[i].scrolled = scrolled
                    reports?.painted[i].carried = carried
                    if reports?.captured[i] != nil { update(&reports!.captured[i]!.info) }
                } else if reports == nil, lastElements.indices.contains(i), lastElements[i].path == path {
                    update(&lastElements[i])
                }
                if var links = entry.links {
                    let shift = SIMD4(delta.x, delta.y, 0, 0)
                    let visibleClip = clip.intersect(PresentRect(hit.clipRect)) ?? .zero
                    for j in links.indices {
                        // A line can enter or leave the clip on a pose-only
                        // scroll. Refine each line before taking their union.
                        var shown = PresentRect.zero
                        for line in links[j].windowRects.indices {
                            let box = links[j].windowRects[line] + shift
                            links[j].windowRects[line] = box
                            if let part = PresentRect(box.x, box.y, box.z, box.w).intersect(visibleClip) {
                                shown = shown.union(part)
                            }
                        }
                        links[j].windowUnion += shift
                        links[j].visibleUnion = SIMD4(shown.x, shown.y, shown.w, shown.h)
                        guard entry.linkReports.indices.contains(j) else { continue }
                        let report = entry.linkReports[j], box = links[j].windowUnion
                        func updateLink(_ info: inout ElementInfo) {
                            info.rect = [box.x, box.y, box.z, box.w]
                            info.visible = [shown.x, shown.y, shown.w, shown.h]
                            info.opacity = entry.element.opacity * alpha
                            info.scrolled = [scrolled.x, scrolled.y]
                            info.carriedScrolled = [carried.x, carried.y]
                        }
                        if let reports {
                            let k = report - reports.painted.count
                            if reports.trailing.indices.contains(k) { updateLink(&reports.trailing[k].info) }
                        } else if lastElements.indices.contains(report) {
                            updateLink(&lastElements[report])
                        }
                    }
                    linkBoxesByPath[path] = links
                }
            }
        }
        nativeElementReports = reports
        if layoutObservers.hasDrawnHelp {
            pickCandidates.invalidate()
            publishDrawnHelp(geometry: hitGeometryByPath, scales: presentedScales, links: linkBoxesByPath,
                             count: paintOrderCount, nodeAt: { nodeByPath[paintOrderPath(at: $0)] })
        }
        accessibilityProjectionCache = nil
    }
}
