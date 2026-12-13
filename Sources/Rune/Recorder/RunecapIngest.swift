import Foundation
import RuneMotion

extension Runtime {
    /// Element reports and the path index can outlive the flat nodes they
    /// describe. Use synthetic identities for those reports and never borrow
    /// a static name or action from a different spelling or an old position.
    func captureNodeIndex(_ path: String) -> Int? {
        guard let index = currentNodeIndex(path),
              TextUTF8Key.equalBytes(flatNodes[index].path, path) else { return nil }
        return index
    }
}

extension CaptureRecorder {
    /// Record the latest committed revision. Repainting a revision updates
    /// the base pose without emitting another semantic delta.
    public mutating func recordSemantic<State>(_ runtime: Runtime<State>) {
        let result = Runecap.snapshotSemantic(runtime, ids: &idTable, policy: policy)
        observeSemantic(result.snapshot, unmarked: result.unmarked, secure: result.secure)
    }
}

extension Runecap {
    /// Freeze the materialized poses and privacy-filter on this thread before
    /// handing a Sendable value to a worker. The live Rewind keeps recording.
    public static func prepare<State>(
        from runtime: Runtime<State>,
        recorder: CaptureRecorder? = nil,
        presentedFrame: UInt64,
        options: Options = .init(),
        surfaceCounts: SurfaceCounts? = nil
    ) -> Self {
        prepare(runtime, clip: runtime.rewindRecorder?.snapshotClip(), recorder: recorder,
                seedIDs: recorder?.idTable, extraDeltas: nil, surfaceCounts: surfaceCounts,
                presentedFrame: presentedFrame, options: options)
    }

    public static func freeze<State>(
        from runtime: Runtime<State>,
        recorder: CaptureRecorder? = nil,
        presentedFrame: UInt64,
        options: Options = .init(),
        surfaceCounts: SurfaceCounts? = nil
    ) throws -> (capture: Runecap, bytes: [UInt8]) {
        var capture = prepare(from: runtime, recorder: recorder, presentedFrame: presentedFrame,
                              options: options, surfaceCounts: surfaceCounts)
        let bytes = try capture.encode(maxBytes: options.maxBytes)
        return (capture, bytes)
    }

    static func snapshotSemantic<State>(
        _ runtime: Runtime<State>, ids: inout CaptureIDTable, policy: PrivacyPolicy
    ) -> (snapshot: SemanticSnapshot, unmarked: UInt64, secure: UInt64) {
        let elements = runtime.elements()
        var local: [(id: UInt32, source: Int?)] = []
        local.reserveCapacity(elements.count)
        var synthetic: UInt64 = 0
        for element in elements {
            if let index = runtime.captureNodeIndex(element.path) {
                let key = RewindStableKey.forPath(element.path, nodeID: runtime.flatNodes[index].nodeId.rawValue)
                local.append((ids.internKey(key), index))
            } else {
                synthetic.addClamped(1)
                local.append((ids.internKey(.synthetic(synthetic)), nil))
            }
        }
        var nodes: [SemanticNode] = []
        nodes.reserveCapacity(elements.count)
        var unmarked: UInt64 = 0, secure: UInt64 = 0
        for (index, element) in elements.enumerated() {
            let source = local[index].source.map { runtime.flatNodes[$0].el }
            let hidden = element.secure || source?.isSecure == true || runtime.elementIsSecure(element.path)
            if hidden { secure.addClamped(1) }
            let label = policy.filterName(secure: hidden, traceName: source?.staticTraceNameValue, key: element.key)
            if label.omitted { unmarked.addClamped(1) }
            let parent = element.parentIndex.flatMap { local.indices.contains($0) ? local[$0].id : nil }
            let rect = element.rect
            let xywh: SIMD4<Float> = rect.count >= 4 ? SIMD4(rect[0], rect[1], rect[2], rect[3]) : .zero
            let q = RewindTape.quantize(xywh: xywh, opacity: element.opacity)
            var bits: SemanticFlags.Bits = []
            if element.focusable { bits.insert(.focusable) }
            if element.focused { bits.insert(.focused) }
            if element.focusVisible { bits.insert(.focusVisible) }
            if element.inert { bits.insert(.inert) }
            if element.exiting { bits.insert(.exiting) }
            if element.moving { bits.insert(.moving) }
            if element.clips { bits.insert(.clips) }
            if element.scrolling { bits.insert(.scrolling) }
            if element.itemSelected { bits.insert(.itemSelected) }
            if source?.a11yBusy == true { bits.insert(.busy) }
            if hidden { bits.insert(.secure) }
            if element.scrollAxes.first == true { bits.insert(.scrollX) }
            if element.scrollAxes.count > 1 && element.scrollAxes[1] { bits.insert(.scrollY) }
            if element.materialFallback { bits.insert(.materialFallback) }
            if element.blur > 0 { bits.insert(.hasBlur) }
            if element.backdropBlur > 0 { bits.insert(.hasBackdropBlur) }
            let flags = SemanticFlags(bits, expanded: element.expanded, level: element.level.map { UInt32(clamping: $0) })
            nodes.append(.init(id: local[index].id, parent: parent, role: element.roleName, staticName: label.name,
                               rectQ: SIMD4(q.0, q.1, q.2, q.3), opacityQ: q.4, flags: flags))
        }
        return (SemanticSnapshot(revision: runtime.commitCount, nodes: nodes), unmarked, secure)
    }

