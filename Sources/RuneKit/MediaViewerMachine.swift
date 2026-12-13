#if !RuneKitCoreOnly || RuneKitMediaViewer
import Rune

/// The self-contained interaction state used by stepMediaViewerPhase.
/// MediaViewerState.phase retains the Swift camera and stroke-origin payloads.
public enum MediaViewerInteraction: Sendable, Equatable {
    case idle
    case panning(anchorPx: Vec2, startPan: Vec2, slot: MediaSlot)
    case draggingWipe(startPosition: Float)
    case drawing(slot: MediaSlot, strokeID: AnnotationID)
    case erasing(slot: MediaSlot, lastMedia: NormPoint, erasedAny: Bool)

    public var isDraggingWipe: Bool { if case .draggingWipe = self { true } else { false } }
    public var isPanning: Bool { if case .panning = self { true } else { false } }
    public var isDrawing: Bool { if case .drawing = self { true } else { false } }
    public var isErasing: Bool { if case .erasing = self { true } else { false } }
}

public enum MediaViewerEvent: Sendable, Equatable {
    case wipeDown(startPosition: Float)
    case wipeMove(position: Float)
    case wipeUp, wipeCancel
    case panDown(anchorPx: Vec2, startPan: Vec2, slot: MediaSlot)
    case panMove(currentPx: Vec2)
    case panUp, panCancel
    case drawDown(slot: MediaSlot, strokeID: AnnotationID)
    case drawMove, drawUp, drawCancel
    case eraseDown(slot: MediaSlot, at: NormPoint)
    case eraseMove(at: NormPoint)
    case eraseUp, eraseCancel
    case cancelInteraction
}

public enum MediaViewerEffect: Sendable, Equatable {
    case setWipePosition(position: Float)
    case restoreWipePosition(position: Float)
    case panFromStart(startPan: Vec2, deltaPx: Vec2, slot: MediaSlot)
    case restorePan(pan: Vec2)
    case commitStroke, cancelStroke
    case eraseSegment(slot: MediaSlot, from: NormPoint, to: NormPoint)
    case finishErase(erasedAny: Bool)
    case cancelErase
}

/// Advances a gesture without reading the view. A mismatched release cannot
/// end a different gesture. An eraser press can erase a point before moving.
@discardableResult
public func stepMediaViewerPhase(
    _ phase: inout MediaViewerInteraction, _ event: MediaViewerEvent
) -> Effects<MediaViewerEffect> {
    switch (phase, event) {
    case (_, .wipeDown(let start)):
        phase = .draggingWipe(startPosition: start)
    case (.draggingWipe, .wipeMove(let position)):
        return .one(.setWipePosition(position: position))
    case (.draggingWipe, .wipeUp):
        phase = .idle
    case (.draggingWipe(let start), .wipeCancel), (.draggingWipe(let start), .cancelInteraction):
        phase = .idle
        return .one(.restoreWipePosition(position: start))
    case (_, .panDown(let anchor, let pan, let slot)):
        phase = .panning(anchorPx: anchor, startPan: pan, slot: slot)
    case (.panning(let anchor, let pan, let slot), .panMove(let current)):
        let delta = Vec2(current.x - anchor.x, current.y - anchor.y)
        return .one(.panFromStart(startPan: pan, deltaPx: delta, slot: slot))
    case (.panning, .panUp):
        phase = .idle
    case (.panning(_, let pan, _), .panCancel), (.panning(_, let pan, _), .cancelInteraction):
        phase = .idle
        return .one(.restorePan(pan: pan))
    case (_, .drawDown(let slot, let id)):
        phase = .drawing(slot: slot, strokeID: id)
    case (.drawing, .drawUp):
        phase = .idle
        return .one(.commitStroke)
    case (.drawing, .drawCancel), (.drawing, .cancelInteraction):
        phase = .idle
        return .one(.cancelStroke)
    case (_, .eraseDown(let slot, let point)):
        phase = .erasing(slot: slot, lastMedia: point, erasedAny: false)
        return .one(.eraseSegment(slot: slot, from: point, to: point))
    case (.erasing(let slot, let previous, let changed), .eraseMove(let point)):
        phase = .erasing(slot: slot, lastMedia: point, erasedAny: changed)
        return .one(.eraseSegment(slot: slot, from: previous, to: point))
    case (.erasing(_, _, let changed), .eraseUp):
        phase = .idle
        return .one(.finishErase(erasedAny: changed))
    case (.erasing, .eraseCancel), (.erasing, .cancelInteraction):
        phase = .idle
        return .one(.cancelErase)
    default: break
    }
    return .none
}

public enum MediaViewerKeyAction: Sendable, Equatable {
    case zoom(ZoomPanKeyAction)
    case stepFrames(Int64)
    case setMode(ViewerMode)
    case toggleGhosting, undo, redo, escape
    case nudgeWipe(Float)
}

public func decodeMediaViewerKey(_ event: KeyEvent) -> MediaViewerKeyAction? {
    if let zoom = decodeZoomPanKey(event) { return .zoom(zoom) }
    let mods = event.mods
    guard !mods.alt else { return nil }
    let command = mods.cmd || mods.ctrl
    switch event.key {
    case .escape where !command: return .escape
    case .arrowLeft where !command: return .stepFrames(mods.shift ? -10 : -1)
    case .arrowRight where !command: return .stepFrames(mods.shift ? 10 : 1)
    case .command("z"), .command("Z"): return mods.shift ? .redo : .undo
    case .command("y"), .command("Y"): return .redo
    case .text(let key) where command:
        switch key {
        case "z", "Z": return mods.shift ? .redo : .undo
        case "y", "Y": return .redo
        // Swift hosts may preserve modified text without synthesizing .command.
        case "+", "=": return .zoom(.zoomIn)
        case "-", "_": return .zoom(.zoomOut)
        case "0": return .zoom(.fit)
        default: return nil
        }
    case .text(let key):
        switch key {
        case "1": return .setMode(.single)
        case "2": return .setMode(.twoUp)
        case "3": return .setMode(.splitWipe)
        case "g", "G": return .toggleGhosting
        case "[", "{": return .nudgeWipe(mods.shift ? -0.01 : -0.05)
        case "]", "}": return .nudgeWipe(mods.shift ? 0.01 : 0.05)
        default: return nil
        }
    default: return nil
    }
}
#endif
