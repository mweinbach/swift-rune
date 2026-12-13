import RuneMotion
import RuneRef

/// A window owns its preview layout and paint scratch. No preview node is
/// mounted in the live tree, so this pass cannot participate in focus, hit
/// testing, accessibility, selection, view reads or native view placement.
internal final class DragPreviewScene {
    let prepared: PreparedDragPreview
    let runtime: Runtime<Void>
    let size: Vec2
    private let poses: [Presented]

    init<State>(_ preview: PreparedDragPreview, window: Runtime<State>) {
        prepared = preview
        let rt = Runtime<Void>(
            state: (), viewport: window.viewport, pixelScale: window.pixelScale,
            systemDark: window.systemDark, reducedMotion: true,
            textSystem: window.textSystem, waker: window.waker, onKey: nil,
            runtimeId: window.runtimeId, view: { _, _ in el() }
        )
        runtime = rt
        rt.srgbBlend = window.srgbBlend
        rt.cxSettings.viewDefaults = window.cxSettings.viewDefaults
        rt.clearColor = .transparent
        var ghost = preview.element
        ghost.layout.pinRight = nil
        ghost.layout.pinBottom = nil
        ghost.layout.margin = .all(0)
        if ghost.layout.width == .auto, ghost.layout.maxWidth == .auto, window.viewport.x > 0 {
            ghost.layout.maxWidth = .points(window.viewport.x)
        }
        let canvas: El<Void> = el().w(window.viewport.x).h(window.viewport.y)
            .inert().child(ghost.absolute(x: 0, y: 0))
        let pass = rt.buildMeasureResult(
            rootEl: canvas, passHelpLook: nil, collector: LayoutReadCollector(), at: window.currentTime,
            cut: true, commitKind: .instant, commitMotion: nil, commitColorSpring: nil,
            commitCut: true, prevMountedIds: rt.nodeIndexById.keys
        )
        rt.flatNodes = pass.nodes
        rt.nodeIndexById = pass.indexById
        rt.nodeByPath = pass.byPath
        rt.anchorPaintOrder = pass.anchorOrder
        rt.nodeTextLayouts = pass.textLayouts
        rt.scene.commit(pass.specs, at: window.currentTime, initialCut: true, snapMounts: true)
        poses = rt.scene.frame(at: window.currentTime).nodes
        size = pass.nodes.count > 1 ? pass.nodes[1].targetRect.size : .zero
    }

    func paint(at now: Double, origin: Vec2) -> RenderFrame {
        var frame = FrameOutput(changed: [], exited: [], events: [], animating: false)
        frame.nodes.reserveCapacity(poses.count)
        var byId: [NodeId: Presented] = [:]
        byId.reserveCapacity(poses.count)
        for var pose in poses {
            if pose.parent != nil {
                pose.rect = pose.rect.offsetBy(origin)
                pose.targetRect = pose.targetRect.offsetBy(origin)
                pose.revealClip = pose.revealClip?.offsetBy(origin)
            }
            frame.nodes.append(pose)
            byId[pose.id] = pose
        }
        frame.byId = byId
        return runtime.buildRenderFrame(frameOut: frame, now: now, publishHitGeometry: true, paintingPreview: true)
    }
}

internal struct DragPreviewLayer {
    let output: RenderFrame
    let bounds: SIMD4<Float>
    let opacity: Float

    private func appendSurfaces(to surfaces: inout [SurfaceDraw], at start: Int) {
        for var draw in output.surfaces {
            draw.beforeInstance += UInt32(start)
            surfaces.append(draw)
        }
    }

