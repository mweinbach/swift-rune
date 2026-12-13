import RuneMotion

internal struct IndependentRegionSolve {
    var root: LayoutEngine.ResultNode
    var text: [NodeId: RetainedLayoutCoordinator.TextLayoutRecord]
    var nodes = 0
    var lastSubtree = 0
}

extension Runtime {
    /// A baseline exported to a sibling or a scrollbar gutter can feed
    /// child measurement back into an ancestor. Retain a full solve for
    /// those containers and for dimensions resolved against the parent.
    private func independentRegionContext(
        _ index: Int, size: Vec2
    ) -> RetainedLayoutCoordinator.SubtreeRoot? {
        let host = flatNodes[index]
        let style = host.el.layout
        guard case .points(let width) = style.width, case .points(let height) = style.height,
              width.isFinite, height.isFinite, width >= 0, height >= 0,
              abs(width - size.x) <= 0.001, abs(height - size.y) <= 0.001,
              style.aspectRatio == nil, style.aspectFit == nil, style.flexShrink == 0,
              style.scrollbarWidth == 0, style.alignSelf != .baseline, !host.el.hasLiveSize else { return nil }
        for limit in [style.minWidth, style.maxWidth, style.minHeight, style.maxHeight] {
            switch limit {
            case .auto, .points: break
            default: return nil
            }
        }
        var directed = false
        var parent = host.parentIndex
        while let i = parent {
            let ancestor = flatNodes[i]
            let ancestorStyle = ancestor.el.layout
            guard !ancestor.isHidden, ancestorStyle.alignItems != .baseline, ancestorStyle.alignSelf != .baseline,
                  ancestorStyle.scrollbarWidth == 0, ancestor.el._cold?.inlineBoxes == nil,
                  ancestor.el.growthSpec == nil, ancestor.el.foldGlideSpec == nil,
                  ancestor.el.portalMeta == nil else { return nil }
            directed = directed || ancestor.el.explicitDir != nil || ancestor.el.isUnmirrored
            parent = ancestor.parentIndex
        }
        return .init(path: host.path, parentFlow: host.parentIndex.map { flatNodes[$0].flow } ?? .ltr,
                     parentDirected: directed)
    }

    /// Reuse the last solve's immutable geometry. Replacing only the branch
    /// arrays along the root-to-host path preserves untouched layout boxes.
    /// The complete candidate stays private until ordinary commit validation
    /// has checked its bounds and read dependencies.
    internal func solveRetainedSubtrees(
        _ plans: [RetainedSplicePlan<State>], root: El<State>
    ) -> IndependentRegionSolve? {
        guard let geometry = retainedRegions.previousGeometry, !plans.isEmpty,
              frozenSelectionTexts.isEmpty, activeVirtualPaths.isEmpty, growthRows.isEmpty,
              prevNodeTextLayoutsForCommit == nil else { return nil }
        var result = IndependentRegionSolve(root: geometry, text: nodeTextLayouts)
        let independent = RetainedLayoutCoordinator()
        defer { retainedLayout.work.append(independent.work) }
        for plan in plans {
            var host = root
            var box = result.root
            for index in plan.cursor {
                guard host.children.indices.contains(index), box.children.indices.contains(index) else { return nil }
                host = host.children[index]
                box = box.children[index]
            }
            guard let context = independentRegionContext(plan.host, size: box.layout.localSize),
                  host._cold?.retainedRegion?.id == plan.spec.id else { return nil }
            let collection = RetainedLayoutCoordinator.TextLayoutCollector()
            var solved = independent.compute(
                root: host, state: state, viewport: box.layout.localSize, pixelScale: pixelScale,
                textSystem: textSystem, sampleLiveScalar: peekLiveScalar, anchorBounds: anchorWindowBounds(), textLayouts: collection, subtree: context
            )
            guard solved.layout.localSize == box.layout.localSize else { return nil }
            // The parent owns the origin, including RTL mirroring and the
            // unrounded absolute position used by the pixel snap pass.
            solved.layout.localRect = box.layout.localRect
            Self.installGeometry(solved, at: plan.cursor[...], in: &result.root)
            result.lastSubtree = collection.liveIds.count
            result.nodes += result.lastSubtree
            var end = plan.host + 1
            while end < flatNodes.count, (flatNodes[end].parentIndex ?? -1) >= plan.host {
                result.text.removeValue(forKey: flatNodes[end].nodeId)
                end += 1
            }
            result.text.merge(collection.map) { _, updated in updated }
        }
        return result
    }

    static func installGeometry(
        _ new: LayoutEngine.ResultNode, at path: ArraySlice<Int>, in node: inout LayoutEngine.ResultNode
    ) {
        if let first = path.first {
            installGeometry(new, at: path.dropFirst(), in: &node.children[first])
        } else {
            node = new
        }
    }
}
