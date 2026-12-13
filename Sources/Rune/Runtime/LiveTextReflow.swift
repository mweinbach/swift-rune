import RuneMotion

extension Runtime {
    /// Update the mounted geometry before hit testing, accessibility and paint.
    /// The live value inherits the placeholder's box even when its line breaks change.
    func refreshLiveLabel(_ node: inout FlatNode, text: String, exiting: Bool) {
        let el = node.el
        guard !el.isSecure, !el.isByLine else { return }
        let inset = el.textContentInsets(scale: pixelScale)
        let width = max(0, node.targetRect.width - inset.left - inset.right)
        let resolved = ElDisplayResolver.resolveText(
            el: el, rawText: text, isSecure: false,
            innerHeight: max(0, node.targetRect.height - inset.top - inset.bottom)
        )
        let wrapWidth = resolved.style.layoutWrapWidth(width, scale: pixelScale)
        // A remount restores the painted live layout alongside the authored
        // placeholder. Refresh its cut without discarding the unchanged glyphs.
        if let previous = (exiting ? exitingTextLayouts[node.nodeId] : nodeTextLayouts[node.nodeId]),
           !previous.isInput, previous.box.hasGlyphs,
           resolved.matchesMountedLabel(previous.box, using: textSystem, maxWidth: wrapWidth,
                                        pixelScale: pixelScale, window: .init(lowerY: 0, upperY: .infinity), live: true) {
            node.elided = previous.box.shaped.elided
            return
        }
        let box = resolved.liveLayout(using: textSystem, width: wrapWidth, scale: pixelScale, glyphs: false)
        node.elided = box.shaped.elided
        if exiting { exitingTextLayouts[node.nodeId] = .init(box: box, isInput: false) }
        else { nodeTextLayouts[node.nodeId] = .init(box: box, isInput: false) }
    }

    /// Keep one painted layout per live node. A clipped or moving paint cannot
    /// replace the full layout used by accessibility or selection.
    func paintLiveLabel(_ resolved: ElResolvedText, id: NodeId, width: Float?, scale: Float,
                        glide: Vec2, window: TextRasterWindow?, exiting: Bool) -> TextLayoutBox {
        let stable = glide == .zero && scale == pixelScale
        let band = window ?? TextRasterWindow(lowerY: 0, upperY: .infinity)
        if stable, let measured = (exiting ? exitingTextLayouts[id] : nodeTextLayouts[id]),
           measured.box.hasGlyphs,
           let kept = resolved.retainedGlyphLayout(in: measured.box, using: textSystem, maxWidth: width,
                                                    pixelScale: scale, window: band, live: true) {
            return kept
        }
        let box = resolved.liveLayout(using: textSystem, width: width, scale: scale,
                                      glyphs: true, glide: glide, window: window)
        if stable && box.rasterWindow == nil {
            if exiting { exitingTextLayouts[id] = .init(box: box, isInput: false) }
            else { nodeTextLayouts[id] = .init(box: box, isInput: false) }
        }
        return box
    }

    /// Use the same measurement lane for both strings. A tabular clock,
    /// for instance, should never send a width-neutral tick to flex/grid.
    private func changesIntrinsicTextSize(_ node: borrowing FlatNode, from old: String, to next: String) -> Bool {
        let el = node.el
        let layout = el.layout
        let baseline = node.parentIndex.map {
            (layout.alignSelf ?? flatNodes[$0].el.layout.alignItems) == .baseline
        } ?? false
        if case .points = layout.width, case .points = layout.height, !baseline { return false }
        if el.textStyle.wrap != .noWrap || el.textStyle.maxLines > 0 || el.hasLineWidgets
            || el._cold?.inlineBoxes?.isEmpty == false || el._cold?.trailingLastLine != nil {
            return true
        }
        func sample(_ text: String) -> ShapedText {
            let resolved = ElDisplayResolver.resolveText(el: el, rawText: text, isSecure: false)
            if (resolved.style.isTabularNums || resolved.style.family.isMonospace),
               !resolved.truncateFade, !resolved.pretty, resolved.pills.isEmpty,
               resolved.spans == nil, resolved.advanceRun == nil {
                return textSystem.layoutLiveTabular(
                    resolved.displayedText, style: resolved.style, scale: pixelScale
                ).layout
            }
            return resolved.shape(using: textSystem, maxWidth: nil, pixelScale: pixelScale, emitGlyphs: false)
        }
        let before = sample(old), after = sample(next)
        return before.size != after.size || before.lineBaselinesPx.first != after.lineBaselinesPx.first
    }

    /// Stop at a definite container. A baseline, aspect or growth
    /// dependency can still affect the container's siblings.
    func independentReflowAncestor(_ i: Int) -> Bool {
        let node = flatNodes[i]
        let el = node.el
        let style = el.layout
        guard !node.isHidden, el.virtualEstimate == nil, el.virtualRowsSource == nil,
              el._cold?.virtualItemsSource == nil, el.growthSpec == nil,
              style.aspectRatio == nil, style.aspectFit == nil, style.alignSelf != .baseline,
              case .points(let width) = style.width, case .points(let height) = style.height,
              abs(width - node.localRect.width) < 0.001,
              abs(height - node.localRect.height) < 0.001 else { return false }
        if let parent = node.ancestorIndex, flatNodes[parent].el.layout.alignItems == .baseline {
            return false
        }
        return true
    }

