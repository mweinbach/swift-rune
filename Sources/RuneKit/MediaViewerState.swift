#if !RuneKitCoreOnly || RuneKitMediaViewer
import Foundation
import Rune

public enum MediaViewerPhase: Sendable, Equatable {
    case idle
    case draggingWipe(initial: Float)
    case panning(slot: MediaSlot, original: ViewerCamera)
    case drawing(slot: MediaSlot, origin: NormPoint)
    case erasing(slot: MediaSlot, last: NormPoint)

    public var isDraggingWipe: Bool { if case .draggingWipe = self { true } else { false } }
    public var isPanning: Bool { if case .panning = self { true } else { false } }
    public var isDrawing: Bool { if case .drawing = self { true } else { false } }
    public var isErasing: Bool { if case .erasing = self { true } else { false } }
}

/// The two panes share one normalized camera and one playhead. Annotation history
/// stores copy-on-write snapshots, committing an entire eraser gesture as one edit.
public struct MediaViewerState: Sendable {
    let surfaces = ViewerSurfaces()
    public var aspect: AspectRatio { didSet { syncLiveShapes() } }
    public var mode: ViewerMode {
        didSet {
            if mode != oldValue { wipeHovered = false; syncLiveShapes() }
        }
    }
    public var tool: AnnotationTool {
        didSet {
            if tool != .eraser { eraserPreview = nil }
            syncLiveShapes()
        }
    }
    public var ghostConfig: GhostConfig { didSet { syncLiveShapes() } }
    public var twoUpGap: Float = DEFAULT_TWO_UP_GAP { didSet { syncLiveShapes() } }
    public var wipeOrientation: WipeOrientation = .vertical { didSet { syncLiveShapes() } }
    public private(set) var wipePosition: Float = DEFAULT_WIPE_POSITION
    public private(set) var wipeHovered = false
    private(set) var eraserPreview: ViewerEraserPreview?
    public var viewportSize: Vec2 { surfaces.metrics.viewport }
    public private(set) var playhead: Int64 = 0
    public var secondaryFrameOffset: Int64 = 0 { didSet { syncLiveShapes() } }
    public var secondaryFrame: Int64 { max(0, playhead.timelineAdding(secondaryFrameOffset)) }
    public private(set) var camera: ViewerCamera = .fit
    private var minZoom: Float = 1
    private var maxZoom: Float = 16
    public var annotationSlot: MediaSlot = .shared
    public var brushColor: Color
    public var brushWidth: Float = 0.005
    public var brushOpacity: Float = 1
    public var brushHoldFrames: UInt32 = 0
    public var eraserRadius: Float = 0.025
    public var eraseMode: EraseMode = .segment
    public private(set) var interaction: MediaViewerInteraction = .idle
    private var originalCamera = ViewerCamera.fit
    private var drawOrigin = NormPoint(0, 0)

    /// Compatibility projection for clients that match the original Swift cases.
    public var phase: MediaViewerPhase {
        switch interaction {
        case .idle: .idle
        case .draggingWipe(let start): .draggingWipe(initial: start)
        case .panning(_, _, let slot): .panning(slot: slot, original: originalCamera)
        case .drawing(let slot, _): .drawing(slot: slot, origin: drawOrigin)
        case .erasing(let slot, let last, _): .erasing(slot: slot, last: last)
        }
    }

    public private(set) var activeStroke: AnnotationStroke?
    public private(set) var annotations: [AnnotationStroke] = []
    private var nextID: UInt64 = 1
    private var undoStack: [[AnnotationStroke]] = []
    private var redoStack: [[AnnotationStroke]] = []
    private var erasingSnapshot: [AnnotationStroke]?

    public init(
        aspect: AspectRatio = .hd16x9, mode: ViewerMode = .single,
        tool: AnnotationTool = .navigate, ghostConfig: GhostConfig = GhostConfig()
    ) {
        self.aspect = aspect
        self.mode = mode
        self.tool = tool
        self.ghostConfig = ghostConfig
        self.brushColor = surfaces.metrics.theme.defaultStroke
    }

