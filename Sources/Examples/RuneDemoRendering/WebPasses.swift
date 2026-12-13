// The browser owns the GPU device. Keep scene construction, packing, culling,
// sim clocks and draw order in the very same Swift code used on desktop.
import Rune
import RuneFX
import RuneLight
#if os(WASI)
import Foundation
#endif

extension App {
    /// Select a registered demo on the web without enabling desktop developer
    /// flags in production reactors. Preserve the regular host for every other launch.
    @MainActor
    package func runDemo() throws {
        #if os(WASI)
        if let url = WebApp.currentURL(),
           let name = URLComponents(string: url)?.queryItems?.first(where: { $0.name == "scene" })?.value,
           scenes[name] != nil {
            var options = ToolingArgs()
            options.sceneName = name
            try WebApp.run(self, parsed: options)
            return
        }
        #endif
        try run()
    }
}

/// Word protocol consumed synchronously by rune-webgpu-demo.mjs. The frame
/// header and each record carry their length so a truncated frame, or a web
/// host from an incompatible build, can't turn into an unbounded upload.
package final class DemoWebPasses: DemoPasses {
    private enum Op: UInt32 {
        case paint = 1, combine, light, simulate, prepare, effect
    }

    private let viewport: SIMD2<UInt32>
    private let simulation: FireSim?
    private(set) var effectsDrawn: UInt32 = 0
    package private(set) var words: [UInt32]

    package init(viewport: SIMD2<UInt32>, simulation: FireSim?, inline: Bool = false) {
        self.viewport = viewport
        self.simulation = simulation
        words = [5, 0x314d4452, inline ? 1 : 0, viewport.x, viewport.y] // RDM1
    }

    private func record(_ op: Op, _ body: () -> Void) {
        words.append(op.rawValue)
        let length = words.count
        words.append(0)
        body()
        words[length] = UInt32(words.count - length - 1)
        words[0] = UInt32(words.count)
    }

    // All payloads are arrays of 32-bit lanes, including packed clip words.
    // Copy the original bits, which need not be finite IEEE float values.
    private func append<T>(_ value: T, words count: Int) {
        precondition(MemoryLayout<T>.size == count * 4)
        withUnsafeBytes(of: value) { bytes in
            bytes.withMemoryRebound(to: UInt32.self) { words.append(contentsOf: $0) }
        }
    }

    private func append<T>(_ values: ArraySlice<T>, stride: Int) {
        precondition(MemoryLayout<T>.stride == 4 * stride)
        values.withUnsafeBytes { bytes in
            bytes.withMemoryRebound(to: UInt32.self) { words.append(contentsOf: $0) }
        }
    }

    package func paint(_ commands: ScaledPaint, range: Range<Int>, to dst: DemoPlane, load: ScaledTargetLoad) throws {
        let instances = commands.frame.instances
        guard range.lowerBound >= 0, range.upperBound <= instances.count else {
            throw DemoDrawError.unbalancedLayers
        }
        record(.paint) {
            words.append(UInt32(dst.rawValue))
            switch load {
            case .load:
                words.append(0)
                append(SIMD4<Float>.zero, words: 4)
            case .clear(let color):
                words.append(1)
                append(color, words: 4)
            }
            append(instances[range], stride: 32)
        }
    }

    package func combine(_ op: DemoCombine, _ source: DemoPlane, _ destination: DemoPlane,
                 to target: DemoPlane, clip: SIMD4<Float>, opacity: Float) {
        record(.combine) {
            words += [UInt32(op.rawValue), UInt32(source.rawValue), UInt32(destination.rawValue),
                      UInt32(target.rawValue), opacity.bitPattern]
            append(clip, words: 4)
        }
    }

    package func light(_ scene: LightScene, base: DemoPlane, text: DemoPlane, to dst: DemoPlane) {
        let frame = LightFrameUniforms.make(scene: scene, viewport: viewport,
                                            format: dst == .output ? .rgba8Unorm : .rgba16Float)
        record(.light) {
            words += [UInt32(base.rawValue), UInt32(text.rawValue), UInt32(dst.rawValue)]
            append(frame, words: 36)
            append(scene.prims[...], stride: 24)
            append(scene.lights.prefix(Int(frame.counts.y)), stride: 16)
        }
    }

    package func glass(_ panes: [Glass], lights: [GlassLight], settings: GlassSettings,
               backdrop: DemoPlane, to dst: DemoPlane) throws {
        // Only the native Site Scenes PNG exporter uses the slab renderer.
        throw DemoDrawError.missingTarget
    }

    private func prepare(_ layers: [FxLayer], slots: [FxSlot], scale: Float, options: FxOptions,
                         hasSource: Bool, mask: Bool) -> FxRenderPassGraph {
        let graph = FxRenderPassGraph.build(viewport: viewport, scale: scale, layers: layers,
                                            slots: slots, srgbBlend: options.srgbBlend, fireSim: simulation)
        effectsDrawn += graph.stats.drawn
        simulation?.recordPlans { id, plan in
            record(.simulate) {
                words += [UInt32(truncatingIfNeeded: id), plan.start.isReset ? 1 : 0, UInt32(FireSim.jacobiIterations)]
                append(plan.uniform, words: 24)
                for k in 0..<plan.steps { words.append(plan.time(atStep: k).bitPattern) }
            }
        }
        let live = simulation?.activeGridIDs.sorted() ?? []
        record(.prepare) {
            let flags: UInt32 = (mask ? 1 : 0) | (hasSource ? 2 : 0)
                | (options.dither ? 4 : 0) | (options.srgbBlend ? 8 : 0)
            words += [graph.stats.drawn, flags, UInt32(graph.tableData.count), UInt32(live.count)]
            for id in live { words.append(UInt32(truncatingIfNeeded: id)) }
            append(graph.instances[...], stride: 64)
            append(graph.tableData[...], stride: 4)
        }
        return graph
    }

    private func draw(_ layer: FxPreparedLayer, at slot: UInt32, blur: Bool) {
        let grid = layer.fireSimGrid.flatMap { simulation?.gridID(at: $0) }
        var flags: UInt32 = 0
        if layer.needsBackdrop { flags |= 1 }
        if layer.backdropSrgb { flags |= 2 }
        if layer.blend == .screen { flags |= 4 }
        if layer.sourceSlot != nil { flags |= 8 }
        if grid != nil { flags |= 16 }
        record(.effect) {
            words += [slot, layer.instanceIndex, UInt32(layer.kind.rawValue), flags,
                      UInt32(truncatingIfNeeded: grid ?? 0), blur ? layer.blurPx.bitPattern : 0]
        }
    }

    package func effects(_ layers: [FxLayer], scale: Float, clip: SIMD4<Float>, hasSource: Bool, mask: Bool,
                 blurBackdrop: Bool, before: (Int) throws -> Void) rethrows {
        let slots = Array(repeating: FxSlot(scale: scale, clip: clip), count: layers.count)
        let graph = prepare(layers, slots: slots, scale: scale, options: FxOptions(),
                            hasSource: hasSource, mask: mask)
        var next = 0
        for index in layers.indices {
            // Even culled layers may have ordinary UI waiting before them.
            try before(index)
            guard next < graph.prepared.count, graph.prepared[next].layerIndex == index else { continue }
            draw(graph.prepared[next], at: UInt32(index), blur: blurBackdrop)
            next += 1
        }
    }

    package func inlineEffects(_ layers: [FxLayer], slots: [FxSlot], indices: [UInt32: Int], options: FxOptions) {
        let graph = prepare(layers, slots: slots, scale: 1, options: options, hasSource: false, mask: false)
        let byLayer = Dictionary(uniqueKeysWithValues: indices.map { ($0.value, $0.key) })
        for layer in graph.prepared {
            if let slot = byLayer[layer.layerIndex] { draw(layer, at: slot, blur: true) }
        }
    }
}

