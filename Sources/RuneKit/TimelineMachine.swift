#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Rune

/// Gesture details for clients driving a timeline without a widget. The
/// app-facing TimelinePhase keeps its original Swift associated values.
public enum TimelineInteraction: Sendable, Equatable {
    case idle
    case scrubbingPlayhead(initialFrame: Int64, currentFrame: Int64)
    case panning(initialScrollFrame: Double, initialScrollY: Float, travel: Vec2, moved: Bool)
    case draggingClip(
        txID: UInt64, kind: TimelineDragKind, anchorFrame: Int64, anchorPx: Vec2,
        snapshot: [ClipSnapshot], preview: TimelineDragPreview?, moved: Bool
    )

    public var isDraggingClip: Bool { if case .draggingClip = self { true } else { false } }
    public var isPanning: Bool { if case .panning(_, _, _, true) = self { true } else { false } }
    public var isScrubbingPlayhead: Bool { if case .scrubbingPlayhead = self { true } else { false } }
    public var activePreview: TimelineDragPreview? {
        if case .draggingClip(_, _, _, _, _, let preview, _) = self { preview } else { nil }
    }

    var phase: TimelinePhase {
        switch self {
        case .idle: .idle
        case .scrubbingPlayhead(let start, _): .scrubbing(initialFrame: start)
        case .panning(let start, let y, _, _): .panning(scrollFrame: start, scrollY: y)
        case .draggingClip(let id, let kind, _, _, let clips, _, _):
            .draggingClip(id: id, kind: kind, snapshot: clips)
        }
    }
}

public enum TimelineEvent: Sendable, Equatable {
    case rulerDown(initialFrame: Int64, targetFrame: Int64)
    case rulerMove(targetFrame: Int64)
    case rulerUp, rulerCancel
    case bgDown(scrollFrame: Double, scrollY: Float)
    case bgMove(travel: Vec2)
    case bgUp, bgCancel
    case clipDown(txID: UInt64, kind: TimelineDragKind, anchorFrame: Int64, anchorPx: Vec2, snapshot: [ClipSnapshot])
    case clipMove(travelPx: Vec2, rawDeltaF64: Double, targetTrackID: String?, altBypass: Bool)
    case clipUp, clipCancel(reason: TimelineRejectReason)
    case cancelInteraction
}

public enum TimelineEffect: Sendable, Equatable {
    case setPlayhead(frame: Int64, liveOnly: Bool)
    case panTo(scrollFrame: Double, scrollY: Float, travel: Vec2)
    case restoreViewport(scrollFrame: Double, scrollY: Float)
    case dragBegin(txID: UInt64, kind: TimelineDragKind, anchorFrame: Int64, snapshot: [ClipSnapshot])
    case dragPreview(txID: UInt64, rawDeltaF64: Double, targetTrackID: String?, altBypass: Bool)
    case dragCommit(txID: UInt64, kind: TimelineDragKind, snapshot: [ClipSnapshot], preview: TimelineDragPreview?)
    case dragReject(txID: UInt64, kind: TimelineDragKind, reason: TimelineRejectReason, snapshot: [ClipSnapshot])
}

/// Pure transition step. Travel is cumulative from the press. Once the
/// threshold is passed, returning to the press still yields a preview.
@discardableResult
public func stepTimelinePhase(
    _ phase: inout TimelineInteraction, _ event: TimelineEvent
) -> Effects<TimelineEffect> {
    switch (phase, event) {
    case (_, .rulerDown(let start, let frame)):
        phase = .scrubbingPlayhead(initialFrame: start, currentFrame: frame)
        return .one(.setPlayhead(frame: frame, liveOnly: false))
    case (.scrubbingPlayhead(let start, let old), .rulerMove(let frame)):
        guard frame != old else { break }
        phase = .scrubbingPlayhead(initialFrame: start, currentFrame: frame)
        return .one(.setPlayhead(frame: frame, liveOnly: true))
    case (.scrubbingPlayhead, .rulerUp):
        phase = .idle
    case (.scrubbingPlayhead(let start, _), .rulerCancel), (.scrubbingPlayhead(let start, _), .cancelInteraction):
        phase = .idle
        return .one(.setPlayhead(frame: start, liveOnly: false))
    case (_, .bgDown(let frame, let y)):
        phase = .panning(initialScrollFrame: frame, initialScrollY: y, travel: .zero, moved: false)
    case (.panning(let frame, let y, let old, let moved), .bgMove(let travel)):
        guard travel != old, moved || hypotf(travel.x, travel.y) >= zoomPanDragThreshold else { break }
        phase = .panning(initialScrollFrame: frame, initialScrollY: y, travel: travel, moved: true)
        return .one(.panTo(scrollFrame: frame, scrollY: y, travel: travel))
    case (.panning, .bgUp):
        phase = .idle
    case (.panning(let frame, let y, _, let moved), .bgCancel),
         (.panning(let frame, let y, _, let moved), .cancelInteraction):
        phase = .idle
        if moved { return .one(.restoreViewport(scrollFrame: frame, scrollY: y)) }
    case (_, .clipDown(let id, let kind, let frame, let point, let clips)):
        phase = .draggingClip(txID: id, kind: kind, anchorFrame: frame, anchorPx: point,
                              snapshot: clips, preview: nil, moved: false)
        return .one(.dragBegin(txID: id, kind: kind, anchorFrame: frame, snapshot: clips))
    case (.draggingClip(let id, let kind, let frame, let point, let clips, let preview, let moved),
          .clipMove(let travel, let delta, let target, let bypass)):
        let started = moved || hypotf(travel.x, travel.y) >= zoomPanDragThreshold
        var next = kind
        if case .move(let clip, _) = kind, let target { next = .move(clipID: clip, targetTrackID: target) }
        phase = .draggingClip(txID: id, kind: next, anchorFrame: frame, anchorPx: point,
                              snapshot: clips, preview: preview, moved: started)
        if started {
            return .one(.dragPreview(txID: id, rawDeltaF64: delta, targetTrackID: target, altBypass: bypass))
        }
    case (.draggingClip(let id, let kind, _, _, let clips, let preview, true), .clipUp):
        phase = .idle
        return .one(.dragCommit(txID: id, kind: kind, snapshot: clips, preview: preview))
    case (.draggingClip(let id, let kind, _, _, let clips, _, _), .clipUp),
         (.draggingClip(let id, let kind, _, _, let clips, _, _), .clipCancel),
         (.draggingClip(let id, let kind, _, _, let clips, _, _), .cancelInteraction):
        phase = .idle
        let reason: TimelineRejectReason
        if case .clipCancel(let rejection) = event { reason = rejection } else { reason = .cancelled }
        return .one(.dragReject(txID: id, kind: kind, reason: reason, snapshot: clips))
    default: break
    }
    return .none
}
#endif
