// examples/lab/src/gfx.rs and gfx/lit.rs
import Rune
import RuneDemoRendering
import RuneFX
import RuneLight

/// The stage marks physical surfaces explicitly. Text, shadows, decoration and
/// extra Swift controls still draw in order without becoming light occluders.
enum LabMaterial: UInt32 {
    case flat, card, chip, button, composer, onCard, thumb, pill, bar, dial
    case record, status, progress, knob, key, body, screen, tile
}

struct LabSurface {
    let material: LabMaterial
    let node: Int
    let instance: RenderInstance
}

/// A layer may follow marked paint or precede it. Marks belong to the
/// stage, so panel and sidebar draws keep their original order.
enum LabNode: UInt32 {
    case glowButton = 2, neon, aura, hotDot, glowText, radar, avatar, live, send, inbox
    case terminals, overload = 14, charged, flames, plasma, deploy, card
    case crt, chroma, skeleton, thinking, aurora, pro

    var mark: UInt32 {
        switch self {
        case .card: LabMark.card
        case .glowText: LabMark.mask
        default: 0x4c430000 | rawValue
        }
    }

    init?(mark: UInt32) {
        switch mark {
        case LabMark.card: self = .card
        case LabMark.mask: self = .glowText
        default:
            guard mark >> 16 == 0x4c43 else { return nil }
            self.init(rawValue: mark & 0xffff)
        }
    }
}

struct LabEffect {
    enum Anchor: Hashable {
        case under(LabNode), over(LabNode), top
    }
    var layer: FxLayer
    var anchor: Anchor
}

enum LabMark {
    static let stage: UInt32 = 0x4c410001
    static let canvas: UInt32 = 0x4c410002
    static let card: UInt32 = 0x4c410003
    static let mask: UInt32 = 0x4c410004

    static func material(_ kind: LabMaterial, node: Int = 0) -> UInt32 {
        0x4c420000 | (kind.rawValue << 8) | UInt32(UInt8(clamping: node))
    }

    static func material(for mark: UInt32) -> LabMaterial? {
        guard mark >> 16 == 0x4c42 else { return nil }
        return LabMaterial(rawValue: (mark >> 8) & 0xff)
    }
}

struct LabLitRun {
    let glyph: Bool
    var range: Range<Int>
}

/// Flatten only the lab's opacity scopes. Keep the marked material and glyph
/// runs in the original order, including a new base run after a text label.
struct LabPaint {
    let source: RenderFrame
    var ui: [RenderInstance] = []
    var lit: [RenderInstance] = []
    var surfaces: [LabSurface] = []
    var node: [RenderInstance] = []
    var mask = false
    var runs: [LabLitRun] = []
    var insertion: Int?
    var positions: [LabEffect.Anchor: Int] = [:]
    var stageFill: SIMD4<Float> = SIMD4(0, 0, 0, 1)

    init(_ source: RenderFrame, scene: LabScene, movingCard: Bool, cardOffsetPx: Vec2 = .zero) throws {
        self.source = source
        var opacity: Float = 1
        var stack: [Float] = []
        for (i, original) in source.instances.enumerated() {
            switch original.params.y {
            case KIND_LAYER:
                stack.append(opacity)
                opacity *= original.fill.w
                continue
            case KIND_LAYER_END:
                guard let previous = stack.popLast() else { throw DemoDrawError.unbalancedLayers }
                opacity = previous
                continue
            default: break
            }
            let q = applyOpacity(original, opacity)
            let mark = i < source.marks.count ? source.marks[i] : 0
            if mark == LabMark.stage, q.params.y == KIND_RECT {
                let straight = q.fill / max(0.0001, q.fill.w)
                stageFill = SIMD4(straight.x, straight.y, straight.z, 1)
            }
            let effectNode = LabNode(mark: mark)
            if let effectNode, positions[.under(effectNode)] == nil {
                positions[.under(effectNode)] = ui.count
            }
            let material = LabMark.material(for: mark)
            if scene.isLit && (mark == LabMark.canvas || material != nil) {
                if let material, q.params.y == KIND_RECT, q.fill.w > 0.001 {
                    surfaces.append(LabSurface(material: material, node: Int(mark & 0xff), instance: q))
                }
                if insertion == nil { insertion = ui.count }
                let glyph = q.params.y == KIND_GLYPH
                let index = lit.count
                if let run = runs.last, run.glyph == glyph {
                    runs[runs.count - 1].range = run.range.lowerBound..<(index + 1)
                } else {
                    runs.append(LabLitRun(glyph: glyph, range: index..<(index + 1)))
                }
                lit.append(q)
            } else if scene == .motion && mark == LabMark.card {
                if movingCard {
                    node.append(q)
                } else {
                    var posed = q
                    posed.rect.x += cardOffsetPx.x
                    posed.rect.y += cardOffsetPx.y
                    ui.append(posed)
                }
            } else if (scene == .glow && effectNode == .glowText)
                        || (scene == .extras && (effectNode == .skeleton || effectNode == .thinking)) {
                node.append(q)
                mask = true
                ui.append(q)
            } else {
                ui.append(q)
            }
            if let effectNode { positions[.over(effectNode)] = ui.count }
            if effectNode != nil || mark == LabMark.canvas { positions[.top] = ui.count }
        }
        guard stack.isEmpty else { throw DemoDrawError.unbalancedLayers }
    }

