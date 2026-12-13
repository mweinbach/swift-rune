// crates/rune/src/runtime/paint/{keep,cycle/fast}.rs
import RuneMotion

/// Commands retained between native paints. A fresh raster for comparison
/// never becomes the source for a subsequent in-place update.
final class NativePaintCommands {
    let boxes = BoxCommandKeep()
    var serial: UInt64 = 0
    var opacity: [OpacitySlot] = []
    var scrolls: [ScrollSlot] = []
    var hostFrame: RenderFrame?
    // Either the CPU window or the GPU renderer that owns the baseline.
    weak var hostRenderer: AnyObject?
    var slideAnchors: [NodeId: SlideAnchor] = [:]
    var visibleLoops: [NodeId] = []
    private var anchorCommit = -1
    let pixels = PixelCommandKeep()
    var rewindSlots: RewindSlotBuffer?
    let shapes = ShapeCommandKeep()
    var scrollMasks: [NodeId: ScrollGlyphPhases] = [:]

    /// The command samples are captured after folding. Keep a child track
    /// attached to its own material when its enclosing marker disappears.
    func layerFolded(at start: Int) {
        for i in opacity.indices.reversed() {
            let range = opacity[i].range
            guard range.lowerBound > start else { break }
            opacity[i].range = (range.lowerBound - 1)..<(range.upperBound - 1)
        }
    }

    /// Only storage travels across paints. IDs, snap origins, phase masks
    /// and eligibility checks always belong to this viewport and this paint.
    struct ScrollStorage {
        var reports: [ScrollSlot.Report]
        var commands: [RenderInstance]
    }
    var scrollPool: [ScrollStorage] = []

    func recycle(_ slot: inout ScrollSlot) {
        guard slot.reports.capacity > 0 || slot.commands.capacity > 0 else { return }
        slot.reports.removeAll(keepingCapacity: true)
        slot.commands.removeAll(keepingCapacity: true)
        scrollPool.append(ScrollStorage(reports: slot.reports, commands: slot.commands))
        slot.reports = []
        slot.commands = []
    }

    func takeScrollStorage(_ slot: inout ScrollSlot) {
        guard var pool = scrollPool.popLast() else { return }
        swap(&slot.reports, &pool.reports)
        swap(&slot.commands, &pool.commands)
    }

    func begin(commit: Int, serial: UInt64) {
        hostFrame = nil
        hostRenderer = nil
        scrollMasks.removeAll(keepingCapacity: true)
        if commit == anchorCommit {
            for slot in scrolls where slot.glyphPhases != nil && scrollMasks.count < 16 {
                scrollMasks[slot.id] = slot.glyphPhases
            }
        }
        while var slot = scrolls.popLast() { recycle(&slot) }
        visibleLoops.removeAll(keepingCapacity: true)
        if anchorCommit != commit {
            slideAnchors.removeAll(keepingCapacity: true)
            anchorCommit = commit
        }
        boxes.begin(commit: commit)
        pixels.begin()
        shapes.begin()
        self.serial = serial
        opacity.removeAll(keepingCapacity: opacity.capacity / 4 <= max(16, opacity.count))
    }
}

/// One painted opacity source. The material records straight colors, since
/// unpremultiplying the previous draw would accumulate a rounding error.
struct OpacitySlot {
    enum Source {
        case scene
        case spring(NodeId)
        case tween(UInt64)
    }
    enum Material {
        case layer
        case box(Color, Color, plain: Bool)
        case text(Color, FontSmoothing, TextSystem)
    }
    struct Report {
        var element: Int
        var id: NodeId
        var path: String
        var scale: Float
        var shown: Bool
    }

    let node: NodeId
    let source: Source
    let material: Material
    let element: Int
    var range: Range<Int>
    let inherited: Float
    let layer: Float
    let alpha: Float
    let srgb: Bool
    var value: Float
    var expected: [RenderInstance] = []
    var reports: [Report] = []
    var keyed = false

    func accepts(_ v: Float) -> Bool {
        guard v.isFinite, v > 0.0011, v <= 1 else { return false }
        let effective = (inherited * v).clamped(to: 0...1) * layer
        guard effective > 0.0011 else { return false }
        switch material {
        case .layer:
            // When opacity reaches one the ordinary painter can remove
            // the layer marker, moving every slot that follows it.
            guard v < 1 else { return false }
        case .text, .box:
            guard (effective * alpha).clamped(to: 0...1) > 0.0011 else { return false }
        }
        for report in reports {
            let actual = v * report.scale
            if report.shown ? actual <= 0.0011 : actual > 0.0009 { return false }
        }
        return true
    }

    func render(_ command: inout RenderInstance, at v: Float) -> Bool {
        let base = ((inherited * v).clamped(to: 0...1) * layer).clamped(to: 0...1)
        let opacity = (base * alpha).clamped(to: 0...1)
        switch material {
        case .layer:
            guard command.params.y == KIND_LAYER else { return false }
            command.fill.w = base
        case .box(let fill, let border, let plain):
            guard command.params.y == KIND_RECT else { return false }
            command.params.w = opacity
            command.fill = plain ? plainFill(fill, opacity: opacity, srgb: srgb)
                                 : premulSIMD4(fill, opacity: opacity, srgb: srgb)
            command.border = command.params.x > 0 ? premulSIMD4(border, opacity: opacity, srgb: srgb) : .zero
        case .text(let color, let smoothing, let text):
            guard command.params.y == KIND_GLYPH else { return false }
            command.fill = premulSIMD4(color, opacity: opacity, srgb: srgb)
            // Coverage uses premultiplied luminance. Multiplying and dividing
            // by the new alpha can move the exponent by a float ulp.
            command.params.w = text.coverageExponent(command.fill, mode: smoothing, srgbBlend: srgb)
        }
        return true
    }