    public func withAspect(_ value: AspectRatio) -> Self { var copy = self; copy.setAspect(value); return copy }
    public func withMode(_ value: ViewerMode) -> Self { var copy = self; copy.setMode(value); return copy }
    public func withTool(_ value: AnnotationTool) -> Self { var copy = self; copy.setTool(value); return copy }
    public func withGhost(_ value: GhostConfig) -> Self { var copy = self; copy.setGhostConfig(value); return copy }

    public mutating func setAspect(_ value: AspectRatio) { aspect = value }
    public mutating func setMode(_ value: ViewerMode) { mode = value }
    public mutating func setTool(_ value: AnnotationTool) { tool = value }
    public mutating func setGhostConfig(_ value: GhostConfig) { ghostConfig = value }
    public mutating func setGhostEnabled(_ enabled: Bool) { ghostConfig.enabled = enabled }
    public mutating func setGhostRange(before: UInt32, after: UInt32) {
        ghostConfig = ghostConfig.withRange(before: before, after: after)
    }

    public mutating func setWipeOrientation(_ value: WipeOrientation) { wipeOrientation = value }
    public mutating func setTwoUpGap(_ value: Float) {
        if value.isFinite && value >= 0 { twoUpGap = value }
    }

    public mutating func setSecondaryFrameOffset(_ value: Int64) { secondaryFrameOffset = value }
    public mutating func setAnnotationSlot(_ value: MediaSlot) { annotationSlot = value }
    public mutating func setBrushColor(_ value: Color) { brushColor = value }
    public mutating func setBrushWidth(_ value: Float) {
        if value.isFinite { brushWidth = min(0.25, max(0.0005, value)) }
    }
    public mutating func setBrushOpacity(_ value: Float) {
        if value.isFinite { brushOpacity = min(1, max(0, value)) }
    }
    public mutating func setBrushHoldFrames(_ value: UInt32) { brushHoldFrames = value }
    public mutating func setEraserRadius(_ value: Float) {
        if value.isFinite { eraserRadius = min(0.25, max(0.002, value)) }
    }
    public mutating func setEraseMode(_ value: EraseMode) { eraseMode = value }

    public func setViewportSize(_ size: Vec2) { surfaces.prepare(size) }

    public var layout: ViewerLayout {
        computeViewerLayout(viewport: viewportSize, aspect: aspect, mode: mode, camera: camera,
                            wipePosition: wipePosition, wipeOrientation: wipeOrientation, twoUpGap: twoUpGap)
    }

    @discardableResult
    public mutating func setWipePosition(_ position: Float) -> Bool {
        guard position.isFinite else { return false }
        let next = min(1, max(0, position))
        guard abs(next - wipePosition) > Float.ulpOfOne else { return false }
        wipePosition = next
        syncLiveShapes()
        return true
    }

    public mutating func setPlayhead(_ frame: Int64) {
        let next = max(0, frame)
        guard next != playhead else { return }
        playhead = next
        syncLiveShapes()
    }

    @discardableResult
    public mutating func stepPlayhead(_ delta: Int64) -> Int64 {
        setPlayhead(playhead.timelineAdding(delta))
        return playhead
    }

    func frame(for slot: MediaSlot) -> Int64 {
        mode == .twoUp && slot == .secondary ? secondaryFrame : playhead
    }

    private func stage(for slot: MediaSlot) -> MediaRect {
        let view = layout
        if slot == .secondary, let secondary = view.secondary { return secondary.stage }
        return view.primary.stage
    }

    public func screenToMedia(_ point: Vec2) -> (slot: MediaSlot, point: Vec2)? {
        guard let pane = layout.pane(at: point) else { return nil }
        return (pane.slot, camera.screenToMedia(point, stage: pane.stage))
    }

    public func mediaToScreen(_ point: Vec2, slot: MediaSlot = .primary) -> Vec2 {
        camera.mediaToScreen(point, stage: stage(for: slot))
    }

