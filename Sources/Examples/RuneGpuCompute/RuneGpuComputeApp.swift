import Foundation
import Rune

/// Empty app state for `RuneGpuCompute` (`examples/gpu-compute/src/main.rs::State`).
public struct GpuComputeState: Sendable, Equatable {
    public init() {}
}

/// View tree for `RuneGpuCompute` (`examples/gpu-compute/src/main.rs::view`).
public func gpuComputeView(
    _ state: GpuComputeState,
    _ cx: inout Cx<GpuComputeState>
) -> El<GpuComputeState> {
    _ = state
    _ = cx
    let t = Tok.theme(dark: true)
    return col()
        .wFull()
        .hFull()
        .center()
        .gap(12.0)
        .bg(t.bg)
        .child(
            text("A compute shader at an effect slot")
                .font(Tok.Typography.title)
                .color(t.text)
        )
        .child(
            effect(GpuComputeGfx.slot)
                .key("pattern")
                .size(GpuComputeGfx.width, GpuComputeGfx.height)
        )
}

/// Port of `examples/gpu-compute` (`670325e93`, `#2995`):
/// an app embedding its own Metal compute renderer with GPU-driven indirect dispatch
/// (`compute_size` -> `compute_draw`), effect-slot blitting inside Rune's UI pass
/// (`CompositorFrame.drawUI(withEffects:)`), worker-thread pipeline builds via
/// `CompositorFrame.gpuHandle()` / `prewarmGpuWith(_:)`, and `MTLBinaryArchive` persistence.
@main
public enum RuneGpuComputeApp {
    public static func makeApp(
        cacheFile: URL? = GpuComputeGfx.cacheFile(),
        preferAsyncBuild: Bool = !ToolingProcessArgs.isHeadless(),
        prewarm: Bool = false
    ) -> App<GpuComputeState> {
        let pattern = PatternCompositor(
            cacheFile: cacheFile,
            preferAsyncBuild: preferAsyncBuild
        )
        if prewarm {
            pattern.startPrewarm()
        }
        return App<GpuComputeState>(
            title: "GPU compute",
            size: Vec2(400.0, 300.0),
            dark: true,
            state: GpuComputeState(),
            view: gpuComputeView
        )
        .compositor(pattern)
    }

    @MainActor
    public static func main() throws {
        let headless = ToolingProcessArgs.isHeadless()
        try makeApp(
            cacheFile: GpuComputeGfx.cacheFile(),
            preferAsyncBuild: !headless,
            prewarm: !headless
        ).run()
    }
}