#if os(WASI)
/// A WASI reactor draws synchronously on its own JS thread. A new request
/// clears the previous packet before entering Swift, even when a compositor
/// skips the draw. The host reads this address only until the next request.
private final class DemoWebStream {
    var enabled = false
    var count = 0
    var storage = UnsafeMutableBufferPointer<UInt32>(start: nil, count: 0)
    var generation = 0

    func publish(_ words: [UInt32]) {
        if storage.count < words.count {
            storage.deallocate()
            storage = .allocate(capacity: words.count)
        }
        words.withUnsafeBufferPointer { source in
            storage.baseAddress!.update(from: source.baseAddress!, count: source.count)
        }
        count = words.count
    }
}

private nonisolated(unsafe) let demoStream = DemoWebStream()

@_cdecl("rune_demo_frame")
public func runeDemoFrame(_ command: Int32) -> Int32 {
    if command == 2 {
        return demoStream.count > 0 ? Int32(truncatingIfNeeded: Int(bitPattern: demoStream.storage.baseAddress)) : 0
    }
    demoStream.count = 0
    demoStream.enabled = command == 1
    if command == 0 {
        demoStream.generation &+= 1
        demoStream.storage.deallocate()
        demoStream.storage = UnsafeMutableBufferPointer(start: nil, count: 0)
    }
    return 0
}

/// Per compositor, so changing scenes/devices cannot accidentally reuse
/// stale simulation textures from an earlier browser renderer.
package final class DemoWebRenderer {
    package private(set) var deviceKey: DeviceKey?
    package private(set) var effectsDrawn: UInt32 = 0
    package private(set) var rebuilt = false
    private var generation = -1
    private var viewport = SIMD2<UInt32>.zero
    private var simulation: FireSim?

    package init() {}

    package func release() {
        simulation = nil
        deviceKey = nil
    }

    package func draw<State>(_ frame: CompositorFrame<State>, fireSimulation: Bool, inline: Bool = false,
                             body: (DemoWebPasses) throws -> Void) rethrows {
        effectsDrawn = 0
        if demoStream.enabled {
            let pixels = SIMD2(UInt32(frame.pixelSize.width), UInt32(frame.pixelSize.height))
            let newDevice = generation != demoStream.generation || deviceKey != frame.deviceKey
            rebuilt = newDevice || viewport != pixels
            if newDevice {
                simulation = fireSimulation ? FireSim() : nil
                generation = demoStream.generation
                deviceKey = frame.deviceKey
            }
            viewport = pixels
            let passes = DemoWebPasses(viewport: pixels, simulation: simulation, inline: inline)
            try body(passes)
            demoStream.publish(passes.words)
            effectsDrawn = passes.effectsDrawn
        }
        // Request the UI texture/atlas packet as well. WebGPU consumes it
        // with this graph, other browser backends can present it directly.
        frame.drawUI()
    }
}
#endif