    static func prepare<State>(
        _ runtime: Runtime<State>, clip: RewindClip?, recorder: CaptureRecorder?, seedIDs: CaptureIDTable?,
        extraDeltas: [SemanticDelta]?, surfaceCounts: SurfaceCounts?, presentedFrame: UInt64, options: Options
    ) -> Self {
        var cap = Self()
        var ids = seedIDs ?? CaptureIDTable()
        let result = snapshotSemantic(runtime, ids: &ids, policy: options.privacy)
        cap.semantic = result.snapshot
        cap.coverage.observedSemanticNodes = UInt64(cap.semantic.nodes.count)
        cap.privacy.mode = options.privacy.mode
        cap.privacy.dynamicKeysExcluded = options.privacy.isStrict
        cap.privacy.omitted = recorder?.omitted ?? .init()
        cap.privacy.omitted.unmarkedKeys.addClamped(Int(clamping: result.unmarked))
        cap.privacy.omitted.secureNodes = max(cap.privacy.omitted.secureNodes, result.secure)
        cap.truncation.byteBudget = options.maxBytes
        cap.surfaceCounts = surfaceCounts
        cap.identity = .current()
        cap.identity.viewportPt = SIMD2(runtime.viewport.x, runtime.viewport.y)
        cap.identity.deviceScale = runtime.pixelScale
        cap.identity.darkSystem = runtime.systemDark
        cap.identity.reducedMotion = runtime.reducedMotion
        cap.identity.commitRevision = runtime.commitCount
        cap.identity.presentedFrame = presentedFrame
        cap.identity.windowLabel = options.privacy.isStrict ? nil : options.windowLabel
        cap.identity.buildID = options.buildID

        let secure = Set(cap.semantic.nodes.lazy.filter(\.flags.secure).map(\.id))
        if let clip {
            // An older clip can predate a secure owner or come from a
            // clipped child absent from the current semantic snapshot.
            let protected = runtime.inputCandidates(\.secureNodes)
            var hidden = Set(protected.compactMap { i in
                protected.stored != nil || runtime.secureInspectionNode(i)
                    ? RewindStableKey.forPath(runtime.flatNodes[i].path, nodeID: runtime.flatNodes[i].nodeId.rawValue) : nil
            })
            for (id, node) in runtime.exitingSnapshots where node.isInSecureSubtree {
                hidden.insert(.forPath(node.path, nodeID: id.rawValue))
            }
            cap.ingest(clip, ids: &ids, policy: options.privacy, secure: secure, hidden: hidden,
                       deriveIntervals: recorder?.frameIntervals.isEmpty ?? true)
        }
        recorder?.apply(to: &cap, target: options.privacy, secure: secure)
        if let extraDeltas {
            let dropped = max(0, extraDeltas.count - Self.maxSemanticDeltas)
            cap.semanticDeltas = extraDeltas.dropFirst(dropped).map {
                $0.sanitized(from: recorder?.policy ?? options.privacy, to: options.privacy, secure: secure)
            }
            cap.coverage.observedSemanticDeltas = UInt64(extraDeltas.count)
            cap.coverage.droppedSemanticDeltas = UInt64(dropped)
        }
        cap.unsupportedFeatures = cap.unsupported(runtime, ids: ids, extra: options.extraUnsupported)
        if cap.coverage.droppedIntervals > 0 { cap.truncation.mark(.intervalsBudget) }
        if cap.coverage.droppedPerfObservations > 0 { cap.truncation.mark(.perfObservationsBudget) }
        if cap.coverage.droppedEvents > 0 { cap.truncation.mark(.eventsBudget) }
        if cap.coverage.droppedSemanticDeltas > 0 { cap.truncation.mark(.semanticDeltasBudget) }
        cap.coverage.retainedFrames = UInt32(clamping: cap.timelineFrames.count)
        cap.coverage.retainedElements = UInt32(clamping: cap.timelineElements.count)
        cap.coverage.retainedSemanticNodes = UInt32(clamping: cap.semantic.nodes.count)
        cap.coverage.retainedSemanticDeltas = UInt32(clamping: cap.semanticDeltas.count)
        cap.coverage.retainedIntervals = UInt32(clamping: cap.frameIntervals.count)
        cap.coverage.retainedPerfObservations = UInt32(clamping: cap.perfObservations.count)
        cap.coverage.retainedEvents = UInt32(clamping: cap.observedEvents.count)
        return cap
    }

