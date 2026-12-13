#if os(WASI)
import Rune

/// Start a standalone browser island in this WASI reactor. The browser can
/// reuse the compiled WebAssembly.Module for any number of independent canvases.
@MainActor
public func mountCanvas(_ canvasID: String, options: EmbedOptions = .init()) throws -> EmbedHandle {
    try IslandRegistry.validateCanvasId(canvasID)
    let (app, handle) = buildApp(options)
    try app.canvasId(canvasID).run()
    return handle
}
#endif