    private func snapReflowChain(_ start: Int) {
        func land(_ i: Int) {
            let n = flatNodes[i]
            guard scene.store.isAnimating(n.nodeId, Props.FRAME),
                  !n.el.liveBindings.contains(where: { $0.target == .rect }) else { return }
            let origin = n.ancestorIndex.map { flatNodes[$0].targetRect.origin } ?? .zero
            scene.landFrame(n.nodeId, n.targetRect.translated(Vec2(-origin.x, -origin.y)))
        }
        land(start)
        var next = flatNodes[start].ancestorIndex
        while let parent = next {
            land(parent)
            var child = parent + 1
            while child < flatNodes.count, flatNodes[child].ancestorIndex == parent {
                land(child)
                child = retainedSubtreeEnd(child)
            }
            if parent == 0 || independentReflowAncestor(parent) { break }
            next = flatNodes[parent].ancestorIndex
        }
    }

    /// A changed live label updates the retained layout, without calling the
    /// view, changing the commit count, interrupting exits or respawning loops.
    /// Scene frames are in the parent's local coordinates, unlike NodeSpec.
    func changedLiveTextInstant() -> Bool? {
        var dirty = false, instant = true
        for index in layoutObservers.liveSources {
            let n = flatNodes[index]
            let inline = n.el._cold?.inlineBoxes?.isEmpty == false
            let reflow = n.el._cold?.liveTextLayout?.reflow == true
            guard reflow || inline, let source = n.el.liveText,
                  let old = n.el.plainText else { continue }
            let identity = ObjectIdentifier(source)
            let last = retainedLayout.liveTextModes[n.nodeId]
            var seen = last?.source == identity ? last?.revision : nil
            let mounted = seen != nil
            guard let current = source.readMode(&seen), let revision = seen else { continue }
            retainedLayout.liveTextModes[n.nodeId] = (identity, revision)
            guard !current.text.utf8.elementsEqual(old.utf8),
                  inline || changesIntrinsicTextSize(n, from: old, to: current.text) else {
                if mounted && current.instant { snapReflowChain(index) }
                continue
            }
            dirty = true
            if reflow && !current.instant && !n.el.hasInstantChanges { instant = false }
        }
        return dirty ? instant : nil
    }

    func reflowLiveLayout(at now: Double, instant: Bool, needsFrame: inout Bool) -> Bool {
        let instant = instant || reducedMotion
        let reports = !layoutObservers.scrollReports.isEmpty
        let previousExtents = reports ? scrollMaxExtents : [:]
        let previousViewports = reports ? scrollViewportSizes : [:]
        var readsMoved = false
        var retryViewports: [String: Vec2]?
        defer {
            if readsMoved {
                // evaluateLayoutMoved has already stored the fresh layout.
                // Even a tree containing virtual rows must run its view to
                // apply the read rather than only remounting those rows.
                stateUnchangedSinceBuild = false
                dirtyCommit(at: now, external: false, why: CommitWhy.read)
                needsFrame = true
            }
            // The scroll callback ran before the live size latch. A changed
            // extent may clamp its offset or alter its progress on the next
            // report even if every animation is already at rest.
            if reports && (scrollMaxExtents != previousExtents || scrollViewportSizes != previousViewports) {
                needsFrame = true
            }
        }
        retainedLayout.prepareLivePatch(in: self)
        defer { retainedLayout.discardLivePatch() }
        guard let pass = tryRelayoutPass(at: now, cut: false, commitKind: instant ? .instant : .animate,
            commitMotion: nil, commitColorSpring: nil, commitCut: false, prevMountedIds: nodeIndexById.keys,
            observeLiveLayout: { readsMoved = $0; retryViewports = $1 }),
              pass.nodes.count == flatNodes.count, pass.specs.count == flatNodes.count,
              pass.nodes.indices.allSatisfy({ pass.nodes[$0].nodeId == flatNodes[$0].nodeId }) else {
            retainedLayout.rejectLiveIndex()
            if let retryViewports, nextCommitKind() == .remount {
                scrollViewportSizes = retryViewports
                commitFor(why: CommitWhy.virtual, at: now, cut: false, resizeSnap: instant)
                return true
            }
            // A topology change invalidates the retained pass. Rebuild the
            // view before sampling its bindings again.
            needsFrame = true
            dirtyCommit(at: now, external: false)
            return false
        }
        for i in pass.nodes.indices {
            let next = pass.nodes[i], previous = flatNodes[i]
            let spec = pass.specs[i]
            let parent = next.parentIndex
            let oldOrigin = parent.map { flatNodes[$0].targetRect.origin } ?? .zero
            let newOrigin = parent.map { pass.nodes[$0].targetRect.origin } ?? .zero
            let oldLocal = previous.targetRect.translated(Vec2(-oldOrigin.x, -oldOrigin.y))
            let newLocal = spec.rect.translated(Vec2(-newOrigin.x, -newOrigin.y))
            if oldLocal != newLocal {
                if instant || pass.ancestorInstants[i] || next.el.hasInstantChanges {
                    scene.landFrame(next.nodeId, newLocal)
                } else {
                    scene.setFrame(next.nodeId, newLocal, spec.layoutAnim ?? .instant)
                }
            }
            // The retained authored tree may hold an older live string.
            if next.el.liveText != nil { pass.nodes[i].el.plainText = previous.el.plainText }
        }
        paintMasks.exits.forget()
        flatNodes = pass.nodes
        nodeTextLayouts = pass.textLayouts
        retainedLayout.armLiveIndex(in: self)
        return true
    }
}