    private mutating func ingest(
        _ clip: RewindClip, ids: inout CaptureIDTable, policy: PrivacyPolicy, secure: Set<UInt32>,
        hidden: Set<RewindStableKey>, deriveIntervals: Bool
    ) {
        privacy.omitted.unmarkedKeys.addClamped(Int(clamping: clip.omittedDynamicNames))
        coverage.droppedOldestFrames = clip.evictedFrames
        coverage.observedFrames = clip.evictedFrames
        coverage.observedFrames.addClamped(clip.len)
        coverage.observedWindowSecs = clip.durationSeconds
        coverage.observedElements = UInt64(clip.names.count)
        if clip.evictedFrames > 0 { truncation.mark(.rewindRingEvicted) }
        let count = min(clip.names.count, Self.maxElements)
        if count < clip.names.count { truncation.mark(.timelineBudget) }
        var initial = [Quantized?](repeating: nil, count: count)
        for (id, q) in clip.initialQuantized where id < count {
            initial[Int(id)] = Quantized(q.0, q.1, q.2, q.3, q.4)
        }
        var remap: [UInt32] = []
        remap.reserveCapacity(count)
        timelineElements.reserveCapacity(count)
        for index in 0..<count {
            let key = clip.stableKey(index)
            let local = ids.internKey(key ?? .synthetic(1 << 61 | UInt64(index)))
            let name = clip.names[index]
            let sensitive = secure.contains(local) || key.map(hidden.contains) == true
            var visible: String?
            if !name.isEmpty {
                if !sensitive && (clip.isStaticName(index) || policy.allowsKey(name)) { visible = name }
                else { privacy.omitted.unmarkedKeys.addClamped(1) }
            }
            remap.append(local)
            timelineElements.append(.init(id: local, staticName: visible, initialQ: initial[index]))
        }

        timelineFrames.reserveCapacity(clip.len)
        var derived = CaptureRecorder()
        for index in 0..<clip.len {
            let relativeMS = (clip.time(index) * 1_000 * 100).rounded() / 100
            let jumps = Set(clip.jumps[index])
            var deltas: [TimelineDelta] = []
            RewindTape.decode(clip.frameWords(index)) { id, mask, q in
                guard id < remap.count else { return }
                let values = Quantized(q.0, q.1, q.2, q.3, q.4)
                deltas.append(.init(id: remap[Int(id)], mask: UInt8(mask & 31), values: values,
                                    jump: jumps.contains(id)))
            }
            timelineFrames.append(.init(relMS: relativeMS, deltas: deltas))
            if deriveIntervals && index > 0 {
                let dt = (clip.absoluteTime(index) - clip.absoluteTime(index - 1)) * 1_000
                if dt.isFinite && dt >= 0 && dt <= Double(Float.greatestFiniteMagnitude) {
                    derived.recordFrameInterval(at: observedFrameIndex(index), ms: Float(dt))
                }
            }
        }
        if deriveIntervals { derived.apply(to: &self, target: policy, secure: secure) }
    }

    private func unsupported<State>(
        _ runtime: Runtime<State>, ids: CaptureIDTable, extra: [String]
    ) -> [UnsupportedFeature] {
        var counts: [String: UnsupportedFeature] = [:]
        func add(_ name: String, _ id: UInt32?) {
            var feature = counts[name] ?? .init(feature: name, count: 0)
            if feature.count < .max { feature.count += 1 }
            if feature.sampleCaptureID == nil { feature.sampleCaptureID = id }
            counts[name] = feature
        }
        for node in runtime.flatNodes {
            let id = ids.getKey(.forPath(node.path, nodeID: node.nodeId.rawValue))
            let view = node.el
            if view.backdropBlur > 0 { add("backdrop_blur", id) }
            if view.blur > 0 { add("layer_blur", id) }
            if view.elementShader != nil { add("shader", id) }
            if view.runtimeExtra(RenderExtrasKey.effectSpec) != nil { add("effect_slot", id) }
            if view.pixelsPayload != nil || view._cold?.webImageUrl != nil { add("image", id) }
            if let surface = view.surfacePayload?.surface {
                if let kind = surface.videoSnapshot()?.kind { add(kind.rawValue, id) }
                else { add("native_surface", id) }
            }
            if view.runtimeExtra(RenderExtrasKey.clipSpec) != nil { add("soft_clip", id) }
        }
        for name in extra where !name.isEmpty { add(name, nil) }
        let fallback = semantic.nodes.filter(\.flags.materialFallback)
        if let first = fallback.first, counts["system_material_fallback"] == nil {
            counts["system_material_fallback"] = .init(feature: "system_material_fallback",
                count: UInt32(clamping: fallback.count), sampleCaptureID: first.id)
        }
        return Array(counts.values.sorted { $0.feature.utf8.lexicographicallyPrecedes($1.feature.utf8) }
            .prefix(Self.maxUnsupportedFeatures))
    }
}

private extension Runecap.SemanticFlags {
    var materialFallback: Bool { bits.contains(.materialFallback) }
}