    /// Swift's stable sort retains layer order at a shared insertion point.
    func ordered(_ effects: [LabEffect]) -> [(at: Int, layer: FxLayer)] {
        effects.compactMap { effect -> (at: Int, layer: FxLayer)? in
            guard let at = positions[effect.anchor], effect.layer.source == nil || !node.isEmpty else { return nil }
            return (at, effect.layer)
        }.sorted { $0.at < $1.at }
    }

    func paint(_ instances: [RenderInstance]) -> ScaledPaint {
        var frame = source
        frame.instances = instances
        frame.marks = []
        return ScaledPaint(frame: frame, scale: 1)
    }
}

extension DemoPasses {
    func draw(_ plan: LabPaint, scale: Float, clip: SIMD4<Float>,
              lighting: LightScene?, effects: [LabEffect]) throws {
        let main = plan.paint(plan.ui)
        let ordered = plan.ordered(effects)
        var cursor = plan.insertion ?? ordered.first?.at ?? plan.ui.count
        try paint(main, range: 0..<cursor, to: .scene, load: .clear(plan.source.clearColor))
        if let lighting, !plan.lit.isEmpty {
            let inputs = plan.paint(plan.lit)
            let firstGlyph = plan.runs.firstIndex(where: { $0.glyph }) ?? plan.runs.count
            let lastBase = plan.runs.lastIndex(where: { !$0.glyph }) ?? -1
            let lower = firstGlyph < plan.runs.count ? plan.runs[firstGlyph].range.lowerBound : plan.lit.count
            var base = DemoPlane.base, text = DemoPlane.text, spare = DemoPlane.spare
            try paint(inputs, range: 0..<lower, to: base, load: .clear(plan.stageFill))
            if firstGlyph < lastBase {
                try paint(inputs, range: 0..<0, to: text, load: .clear(.zero))
                for index in firstGlyph...lastBase {
                    let run = plan.runs[index]
                    try paint(inputs, range: run.range, to: .run, load: .clear(.zero))
                    // Top ink adds to its own layer and occludes the other
                    // layer, attenuating both RGB and alpha there.
                    try combine(run.glyph ? .erase : .over, .run, base, to: spare, clip: NO_CLIP)
                    swap(&base, &spare)
                    try combine(run.glyph ? .over : .erase, .run, text, to: spare, clip: NO_CLIP)
                    swap(&text, &spare)
                }
                try combine(.normalize, base, base, to: spare, clip: NO_CLIP)
                swap(&base, &spare)
                if lastBase + 1 < plan.runs.count {
                    try paint(inputs, range: plan.runs[lastBase + 1].range, to: text, load: .load)
                }
            } else {
                try paint(inputs, range: lower..<plan.lit.count, to: text, load: .clear(.zero))
            }
            try light(lighting, base: base, text: text, to: .run)
            // Lab's fs_blit interprets the SDR light result as sRGB when it
            // enters the linear scene. Ordinary backdrop copies stay linear.
            try combine(.lit, .run, .run, to: .scene, clip: clip)
        }
        if !ordered.isEmpty {
            if !plan.node.isEmpty {
                try paint(plan.paint(plan.node), range: plan.node.indices, to: .run, load: .clear(.zero))
            }
            try self.effects(ordered.map(\.layer), scale: scale, clip: clip,
                             hasSource: !plan.node.isEmpty, mask: plan.mask, blurBackdrop: true) { index in
                let end = ordered[index].at
                if end > cursor {
                    try paint(main, range: cursor..<end, to: .scene, load: .load)
                    cursor = end
                }
            }
        }
        if cursor < plan.ui.count {
            try paint(main, range: cursor..<plan.ui.count, to: .scene, load: .load)
        }
        try combine(.resolve, .scene, .scene, to: .output, clip: NO_CLIP)
    }
}
