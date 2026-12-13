import RuneMotion

extension Runtime {
    /// Only unmasked text can change a box in response to the plaintext.
    /// A run of actual bullet characters is still plaintext. Determine the
    /// display mode from the field, never by comparing its rendered value.
    private func snapshotLeavesRequiringMask() -> Set<NodeId> {
        var leaves = Set<NodeId>()
        for node in flatNodes {
            let el = node.el
            guard el._cold?.positionedTextPayload == nil,
                  el.isSecure || el.inheritsSecureText || el.hasEditLens else { continue }
            if el.hasEditLens, let edit = el.handlers.activeEditLens(in: state)?.get(state) {
                guard el.isSecure || edit.isSecure || el.inheritsSecureText else { continue }
                let revealed = el.isSecure ? el.revealedOverride ?? edit.isRevealed : edit.isRevealed
                if (el.isSecure || edit.isSecure) && !revealed { continue }
                guard edit.textByteCount > 0 || edit.preedit?.text.isEmpty == false else { continue }
            } else {
                if el.isSecure && !el.isRevealed { continue }
                guard el.plainText?.isEmpty == false || el.richSpans?.contains(where: { !$0.text.isEmpty }) == true
                    || el.liveText?.get().isEmpty == false || el.advanceInRun != nil else { continue }
            }
            leaves.insert(node.nodeId)
        }
        return leaves
    }

    /// A fixed text run alone would leave the secret measurable through
    /// auto-sized parents, following siblings, flex distribution and clips.
    /// Re-solve the already mounted tree in a private layout and paint system.
    /// The live runtime owns the single frame advance, view call and input.
    internal func maskedSnapshot(at now: Double, preserving live: FramePaintRecorder) -> FramePaintRecorder? {
        let leaves = snapshotLeavesRequiringMask()
        guard !leaves.isEmpty, let frame = lastFrameOutput,
              let root = cachedResizeBuild?.expandedRootEl ?? flatNodes.first?.el else { return nil }

        let scratch = makeIsolatedPaintRuntime(viewport: viewport, scale: pixelScale,
                                               grayscale: false, transparent: false)
        scratch.retainedLayout.maskedSnapshotLeaves = leaves
        scratch.documentPage = documentPage
        scratch.nativeOverlay = nativeOverlay
        scratch.nonactivatingOverlay = nonactivatingOverlay
        scratch.windowEffects.overlaySizing = windowEffects.overlaySizing
        scratch.fitHeight = fitHeight
        scratch.explicitWindowFocusForBlink = explicitWindowFocusForBlink
        scratch.frozenSelectionTexts = frozenSelectionTexts
        scratch.passiveShapeMode = .peek

        let recorder = FramePaintRecorder()
        scratch.snapshotRecorder = recorder
        RuntimeIdScope.$current.withValue(scratch.runtimeId) {
            let pass = scratch.buildMeasureResult(
                rootEl: root, expandedContextOverride: VirtualExpansionContext(),
                passHelpLook: nil, collector: LayoutReadCollector(), at: now, cut: true,
                commitKind: .settleKeepScroll, commitMotion: nil, commitColorSpring: nil,
                commitCut: true, prevMountedIds: nodeIndexById.keys
            )
            scratch.flatNodes = pass.nodes
            scratch.nodeByPath = pass.byPath
            scratch.nodeIndexById = pass.indexById
            scratch.anchorPaintOrder = pass.anchorOrder
            scratch.nodeTextLayouts = pass.textLayouts
            scratch.growthRows.removeAll()
            let masked = scratch.maskedPoses(frame, recorder: recorder)
            scratch.lastFrameOutput = masked
            _ = scratch.buildRefScene(frameOut: masked, now: lastScaledAnimNow)
        }
        for item in live.diagnostics where item.feature == "text_flight" && !recorder.diagnostics.contains(item) {
            recorder.warn(item.feature, item.elementKey)
        }
        return recorder
    }

    /// Keep non-layout effects, including accumulated OFFSET tracks. Neither
    /// the live FRAME spring nor its subpixel pose may enter the recording.
    private func maskedPoses(_ frame: FrameOutput, recorder: FramePaintRecorder) -> FrameOutput {
        var offsets = [Vec2]()
        offsets.reserveCapacity(flatNodes.count)
        recorder.maskedExactRects.reserveCapacity(flatNodes.count)
        for node in flatNodes {
            let parent = node.parentIndex.map { offsets[$0] } ?? .zero
            let own = scene.get(node.nodeId, Props.OFFSET) ?? .zero
            let offset = Vec2(parent.x + own.x, parent.y + own.y)
            offsets.append(offset)
            recorder.maskedExactRects[node.nodeId] = node.targetRect.offsetBy(offset)
        }

        var lookup = [NodeId: Presented](minimumCapacity: frame.nodes.count)
        var nodes = frame.nodes
        for i in nodes.indices {
            var pose = nodes[i]
            if let exact = recorder.maskedExactRects[pose.id], let node = mountedNode(pose.id) {
                pose.rect = snapRect(exact, pixelScale: pixelScale)
                pose.targetRect = node.targetRect
                let fraction = scene.anchorFrac(pose.id) ?? Vec2(0.5, 0.5)
                pose.anchor = Vec2(exact.x + fraction.x * exact.width, exact.y + fraction.y * exact.height)
                if pose.revealClip != nil {
                    pose.revealClip = node.el.transition?.insertion.reveal.map {
                        snapRect($0.clipRect(for: exact, presence: pose.presence), pixelScale: pixelScale)
                    }
                }
                nodes[i] = pose
            }
            lookup[pose.id] = pose
        }
        return FrameOutput(changed: [], exited: [], events: [], animating: frame.animating, nodes: nodes, byId: lookup)
    }
}
