import RuneRef

/// The resources of one laid-out frame. Draw lists share their storage with
/// the frame. Glyph uploads use the runtime's atlas, while image edits affect
/// only the frame supplied by the caller.
public struct PaintBuffers {
    fileprivate var frame: RenderFrame
    public let atlas: GlyphAtlas
    public var instances: [RenderInstance] { frame.instances }
    public var marks: [UInt32] { frame.marks }
    public var surfaces: [SurfaceDraw] { frame.surfaces }
    public var images: RGBA8Atlas {
        get { frame.images }
        set {
            frame.images = newValue
            if !frame.imagePages.isEmpty { frame.imagePages[0] = newValue }
            frame.imageRevision &+= 1
        }
    }
    public var imagePages: [RGBA8Atlas] { frame.imagePages }
}

extension Runtime {
    // A Swift RenderFrame owns its command lists. Borrow that exact frame
    // so a subsequent in-place host or loop patch has no hidden reader.
    /// Commands emitted for the supplied frame, in draw order.
    public func instances(in frame: borrowing RenderFrame) -> [RenderInstance] {
        frame.instances
    }

    /// Element marks aligned with the supplied draw list, when collected.
    public func marks(in frame: borrowing RenderFrame) -> [UInt32] {
        frame.marks
    }

    /// Native placements belonging to this frame, even after a later paint.
    public func surfaces(in frame: borrowing RenderFrame) -> [SurfaceDraw] {
        frame.surfaces
    }

    /// Access the frame already returned by `renderFrame(at:)` without advancing
    /// motion, rebuilding the view, or retaining another frame on the runtime.
    public func withPaintBuffers<Result>(
        in frame: inout RenderFrame, _ body: (inout PaintBuffers) throws -> Result
    ) rethrows -> Result {
        var paint = PaintBuffers(frame: frame, atlas: textSystem.glyphAtlas)
        defer { frame = paint.frame }
        return try body(&paint)
    }

    /// Scope mutable access to the frame's uploads alongside its draw lists.
    public func paintBuffersMut<Result>(
        in frame: inout RenderFrame, _ body: (inout PaintBuffers) throws -> Result
    ) rethrows -> Result {
        try withPaintBuffers(in: &frame, body)
    }

    /// Mutate application state alongside the current paint buffers. As with a
    /// direct state write, request a new frame separately if the view changed.
    public func withStateAndPaint<Result>(
        in frame: inout RenderFrame, _ body: (inout State, inout PaintBuffers) throws -> Result
    ) rethrows -> Result {
        try withPaintBuffers(in: &frame) { paint in
            try body(&turnState, &paint)
        }
    }

    /// Project the model and paint resources together during one host turn.
    public func splitStateAndPaintMut<Result>(
        in frame: inout RenderFrame, _ body: (inout State, inout PaintBuffers) throws -> Result
    ) rethrows -> Result {
        try withStateAndPaint(in: &frame, body)
    }

    /// Mutate the model using the window's existing text system. Its font
    /// configuration and glyph atlas remain shared with the renderer.
    public func withStateAndText<Result>(
        _ body: (inout State, TextSystem) throws -> Result
    ) rethrows -> Result {
        try body(&turnState, textSystem)
    }

    public func splitStateAndTextMut<Result>(
        _ body: (inout State, TextSystem) throws -> Result
    ) rethrows -> Result {
        try withStateAndText(body)
    }
}

extension CompositorFrame {
    /// Prepare the default UI for custom rendering. Metal uploads immediately.
    /// GL and web upload the returned frame when the host submits it.
    @discardableResult
    public func prepareUI() throws -> RenderFrame {
        guard let renderFrame else { throw CompositorError.expiredFrame }
        try prepareForDrawing(renderFrame)
        #if canImport(Metal)
        if let renderer, renderer.gpuPose.staged == nil {
            renderer.renderEngine.rememberDefaultUI(renderFrame, viewport: pixelSize)
        }
        #endif
        return renderFrame
    }

    /// Assemble custom primitive lists for range draws, retaining the current
    /// frame's textures and fade stops. Ranges include empty input lists.
    public func prepareUILists(
        _ lists: [[RenderInstance]]
    ) throws -> (frame: RenderFrame, ranges: [Range<Int>]) {
        guard var frame = renderFrame else { throw CompositorError.expiredFrame }
        #if canImport(Metal)
        if renderer?.renderEngine.preparedDefaultUI.isPrepared == true {
            renderer?.renderEngine.preparedDefaultUI.clear()
            renderer?.disarmDamage()
        }
        #endif
        var instances: [RenderInstance] = []
        instances.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        let ranges = lists.map { list in
            let start = instances.count
            instances.append(contentsOf: list)
            return start..<instances.count
        }
        frame.instances = instances
        // These belong to specific positions in the original draw order.
        frame.marks = []
        frame.surfaces = []
        frame.materials = []
        frame.elidedLayers = []
        frame.elementShaders = []
        frame.filters = FrameFilters()
        frame.residentTracker = nil
        try prepareForDrawing(frame)
        return (frame, ranges)
    }

    private func prepareForDrawing(_ frame: RenderFrame) throws {
        #if canImport(Metal)
        let epoch = runtime.beginPaintUpload()
        defer { runtime.finishPaintUpload(epoch) }
        try renderer?.prepare(frame: frame, viewport: pixelSize).get()
        #endif
    }
}