    /// Validate after layer folding, mask UV conversion, and all draw
    /// fixups. Only retain commands we can reproduce at the current pose.
    mutating func capture(_ commands: [RenderInstance]) -> Bool {
        guard !range.isEmpty, range.upperBound <= commands.count, accepts(value) else { return false }
        for i in range {
            var sample = commands[i]
            guard render(&sample, at: value), sample == commands[i] else { return false }
        }
        expected = Array(commands[range])
        return true
    }

    func holds(_ commands: [RenderInstance]) -> Bool {
        range.upperBound <= commands.count && commands[range].elementsEqual(expected)
    }

    mutating func apply(_ v: Float, to frame: inout RenderFrame, changed: inout [UInt32]) {
        value = v
        for index in range {
            _ = render(&frame.instances[index], at: v)
            expected[index - range.lowerBound] = frame.instances[index]
            changed.append(UInt32(index))
        }
    }
}

extension Runtime {
    func recordOpacity(_ commands: NativePaintCommands, node: borrowing FlatNode, element: Int,
                       parentOpacity: Float, ownOpacity: Float, layer: Bool, leaf: Bool,
                       start: Int, end: Int, fill: Color, border: Color?, label: (Color, FontSmoothing)?) {
        let id = node.nodeId
        let el = node.el
        let source: OpacitySlot.Source
        let raw: Float
        if el.liveBindings.isEmpty {
            guard scene.store.isAnimating(id, Props.OPACITY),
                  let sample = scene.store.get(id, Props.OPACITY) else { return }
            source = .scene
            raw = sample
        } else {
            guard el.liveBindings.count == 1, let binding = el.liveBindings.first, binding.target == .opacity,
                  !scene.store.isAnimating(id, Props.OPACITY) else { return }
            let track = LiveKey(path: node.path, target: .opacity).id
            guard let sample = liveStore.get(track, Props.OPACITY) else { return }
            if binding.source.linearSpec != nil && binding.enter == nil && binding.leave == nil {
                source = .tween(binding.source.id)
            } else if liveStore.isAnimating(track, Props.OPACITY) {
                source = .spring(track)
            } else { return }
            raw = sample
        }
        guard ownOpacity == raw.clamped(to: 0...1), ownOpacity > 0.0011,
              scene.presented(id)?.phase == .present, !el.isRaised,
              el.loopingSpec == nil, el.dotCycleSpec == nil, el.groupOpacity == nil,
              el.runtimeExtra("systemMaterial") == nil, el.elementShader == nil,
              !el.hasEditLens, el.surfacePayload == nil, el.backdropBlur == 0,
              !node.isSticky, !el.isSecure, el.blendMode == .normal else { return }

        let material: OpacitySlot.Material
        if layer {
            guard ownOpacity < 1 else { return }
            material = .layer
        } else {
            guard leaf, start < end, el.shadows.isEmpty, el.shapes.isEmpty, el.gradient == nil,
                  el.iconPayload == nil, el.imagePayload == nil, el.pixelsPayload == nil,
                  el.elOutline == nil, el.mask == nil, el.liveText == nil, el._cold?.isHairline != true else { return }
            if let label {
                guard el.richSpans == nil, el.plainText != nil, !el.hasGlyphEffects,
                      !hasActiveTextLinks(el), !el.isSelectable, el.textReveal < 0 else { return }
                material = .text(label.0, label.1, textSystem)
            } else {
                guard end == start + 1, el.plainText == nil, el.richSpans == nil else { return }
                material = .box(fill, border ?? el.borderColor, plain: el.borderWidth == 0 && el.borderSides == nil)
            }
        }
        commands.opacity.append(OpacitySlot(
            node: id, source: source, material: material, element: element,
            range: start..<(layer ? start + 1 : end), inherited: parentOpacity,
            layer: el.elLayerOpacity, alpha: el.elPaintAlpha, srgb: srgbBlend, value: ownOpacity))
    }

    /// Record report and hit-test opacity separately from paint opacity.
    /// An isolated layer resets opacity for drawing its children, while a
    /// child's input threshold still follows the whole ancestor chain.
    func finishOpacitySlots(_ commands: NativePaintCommands, instances: [RenderInstance], elements: [PaintedElement]) {
        guard !commands.opacity.isEmpty else { return }
        var accepted = 0
        for var slot in commands.opacity {
            let start = slot.element
            guard elements.indices.contains(start), !elements[start].exiting,
                  flatNodes.indices.contains(elements[start].slot),
                  flatNodes[elements[start].slot].nodeId == slot.node,
                  slot.capture(instances) else { continue }
            var index = start
            var valid = true
            while index < elements.count {
                let report = elements[index]
                if index != start && (report.parentIndex ?? -1) < start { break }
                guard flatNodes.indices.contains(report.slot), !report.exiting else { valid = false; break }
                let node = flatNodes[report.slot]
                let ratio = report.opacity / slot.value
                guard ratio.isFinite, ratio * slot.value == report.opacity,
                      !node.el.isRaised, node.el._cold?.nativeView == nil,
                      node.el.runtimeExtra("systemMaterial") == nil, node.el.surfacePayload == nil,
                      index == start || node.el.loopingSpec == nil else { valid = false; break }
                slot.keyed = slot.keyed || node.el.keyId != nil || node.el.traceNameValue != nil
                slot.reports.append(.init(element: index, id: node.nodeId, path: node.path,
                                          scale: ratio, shown: report.opacity > 0.001))
                index += 1
            }
            guard valid, slot.accepts(slot.value) else { continue }
            commands.opacity[accepted] = slot
            accepted += 1
        }
        commands.opacity.removeLast(commands.opacity.count - accepted)
    }
}
