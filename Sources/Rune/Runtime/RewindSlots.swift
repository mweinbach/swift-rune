// crates/rune/src/runtime/motion/rewind.rs and runtime/paint/cycle/step.rs
import RuneMotion

/// Reuse only the sparse working set. The full tape remains under the
/// recorder's own lock and may be shared by multiple windows.
final class RewindSlotBuffer {
    var changed: [Int] = []
    var samples: [(RewindStableKey, RewindTape.Quantized, Bool)] = []
    var absent: [RewindStableKey] = []

    func clear() {
        changed.removeAll(keepingCapacity: true)
        samples.removeAll(keepingCapacity: true)
        absent.removeAll(keepingCapacity: true)
    }

    var retainedBytes: Int {
        PaintKeep.bytes(changed) + PaintKeep.bytes(samples) + PaintKeep.bytes(absent)
    }

    func trimUnused() {
        PaintKeep.trimLive(&changed)
        PaintKeep.trimLive(&samples)
        PaintKeep.trimLive(&absent)
    }
}

extension Runtime {
    /// Both recording paths use the same clip and blur margin. If a slide
    /// enters or leaves it, membership changes require a full sample.
    func rewindQuantized(_ info: ElementInfo, node: FlatNode?, window: MotionRect) -> RewindTape.Quantized? {
        guard info.traceName != nil || info.key != nil, let hit = hitGeometryByPath[info.path] else { return nil }
        let r = info.rect
        let rect = MotionRect.fromXYWH(r[0], r[1], r[2], r[3])
        let clip = hit.parentScreenClip.map { intersectRects($0, window) } ?? window
        let effect = node?.el.runtimeExtra(RenderExtrasKey.effectSpec) as? RenderEffectSpec
        let margin = 2 / max(0.5, pixelScale) + info.blur * 3 + (effect?.bleed ?? 0) * info.scale
        guard clip.width > 0, clip.height > 0,
              rect.right >= clip.left - margin, rect.left <= clip.right + margin,
              rect.bottom >= clip.top - margin, rect.top <= clip.bottom + margin else { return nil }
        return RewindTape.quantize(xywh: SIMD4(r[0], r[1], r[2], r[3]), opacity: info.opacity)
    }

    func rewindTagged(_ index: Int) -> Bool {
        let el = flatNodes[index].el
        return el.keyId != nil || el.traceNameValue != nil
    }

    /// Multiplying by a recovered non-unit scale can put the last bit on
    /// the opposite side of a thousandth rounding boundary. Such slots must
    /// take ordinary paint while the tape is active.
    func rewindExact(_ reports: [OpacitySlot.Report], inherited: Float) -> Bool {
        guard inherited == 1 else { return false }
        for report in reports where report.scale != 1 {
            guard let index = nodeByPath[report.path], !rewindTagged(index) else { return false }
        }
        return true
    }

    var rewindHasInexactCycle: Bool {
        for slot in cyclePaint.slots {
            if let patch = slot.patch {
                if patch.keyed && !rewindExact(patch.reports, inherited: slot.opacityScale) { return true }
            } else if slot.opacityScale != 1 {
                guard let index = nodeByPath[slot.path], !rewindTagged(index) else { return true }
            }
        }
        return false
    }

    var rewindHasInexactSlide: Bool {
        for slot in cyclePaint.slides where slot.patch.counter != nil {
            guard flatNodes.indices.contains(slot.patch.root) else { return true }
            let root = flatNodes[slot.patch.root]
            guard scene.exactRect(root.nodeId) != nil, root.el.liveBindings.isEmpty,
                  !root.el.isScreenBox, !root.screenScale.screenText else { return true }
        }
        return false
    }

    func recordRewindSlots(_ opacity: OpacityPlan, at time: Double) {
        guard let recorder = rewindRecorder, !recorder.isPaused else { return }
        let buffer = paintCommands?.rewindSlots ?? RewindSlotBuffer()
        if paintCommands?.rewindSlots == nil { paintCommands?.rewindSlots = buffer }
        buffer.clear()

        for slot in cyclePaint.slots {
            if let patch = slot.patch {
                if patch.keyed { buffer.changed.append(contentsOf: patch.reports.lazy.map(\.element)) }
            } else if let i = nodeByPath[slot.path], rewindTagged(i) {
                buffer.changed.append(slot.element)
            }
        }
        for slot in cyclePaint.slides {
            for report in slot.patch.reports where rewindTagged(report.index) {
                buffer.changed.append(report.element)
            }
        }
        if let commands = paintCommands {
            for update in opacity.updates {
                let slot = commands.opacity[update.slot]
                if slot.keyed { buffer.changed.append(contentsOf: slot.reports.lazy.map(\.element)) }
            }
        }

        let recorded: Bool
        if buffer.changed.isEmpty {
            recorded = recorder.recordUnchanged(writerID: runtimeId, at: time, viewport: viewport)
        } else {
            let window = MotionRect.fromXYWH(0, 0, viewport.x, viewport.y)
            // Slot reports refer to mounted nodes. Resolve the generation once,
            // then read the inherited flag only if a secure branch exists.
            let protected = inputCandidates(\.secureNodes)
            let current = protected.stored != nil
            buffer.changed.sort()
            var prior: Int?
            for i in buffer.changed where i != prior {
                prior = i
                guard let path = reportedPath(at: i), let index = nodeByPath[path] else {
                    captureRewindFrame(at: time)
                    return
                }
                guard rewindTagged(index) else { continue }
                let node = flatNodes[index]
                let info = reportedElement(at: i)
                let key = RewindStableKey.forPath(path, nodeID: node.nodeId.rawValue)
                if let q = rewindQuantized(info, node: node, window: window) {
                    let secure = info.secure || (current
                        ? !protected.isEmpty && node.isInSecureSubtree
                        : secureInspectionNode(index))
                    buffer.samples.append((key, q, secure))
                } else {
                    buffer.absent.append(key)
                }
            }
            recorded = recorder.recordStableSlotDeltas(writerID: runtimeId, at: time, viewport: viewport,
                                                 deltas: buffer.samples, absent: buffer.absent)
        }
        // Another window can acquire the recorder after eligibility was
        // checked. Preserve this frame by taking a new writer baseline.
        if !recorded { captureRewindFrame(at: time) }
    }
}
