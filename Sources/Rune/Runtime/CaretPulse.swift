import Foundation
import RuneMotion

/// The caret can span several rectangles, for example a native block
/// caret split at a bidi boundary. A slot belongs to one ordinary paint.
struct CaretPulseSlot {
    var node: Int
    let nodeID: NodeId
    let target: CaretFingerprint
    let started: Double
    let period: Double
    let ink: Color
    let opacity: Float
    let srgb: Bool
    var foldScale: Float
    var rects: [(Int, SIMD4<Float>)]
    var invalidatedKeep: Bool

    func holds(_ instances: [RenderInstance]) -> Bool {
        !rects.isEmpty && rects.allSatisfy { index, rect in
            instances.indices.contains(index) && instances[index].rect == rect &&
                instances[index].params.y == KIND_RECT
        }
    }

    func fill(for alpha: Float) -> SIMD4<Float> {
        let color = premulSIMD4(ink, opacity: opacity * alpha, srgb: srgb)
        return foldScale == 1 ? color : color * foldScale
    }

    func apply(_ fill: SIMD4<Float>, to instances: inout [RenderInstance]) {
        for (index, _) in rects { instances[index].fill = fill }
    }

    func appendIndices(to indices: inout [UInt32]) {
        for (index, _) in rects { indices.append(UInt32(index)) }
    }

    /// If a rectangle moved out of the base pass, the caller must discard
    /// the slot and fall back to a full paint.
    mutating func remap(_ moved: (Int) -> Int?) -> Bool {
        for i in rects.indices {
            guard let next = moved(rects[i].0) else { return false }
            rects[i].0 = next
        }
        return true
    }

    /// Folding a second nontrivial alpha would change the rounding order
    /// relative to the renderer. Let a new paint handle that case.
    mutating func fold(start: Int, opacity: Float) -> Bool {
        guard rects.contains(where: { $0.0 == start + 1 }) else { return true }
        guard rects.count == 1 && (foldScale == 1 || opacity == 1) else { return false }
        rects[0].0 = start
        foldScale *= opacity
        return true
    }
}

extension Runtime {
    /// Validate all inputs before mutating the frame or advancing any clock.
    func planCaretPulse(in frame: borrowing RenderFrame, wall: Double) throws(LoopStepRefusal) -> SIMD4<Float>? {
        guard let slot = cyclePaint.caretPulse else { return nil }
        guard slot.holds(frame.instances) else { throw LoopStepRefusal("a slot moved") }
        guard animSources & AnimSource.caretPulse != 0, caretBlinkEligible, systemCaretBlinkTiming != nil else {
            throw LoopStepRefusal("motion: a pulsing caret (ineligible)")
        }
        if let commands = paintCommands, commands.serial == cyclePaint.serial,
           commands.scrolls.contains(where: { scroll in
               slot.rects.contains { $0.0 >= scroll.start && $0.0 < scroll.end }
           }) {
            throw LoopStepRefusal("motion: a pulsing caret (scroll overlap)")
        }
        let changed = LoopStepRefusal("motion: a pulsing caret (changed)")
        guard flatNodes.indices.contains(slot.node) else { throw changed }
        let node = flatNodes[slot.node]
        guard node.nodeId == slot.nodeID, node.el.caretBlinkEnabled,
              node.el._cold?.caretStyle?.pulse == slot.period else { throw changed }
        if let lens = node.el.handlers.editLens {
            let edit = lens.get(state)
            guard edit.focused, !edit.isComposing, !edit.hasSelection,
                  CaretFingerprint.forInput(node: slot.nodeID, edit: edit) == slot.target else { throw changed }
        } else {
            guard browseFocusPath == node.path, let position = caretBrowsePosition,
                  position.path == node.path, node.el.isSelectable, !position.hasSelection, !node.el.isSecure,
                  CaretFingerprint.forBrowse(node: slot.nodeID, byte: position.byteOffset,
                                             affinity: position.affinity) == slot.target else { throw changed }
        }
        guard let alpha = caretBlinkMachine.peekPulseAlpha(target: slot.target, started: slot.started,
                                                         period: slot.period, now: wall) else {
            throw LoopStepRefusal("motion: a pulsing caret (idle)")
        }
        return slot.fill(for: alpha)
    }

    func applyCaretPulse(_ fill: SIMD4<Float>, wall: Double, frame: inout RenderFrame, patched: inout [UInt32]) {
        guard let slot = cyclePaint.caretPulse else { return }
        slot.apply(fill, to: &frame.instances)
        slot.appendIndices(to: &patched)
        let effects = caretBlinkMachine.step(.pulse(target: slot.target, period: slot.period, now: wall))
        assert(effects.isEmpty)
        if !slot.invalidatedKeep {
            cyclePaint.caretPulse?.invalidatedKeep = true
            invalidateNativeMotionElements()
        }
    }
}
