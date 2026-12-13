import Foundation
import RuneMotion

/// One pass, held only for an explicit snapshot request. Late focus, layout
/// and scroll adjustments may cause a second pass. Only the final one leaves
/// the runtime, just like the reference renderer.
internal final class FramePaintRecorder {
    struct Context {
        var parent: NodeId?
        var replay: [PaintCommand] = []
        var brightness: Float = 1
        var matrix: InheritedColorMatrix?
    }

    private var owners: [PaintElementKey] = []
    private(set) var contexts: [NodeId: Context] = [:]
    private(set) var depth = 0
    private(set) var commands: [PaintCommand] = []
    private(set) var diagnostics: [UnsupportedPaint] = []
    var materialFallbacks = Set<UInt64>()
    var maskedExactRects: [NodeId: MotionRect] = [:]
    /// Each label consumes the active link paint resolved by the regular hit-test pass.
    var linkEffects: [(Range<Int>, LinkPaint)] = []

    func begin() {
        materialFallbacks.removeAll(keepingCapacity: true)
        linkEffects.removeAll(keepingCapacity: true)
        owners.removeAll(keepingCapacity: true)
        contexts.removeAll(keepingCapacity: true)
        commands.removeAll(keepingCapacity: true)
        diagnostics.removeAll(keepingCapacity: true)
        depth = 0
    }

    func owner(_ path: String, exiting: Bool) -> Int {
        let token = owners.count
        owners.append(PaintElementKey(path: path, exiting: exiting))
        return token
    }

    func context(_ id: NodeId?) -> Context {
        id.flatMap { contexts[$0] } ?? Context()
    }

    func record(_ context: Context, for id: NodeId) { contexts[id] = context }

    /// Raised descendants are emitted after the surrounding tree. Repeat the
    /// authored transforms and clips in the same outer-to-inner order.
    func reopen(_ parent: NodeId?, unclipped: Bool) {
        var chain = [NodeId]()
        var cursor = parent
        while let id = cursor, let ancestor = contexts[id], chain.count < contexts.count {
            chain.append(id)
            cursor = ancestor.parent
        }
        for id in chain.reversed() {
            for op in contexts[id]?.replay ?? [] {
                if unclipped, case .pushClip = op { continue }
                push(op)
            }
        }
    }

    func push(_ command: PaintCommand) {
        commands.append(command)
        depth += 1
    }

    func append(_ command: PaintCommand) { commands.append(command) }

    func fill(owner: Int?, key: String?, role: String, shape: RoundedBox, color: Color,
              line: Int? = nil, decoration: DecorationStyle? = nil) {
        guard shape.rect.z > 0, shape.rect.w > 0, color.a > 0.0005 else { return }
        append(.fill(PaintFill(elementIndex: owner, key: key, role: role, shape: shape,
                               color: color, textLineIndex: line, decorationStyle: decoration)))
    }

    /// Only fills in the current transform, clip and opacity scope share
    /// coordinates. Skip complete child scopes while searching older lines.
    func trimSelection(_ rect: inout SIMD4<Float>, role: String, color: Color) {
        var closed = 0
        for command in commands.reversed() {
            guard rect.w > 0 else { return }
            switch command {
            case .pop: closed += 1
            case .pushClip, .pushTransform, .pushOpacityGroup:
                guard closed > 0 else { return }
                closed -= 1
            case .fill(let fill) where closed == 0 && fill.role == role && fill.color == color:
                SelectionRectIndices.trim(&rect, against: fill.shape.rect)
            default: break
            }
        }
    }

    func pop(to target: Int) {
        while depth > max(0, target) {
            switch commands.last {
            case .pushClip, .pushTransform, .pushOpacityGroup:
                commands.removeLast()
            default:
                commands.append(.pop)
            }
            depth -= 1
        }
    }

    func warn(_ feature: String, _ key: String?) {
        diagnostics.append(.init(feature: feature, elementKey: key))
    }

    func publish(_ indices: [PaintElementKey: Int]) {
        pop(to: 0)
        let remapped = owners.map { indices[$0] }
        for i in commands.indices {
            guard let token = commands[i].elementIndex else { continue }
            if remapped[token] != token { commands[i].remap(to: remapped[token]) }
        }
    }
}

/// Colors are adjusted on the leaf, before compositing a surrounding
/// opacity group. Untinted pixel images and color icons cannot represent
/// the adjusted ink and report a diagnostic instead.
internal struct SnapshotInk {
    var opacity: Float
    var brightness: Float
    var srgb: Bool
    var matrix: InheritedColorMatrix?

    func callAsFunction(_ value: Color) -> Color {
        var c = value.scaleAlpha(opacity)
        if brightness != 1 {
            if srgb {
                c = c.brightness(brightness)
            } else {
                c.r = min(1, max(0, c.r * brightness))
                c.g = min(1, max(0, c.g * brightness))
                c.b = min(1, max(0, c.b * brightness))
            }
        }
        return matrix?.matrix.apply(c) ?? c
    }

    func media(_ tint: Color?, recorder: FramePaintRecorder, key: String?) -> Color? {
        if let tint { return self(tint) }
        if brightness != 1 { recorder.warn("brightness", key) }
        if matrix != nil { recorder.warn("color_matrix", key) }
        return nil
    }
}

extension Runtime {
    /// Advances the same timers, input, layout, motion and presentation
    /// state as frame(at:), returning the semantic commands before textures
    /// or GPU instances are produced.
    public func frameSnapshot(at now: Double) -> SnapshotFrame {
        let recorder = FramePaintRecorder()
        let previous = snapshotRecorder
        snapshotRecorder = recorder
        defer {
            snapshotRecorder = previous
            retainedFrameReady = false
            retainedFrame = nil
        }
        _ = frame(at: now)
        let output = maskedSnapshot(at: now, preserving: recorder) ?? recorder
        return SnapshotFrame(animating: isAnimating, snapshot: FrameSnapshot(
            viewport: viewport, deviceScale: pixelScale, clearColor: clearColor,
            srgbBlend: srgbBlend, commands: output.commands, diagnostics: output.diagnostics
        ))
    }

    public func frameSnapshot(_ now: Double) -> SnapshotFrame { frameSnapshot(at: now) }
}
