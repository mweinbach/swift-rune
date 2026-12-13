import Foundation
import Testing
@testable import Rune
import RuneKit
import RuneKitGalleryScene
import OpenCodeTheme

// examples/kit-gallery/src/layer_timing.rs. The original experiment predates
// upstream #208, which restored group opacity for overlapping controls. Keep
// the flattened reference distinct from the current grouped rendering.
@MainActor
@Suite("Kit gallery disabled control layers", .serialized)
struct GalleryLayerTimingTests {
    private func text() -> TextSystem {
        TextSystem(fonts: OpenCodeTheme.fonts, families: OpenCodeTheme.families)
    }

    private func disabledControls() -> Runtime<GalleryState> {
        Runtime(state: GalleryState(), viewport: Vec2(1024, 640), pixelScale: 2,
                systemDark: true, textSystem: text()) { state, _ in
            let k = resolveGalleryKit(state, dark: true)
            var overlays: [El<GalleryState>] = []
            var columns: El<GalleryState> = row().gap(24)
            for id in ["ui-radio--states", "ui-text-input--states", "ui-select--disabled"] {
                var s = state
                s.story = id
                guard let scene = galleryStories.first(where: { $0.id == id }) else {
                    Issue.record("Missing gallery story \(id)")
                    continue
                }
                columns = columns.child(col().w(300).child(scene.render(s, k, &overlays)))
            }
            let segmented = SegmentedControl<GalleryState>(labels: ["List", "Grid", "Board"], selected: 0)
                .segmentState(0, .disabled).segmentState(1, .disabled).segmentState(2, .disabled).build(k)
            return root(col().bg(k.c.page).p(24).gap(24).child(columns).child(segmented), overlays)
        }
    }

    private func legacy(_ frame: RenderFrame) throws -> RenderFrame {
        var stack: [Float] = []
        var opacity: Float = 1
        var result = frame
        result.instances = try frame.instances.compactMap { instance in
            switch instance.params.y {
            case KIND_LAYER:
                stack.append(opacity)
                opacity *= instance.fill.w
                return nil
            case KIND_LAYER_END:
                let previous = stack.popLast()
                opacity = try #require(previous)
                return nil
            default:
                var leaf = instance
                leaf.scaleOpacity(opacity)
                return leaf
            }
        }
        try #require(stack.isEmpty)
        return result
    }

    @Test func disabledControlsKeepGroupOpacityAndLegacyDrawsHaveNoLayers() throws {
        let runtime = disabledControls()
        runtime.frame(at: 0)
        runtime.settleAll()
        let grouped = runtime.renderFrame(at: 0)
        let flat = try legacy(grouped)
        let count = grouped.instances.count { $0.params.y == KIND_LAYER }
        #expect(count > 0)
        #expect(grouped.instances.count == flat.instances.count + 2 * count)
        #expect(!flat.instances.contains { $0.params.y == KIND_LAYER || $0.params.y == KIND_LAYER_END })
        #expect(flat.instances.contains { $0.fill.w > 0 && $0.fill.w < 1 })
    }

    #if canImport(Metal) || ((os(Linux) || os(Windows)) && canImport(CRuneOffscreenGL))
    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_KIT_PIXEL_BASELINE"] != nil))
    func disabledControlsMatchSavedPixels() throws {
        let env = ProcessInfo.processInfo.environment
        let directory = URL(fileURLWithPath: try #require(env["RUNE_KIT_PIXEL_BASELINE"]), isDirectory: true)
        let record = env["RUNE_KIT_RECORD_BASELINE"] != nil
        if record { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let renderer = try OffscreenGPURenderer()
        let stories = [
            "ui-button--all-states", "ui-icon-button--all-states", "ui-radio--states",
            "ui-text-input--states", "ui-textarea--states", "ui-select--disabled",
            "ui-switch--states", "ui-menu--basic", "ui-segmented-control--basic",
        ]
        for dark in [false, true] {
            for scale in [1, 2] {
                for id in stories {
                    try #require(galleryStories.contains { $0.id == id })
                    var state = GalleryState()
                    applyStorySetup(&state, storyId: id)
                    let runtime = Runtime(state: state, viewport: Vec2(1024, 800), pixelScale: Float(scale),
                                          systemDark: dark, textSystem: text(), view: galleryView)
                    runtime.frame(at: 0)
                    runtime.settleAll()
                    let grouped = runtime.renderFrame(at: 0)
                    if id == "ui-button--all-states" {
                        try #require(grouped.instances.contains { $0.params.y == KIND_LAYER })
                    }
                    for (suffix, frame) in [("", try legacy(grouped)), ("-grouped", grouped)] {
                        let name = "\(id)-\(dark)-\(scale)\(suffix).rgba"
                        let path = directory.appendingPathComponent(name)
                        let pixels = Data(try renderer.renderOffscreen(frame).rgba)
                        try #require(pixels.count == 1024 * 800 * scale * scale * 4)
                        if record {
                            try pixels.write(to: path, options: .atomic)
                        } else {
                            let before = try Data(contentsOf: path)
                            if before != pixels {
                                let changed = zip(before, pixels).count { $0 != $1 }
                                Issue.record("\(name) changed \(changed) bytes, size \(before.count) to \(pixels.count)")
                            }
                        }
                    }
                }
            }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RUNE_KIT_GPU_TIMING"] != nil))
    func disabledControlsGpuCost() throws {
        let runtime = disabledControls()
        runtime.frame(at: 0)
        runtime.settleAll()
        let grouped = runtime.renderFrame(at: 0)
        let frames = [try legacy(grouped), grouped]
        let renderers = [try OffscreenGPURenderer(), try OffscreenGPURenderer()]
        let timers = renderers.map(HeadlessGpuTimer.init)
        let targets = try renderers.map { renderer in
            try GpuFrameDevice(renderer).makeTexture(width: grouped.width, height: grouped.height,
                                                     format: .rgba8Unorm, usage: [.renderAttachment])
        }
        var samples = [[Double](), [Double]()]
        for iteration in -8..<60 {
            for mode in frames.indices {
                let commands = try GpuFrameCommands(targets[mode])
                _ = try timers[mode].measure(on: commands) {
                    try commands.render(frames[mode], into: targets[mode], compositor: nil,
                                        runtime: runtime, at: 0, dt: 0, updateMs: 0)
                }
                try commands.commit()
                try commands.complete(wait: true)
                let elapsed = timers[mode].read(commands)
                if iteration >= 0 {
                    let ms = try #require(elapsed, "A GPU with timestamp queries is required")
                    try #require(ms.isFinite && ms >= 0)
                    samples[mode].append(ms)
                }
            }
        }
        #expect(renderers[0].layerStats().targets == 0)
        for (mode, name) in ["legacy", "grouped"].enumerated() {
            let ms = samples[mode].sorted()
            try #require(ms.count == 60)
            print("disabled-controls \(name) n=\(ms.count) median=\(ms[30])ms p95=\(ms[56])ms \(renderers[mode].layerStats())")
        }
    }
    #endif
}