    public mutating func setZoomLimits(_ minimum: Float, _ maximum: Float) {
        guard minimum.isFinite, maximum.isFinite, minimum >= 1, maximum >= minimum else { return }
        minZoom = minimum
        maxZoom = maximum
        setZoom(camera.zoom)
    }

    private mutating func setCamera(_ next: ViewerCamera) -> Bool {
        guard camera != next else { return false }
        camera = next
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func setZoom(_ scale: Float) -> Bool {
        let next = scale.isFinite ? min(maxZoom, max(minZoom, scale)) : minZoom
        return setCamera(ViewerCamera(zoom: next, pan: camera.pan))
    }

    @discardableResult
    public mutating func zoomAt(_ factor: Float, at point: Vec2) -> Bool {
        guard factor.isFinite, factor > 0 else { return false }
        let view = layout
        let stage = view.pane(at: point)?.stage ?? view.primary.stage
        let next = zoomCameraAt(camera, nextZoom: camera.zoom * factor, screenAnchor: point,
                                stage: stage, minZoom: minZoom, maxZoom: maxZoom)
        return setCamera(next)
    }

    @discardableResult
    public mutating func panBy(_ delta: Vec2, slot: MediaSlot = .primary) -> Bool {
        let next = panCameraBy(camera, deltaPx: delta, stage: stage(for: slot), minZoom: minZoom, maxZoom: maxZoom)
        return setCamera(next)
    }

    @discardableResult
    public mutating func resetCamera() -> Bool { setCamera(.fit) }

    public mutating func allocateAnnotationID() -> AnnotationID {
        defer { if nextID < .max { nextID += 1 } }
        return nextID
    }

    private mutating func recordUndo(_ previous: [AnnotationStroke]) {
        if undoStack.count >= 128 { undoStack.removeFirst() }
        undoStack.append(previous)
        redoStack.removeAll()
    }

    public mutating func addAnnotation(_ stroke: AnnotationStroke) {
        recordUndo(annotations)
        if nextID <= stroke.id { nextID = stroke.id == .max ? .max : stroke.id + 1 }
        annotations.append(stroke)
        syncLiveShapes()
    }

    public func annotationsOnFrame(_ frame: Int64) -> [AnnotationStroke] {
        annotations.filter { $0.frame == frame }
    }

    public func visibleAnnotations() -> [(AnnotationStroke, GhostVisibility)] {
        visibleAnnotationsForFrame(annotations, currentFrame: playhead, config: ghostConfig)
    }

    @discardableResult
    public mutating func clearFrameAnnotations(_ frame: Int64) -> Bool {
        guard annotations.contains(where: { $0.frame == frame }) else { return false }
        recordUndo(annotations)
        annotations.removeAll { $0.frame == frame }
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func clearAllAnnotations() -> Bool {
        guard !annotations.isEmpty else { return false }
        recordUndo(annotations)
        annotations.removeAll()
        syncLiveShapes()
        return true
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    @discardableResult
    public mutating func undo() -> Bool {
        guard let previous = undoStack.popLast() else { return false }
        redoStack.append(annotations)
        annotations = previous
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func redo() -> Bool {
        guard let next = redoStack.popLast() else { return false }
        undoStack.append(annotations)
        annotations = next
        syncLiveShapes()
        return true
    }

    @discardableResult
    public mutating func cancelInteraction() -> Bool {
        var tx = Tx()
        return cancelInteraction(&tx)
    }

    @discardableResult
    public mutating func cancelInteraction(_ tx: inout Tx) -> Bool {
        guard interaction != .idle else { return false }
        run(.cancelInteraction, tx: &tx)
        return true
    }

    mutating func updateHover(_ point: Vec2) -> Bool {
        let view = layout
        let overWipe = view.hitTestWipeHandle(point)
        let preview: ViewerEraserPreview?
        if tool == .eraser, !overWipe, let pane = view.pane(at: point) {
            let normalized = screenToMediaClamped(point, stage: pane.stage, camera: camera)
            preview = ViewerEraserPreview(slot: pane.slot, point: normalized)
        } else {
            preview = nil
        }
        guard wipeHovered != overWipe || eraserPreview != preview else { return false }
        wipeHovered = overWipe
        eraserPreview = preview
        syncLiveShapes()
        return true
    }

    mutating func clearHover() -> Bool {
        guard wipeHovered || eraserPreview != nil else { return false }
        wipeHovered = false
        eraserPreview = nil
        syncLiveShapes()
        return true
    }

    /// Consume a machine effect after advancing the phase. One undo entry
    /// covers all eraser samples, and cancellation restores the prior snapshot.
    @discardableResult
    private mutating func run(_ event: MediaViewerEvent, tx: inout Tx) -> Bool {
        let prior = interaction
        let effects = stepMediaViewerPhase(&interaction, event)
        var edited = false
        for effect in effects {
            switch effect {
            case .setWipePosition(let position), .restoreWipePosition(let position):
                if setWipePosition(position) { tx.instant() }
            case .panFromStart(let pan, let delta, let slot):
                let base = ViewerCamera(zoom: camera.zoom, pan: pan)
                let next = panCameraBy(base, deltaPx: delta, stage: stage(for: slot), minZoom: minZoom, maxZoom: maxZoom)
                if setCamera(next) { tx.instant() }
            case .restorePan(let pan):
                let next = clampCamera(ViewerCamera(zoom: camera.zoom, pan: pan), minZoom: minZoom, maxZoom: maxZoom)
                if setCamera(next) { tx.instant() }
            case .commitStroke:
                if let stroke = activeStroke {
                    activeStroke = nil
                    addAnnotation(stroke)
                    edited = true
                    tx.liveOnly()
                }
            case .cancelStroke:
                activeStroke = nil
                syncLiveShapes()
                tx.liveOnly()
            case .eraseSegment(let slot, let from, let to):
                let frame = frame(for: slot)
                let target: MediaSlot = mode == .single ? .shared : slot
                let changed = eraseAnnotationsAlongSegment(
                    &annotations, frame: frame, slot: target, from: from.xy, to: to.xy,
                    radius: eraserRadius, aspect: aspect, mode: eraseMode, nextID: &nextID)
                if changed { interaction = .erasing(slot: slot, lastMedia: to, erasedAny: true) }
                syncLiveShapes()
                tx.liveOnly()
            case .finishErase(let changed):
                eraserPreview = nil
                if let snapshot = erasingSnapshot, changed {
                    recordUndo(snapshot)
                    edited = true
                }
                erasingSnapshot = nil
                syncLiveShapes()
                tx.liveOnly()
            case .cancelErase:
                eraserPreview = nil
                if let snapshot = erasingSnapshot { annotations = snapshot }
                erasingSnapshot = nil
                syncLiveShapes()
                tx.liveOnly()
            }
        }
        if prior.isDraggingWipe != interaction.isDraggingWipe { syncLiveShapes() }
        return edited
    }

    private mutating func beginGesture(_ d: Drag, readOnly: Bool, tx: inout Tx) {
        guard interaction == .idle else { return }
        let view = layout
        let point = d.startLocal
        if view.hitTestWipeHandle(point) {
            run(.wipeDown(startPosition: wipePosition), tx: &tx)
            return
        }
        guard let pane = view.pane(at: point) else { return }
        if readOnly || tool == .navigate || d.pressMods().alt {
            if d.clicks == 2 {
                let changed = camera.zoom > 1.05 ? resetCamera() : zoomAt(2, at: point)
                if changed { tx.instant() }
            } else {
                originalCamera = camera
                run(.panDown(anchorPx: point, startPan: camera.pan, slot: pane.slot), tx: &tx)
            }
            return
        }
        let p = screenToMediaClamped(point, stage: pane.stage, camera: camera, pressure: d.metrics?.pressure ?? 1)
        let kind: AnnotationKind
        switch tool {
        case .eraser:
            erasingSnapshot = annotations
            eraserPreview = ViewerEraserPreview(slot: pane.slot, point: p)
            run(.eraseDown(slot: pane.slot, at: p), tx: &tx)
            return
        case .navigate: return
        case .pen: kind = .freehand([p])
        case .line: kind = .line(start: p, end: p)
        case .arrow: kind = .arrow(start: p, end: p)
        case .rect: kind = .rect(min: p, max: p)
        case .ellipse: kind = .ellipse(center: p, radius: .zero)
        }
        let id = allocateAnnotationID()
        drawOrigin = p
        activeStroke = AnnotationStroke(id: id, frame: frame(for: pane.slot), kind: kind, color: brushColor,
            strokeWidth: brushWidth, slot: annotationSlot, opacity: brushOpacity, holdFrames: brushHoldFrames)
        run(.drawDown(slot: pane.slot, strokeID: id), tx: &tx)
        syncLiveShapes()
        tx.liveOnly()
    }

    private mutating func extendStroke(_ end: NormPoint) {
        guard let kind = activeStroke?.kind else { return }
        let origin = drawOrigin
        switch kind {
        case .freehand(var points):
            if let last = points.last, hypotf(end.x - last.x, end.y - last.y) < 0.0008 { return }
            points.append(end)
            activeStroke?.kind = .freehand(points)
        case .line: activeStroke?.kind = .line(start: origin, end: end)
        case .arrow: activeStroke?.kind = .arrow(start: origin, end: end)
        case .rect:
            let lo = NormPoint(min(origin.x, end.x), min(origin.y, end.y))
            let hi = NormPoint(max(origin.x, end.x), max(origin.y, end.y))
            activeStroke?.kind = .rect(min: lo, max: hi)
        case .ellipse:
            let center = NormPoint((origin.x + end.x) / 2, (origin.y + end.y) / 2)
            let radius = Vec2(abs(end.x - origin.x) * 0.5, abs(end.y - origin.y) * 0.5)
            activeStroke?.kind = .ellipse(center: center, radius: radius)
        }
    }

    private mutating func extendGesture(_ d: Drag, tx: inout Tx) {
        switch interaction {
        case .idle: return
        case .draggingWipe:
            let position = screenToWipePosition(d.local, stage: layout.primary.stage, orientation: wipeOrientation)
            run(.wipeMove(position: position), tx: &tx)
        case .panning:
            run(.panMove(currentPx: d.local), tx: &tx)
        case .erasing(let slot, _, _):
            let point = screenToMediaClamped(d.local, stage: stage(for: slot), camera: camera)
            eraserPreview = ViewerEraserPreview(slot: slot, point: point)
            run(.eraseMove(at: point), tx: &tx)
        case .drawing(let slot, _):
            let point = screenToMediaClamped(d.local, stage: stage(for: slot), camera: camera,
                                             pressure: d.metrics?.pressure ?? 1)
            extendStroke(point)
            run(.drawMove, tx: &tx)
            syncLiveShapes()
            tx.liveOnly()
        }
    }

    @discardableResult
    mutating func handleDrag(_ d: Drag, readOnly: Bool) -> Bool {
        var tx = Tx()
        return handleDrag(d, readOnly: readOnly, tx: &tx)
    }

    /// Returns true when an annotation edit is committed.
    @discardableResult
    mutating func handleDrag(_ d: Drag, readOnly: Bool, tx: inout Tx) -> Bool {
        switch d.phase {
        case .down: beginGesture(d, readOnly: readOnly, tx: &tx)
        case .move: extendGesture(d, tx: &tx)
        case .up:
            if d.cancelled() { cancelInteraction(&tx); return false }
            switch interaction {
            case .idle: return false
            case .draggingWipe: return run(.wipeUp, tx: &tx)
            case .panning: return run(.panUp, tx: &tx)
            case .drawing: return run(.drawUp, tx: &tx)
            case .erasing: return run(.eraseUp, tx: &tx)
            }
        }
        return false
    }
}
#endif
