#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Rune

extension TimelineState {
    @discardableResult
    public mutating func handleWheel(_ event: WheelEvent, tx: inout Tx) -> Bool {
        // As in the Swift zoom/pan controls, Option-wheel remains a pan.
        if (event.mods.ctrl || event.mods.cmd) && !event.mods.alt {
            let factor = Double(wheelZoomFactor(deltaY: -event.dy))
            if zoomAroundX(factor, anchorX: event.x) { tx.instant() }
            return true
        }
        let horizontal = event.mods.shift && event.dx == 0
        if panByPx(dx: horizontal ? event.dy : event.dx, dy: horizontal ? 0 : event.dy) {
            tx.instant()
            return true
        }
        if event.touch { tx.liveOnly() }
        return event.touch
    }

    @discardableResult
    public mutating func handleMagnify(_ event: MagnifyEvent, tx: inout Tx) -> Bool {
        if zoomAroundX(Double(magnifyZoomFactor(delta: event.delta)), anchorX: event.x) { tx.instant() }
        return true
    }

    @discardableResult
    public mutating func stepInteraction(
        _ event: TimelineEvent, tx: inout Tx, validator: DragValidator? = nil
    ) -> [TimelineDragTransaction] {
        let effects = stepTimelinePhase(&interaction, event)
        var results: [TimelineDragTransaction] = []
        for effect in effects {
            switch effect {
            case .setPlayhead(let frame, let live):
                setPlayhead(frame)
                if live { tx.liveOnly() } else { tx.instant() }
            case .panTo(let frame, let y, let travel):
                panFrom(frame, y, travel: travel)
                tx.instant()
            case .restoreViewport(let frame, let y):
                panFrom(frame, y, travel: .zero)
                tx.instant()
            case .dragBegin(let id, let kind, let anchor, let clips):
                readoutText.set("Δ 0f")
                syncLanesShape()
                syncOverlayShape()
                tx.instant()
                results.append(.begin(id: id, kind: kind, anchorFrame: anchor, snapshot: clips))
            case .dragPreview(_, let delta, let target, let bypass):
                if let result = previewDrag(delta, targetTrackID: target, altBypass: bypass, validator: validator) {
                    if case .preview = result { tx.liveOnly() } else { tx.instant() }
                    results.append(result)
                }
            case .dragCommit(let id, let kind, let snapshot, let preview):
                results.append(finalizeDrag(id: id, kind: kind, snapshot: snapshot, preview: preview))
                tx.instant()
            case .dragReject(let id, let kind, let reason, let snapshot):
                results.append(finishRejection(id, kind, snapshot, reason))
                tx.instant()
            }
        }
        return results
    }

    mutating func rulerEvent(_ drag: Drag) -> TimelineEvent {
        switch drag.phase {
        case .down: .rulerDown(initialFrame: playhead, targetFrame: xToFrame(drag.startLocal.x))
        case .move: .rulerMove(targetFrame: xToFrame(drag.startLocal.x + drag.delta.x))
        case .up: drag.cancelled() ? .rulerCancel : .rulerUp
        }
    }

    mutating func laneEvent(_ drag: Drag, readOnly: Bool, mods: Mods) -> TimelineEvent {
        switch drag.phase {
        case .down:
            let hit = hitTest(drag.startLocal.x, drag.startLocal.y)
            let press = drag.pressMods(), additive = press.cmd || press.ctrl
            guard !readOnly, let id = hit.clipID, let clip = clip(id) else {
                if !readOnly && !additive { clearSelection() }
                return .bgDown(scrollFrame: scrollFrame, scrollY: scrollY)
            }
            let ripple = rippleMode || press.shift
            let kind: TimelineDragKind
            switch hit {
            case .clipTrimStart: kind = .trimStart(clipID: id, ripple: ripple)
            case .clipTrimEnd: kind = .trimEnd(clipID: id, ripple: ripple)
            case .clipBody(let track, _, _): kind = .move(clipID: id, targetTrackID: track)
            default: return .bgDown(scrollFrame: scrollFrame, scrollY: scrollY)
            }
            selectClip(id, additive: additive)
            let snapshot = captureSnapshot(kind, clip: clip)
            return .clipDown(txID: allocateTransactionID(), kind: kind, anchorFrame: hit.frame,
                             anchorPx: drag.startLocal, snapshot: snapshot)
        case .move:
            guard interaction.isDraggingClip else { return .bgMove(travel: drag.delta) }
            let delta = Double(drag.delta.x) / max(pxPerFrame, 1e-6)
            let target = trackAtY(drag.startLocal.y + drag.delta.y)?.id
            return .clipMove(travelPx: drag.delta, rawDeltaF64: delta, targetTrackID: target, altBypass: mods.alt)
        case .up:
            if interaction.isDraggingClip { return drag.cancelled() ? .clipCancel(reason: .cancelled) : .clipUp }
            return drag.cancelled() ? .bgCancel : .bgUp
        }
    }
}
#endif