    func appendNative(
        instances: inout [RenderInstance], marks: inout [UInt32], surfaces: inout [SurfaceDraw],
        shaders: inout [ElementShaderDraw], filters: inout FrameFilters, fadeStops: inout SIMD2<Float>
    ) {
        if opacity < 1 {
            instances.append(.beginLayer(bounds: bounds, clip: NO_CLIP, spec: .init(opacity: opacity)))
            marks.append(0)
        }
        appendSurfaces(to: &surfaces, at: instances.count)
        instances.append(contentsOf: output.instances)
        marks.append(contentsOf: repeatElement(0, count: output.instances.count))
        if fadeStops == .zero { fadeStops = output.fadeStops }
        // The normal final remap uses painted marker order and includes this suffix.
        shaders.append(contentsOf: output.elementShaders)
        filters.layerMasks.append(contentsOf: output.filters.layerMasks)
        filters.layerMotionBlurs.append(contentsOf: output.filters.layerMotionBlurs)
        filters.layerDropShadows.append(contentsOf: output.filters.layerDropShadows)
        filters.layerScrollFadeBlurs.append(contentsOf: output.filters.layerScrollFadeBlurs)
        filters.backdropFilters.append(contentsOf: output.filters.backdropFilters)
        if opacity < 1 {
            instances.append(.endLayer())
            marks.append(0)
        }
    }

    func appendReference(
        primitives: inout [Primitive], surfaces: inout [SurfaceDraw], glyphs: inout Int,
        image: RGBA8Atlas, imagePages: [RGBA8Atlas]
    ) {
        let screen = SIMD4<Float>(0, 0, Float(output.width), Float(output.height))
        if opacity < 1 { primitives.append(.layerBegin(rect: bounds, opacity: opacity, clip: screen)) }
        appendSurfaces(to: &surfaces, at: primitives.count)
        let pages = output.glyphPages
        let primary = pages.first ?? output.glyphs
        for instance in output.instances {
            if instance.primitiveKind == .glyph { glyphs += 1 }
            primitives.append(instance.referencePrimitive(
                glyph: primary, pages: pages, image: image, imagePages: imagePages, screen: screen
            ))
        }
        if opacity < 1 { primitives.append(.layerEnd(clip: screen)) }
    }
}

extension Runtime {
    /// Lend the active window's atlases to a detached pass. Only the window
    /// begins a glyph/image frame and publishes the final atlas receipts.
    internal func drawAppDragPreview(at now: Double) -> DragPreviewLayer? {
        let s = appDragState
        s.preview.drawnId = nil
        s.preview.drawnRect = nil
        s.previewOccluders.removeAll(keepingCapacity: true)
        guard let active = s.store.peek(), let prepared = active.prepared, prepared.opacity > 0.001 else {
            s.preview.scene = nil
            return nil
        }
        guard let pointer = appDragWindowPointer else { return nil }
        let layout: DragPreviewScene
        if let current = s.preview.scene, current.prepared === prepared,
           current.runtime.pixelScale == pixelScale, current.runtime.viewport == viewport,
           current.runtime.systemDark == systemDark, current.runtime.srgbBlend == srgbBlend {
            layout = current
        } else {
            layout = DragPreviewScene(prepared, window: self)
            s.preview.scene = layout
        }
        let size = layout.size
        guard size.x > 0 || size.y > 0 else { return nil }
        func axis(_ pointer: Float, _ offset: Float, _ grab: Float, _ length: Float) -> Float {
            let shift = offset.isFinite ? offset : 0
            return ((pointer - min(length, max(0, grab)) + shift) * pixelScale).rounded() / pixelScale
        }
        let shift = active.preview.offset()
        let origin = Vec2(axis(pointer.x, shift.x, prepared.grab.x, size.x),
                          axis(pointer.y, shift.y, prepared.grab.y, size.y))
        s.observe(waker)
        s.preview.drawnId = active.id
        s.preview.drawnRect = .fromXYWH(origin.x, origin.y, size.x, size.y)
        let preview = layout.runtime
        preview.currentTime = currentTime
        let support = textSystem.outlineRendererSupport
        textSystem.outlineRendererSupport = nil
        defer { textSystem.outlineRendererSupport = support }
        swap(&imagePacker, &preview.imagePacker)
        defer { swap(&imagePacker, &preview.imagePacker) }
        let frame = layout.paint(at: now, origin: origin)
        sharePreviewPixels(from: preview)
        s.previewOccluders = preview.previewSurfaces(opacity: prepared.opacity)
        let bounds = SIMD4(origin.x * pixelScale, origin.y * pixelScale,
                           max(1, size.x * pixelScale), max(1, size.y * pixelScale))
        return DragPreviewLayer(output: frame, bounds: bounds, opacity: prepared.opacity)
    }
}
