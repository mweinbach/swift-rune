#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Rune

public enum TimelineDragKind: Sendable, Equatable {
    case move(clipID: String, targetTrackID: String)
    case trimStart(clipID: String, ripple: Bool = false)
    case trimEnd(clipID: String, ripple: Bool = false)

    public var clipID: String {
        switch self {
        case .move(let id, _), .trimStart(let id, _), .trimEnd(let id, _): id
        }
    }

    public var isRipple: Bool {
        switch self {
        case .move: false
        case .trimStart(_, let ripple), .trimEnd(_, let ripple): ripple
        }
    }
}

public struct ClipSnapshot: Sendable, Equatable {
    public let clipID: String
    public var trackID: String
    public var start: Int64
    public var duration: Int64
    public var sourceIn: Int64
    public var end: Int64 { start.timelineAdding(duration) }

    public init(_ clip: TimelineClip) {
        clipID = clip.id
        trackID = clip.trackID
        start = clip.start
        duration = clip.duration
        sourceIn = clip.sourceIn
    }
}

public struct ClipDiff: Sendable, Equatable {
    public let before: ClipSnapshot
    public let after: ClipSnapshot
    public let isRipple: Bool
    public var clipID: String { before.clipID }
    public var isNoop: Bool { before == after }
    public var afterEnd: Int64 { after.end }
    public var beforeTrackID: String { before.trackID }
    public var afterTrackID: String { after.trackID }
    public var beforeStart: Int64 { before.start }
    public var afterStart: Int64 { after.start }
    public var beforeDuration: Int64 { before.duration }
    public var afterDuration: Int64 { after.duration }
    public var beforeSourceIn: Int64 { before.sourceIn }
    public var afterSourceIn: Int64 { after.sourceIn }

    public init(before: ClipSnapshot, after: ClipSnapshot, isRipple: Bool) {
        self.before = before
        self.after = after
        self.isRipple = isRipple
    }
}

public enum TimelineRejectReason: Error, Sendable, Equatable {
    case trackLocked(String), clipLocked(String)
    case overlapConflict(clipID: String, blockingClipID: String)
    case negativeFrame(clipID: String, attemptedStart: Int64)
    case belowMinDuration(clipID: String, minDuration: Int64, attemptedDuration: Int64)
    case beyondSourceMedia(clipID: String, attemptedIn: Int64, attemptedEnd: Int64, sourceLength: Int64)
    case targetTrackMissing(String), clipMissing(String)
    case cancelled, custom(String)
}

extension TimelineRejectReason: CustomStringConvertible {
    public var description: String {
        switch self {
        case .trackLocked(let track): "track '\(track)' is locked"
        case .clipLocked(let clip): "clip '\(clip)' is locked"
        case .overlapConflict(let clip, let other): "clip '\(clip)' overlaps '\(other)'"
        case .negativeFrame(let clip, let start): "clip '\(clip)' would start before frame 0 (\(start))"
        case .belowMinDuration(let clip, let minimum, let duration):
            "clip '\(clip)' duration \(duration) is below minimum \(minimum)"
        case .beyondSourceMedia(let clip, let start, let end, let length):
            "clip '\(clip)' range [\(start), \(end)) exceeds source length \(length)"
        case .targetTrackMissing(let track): "target track '\(track)' does not exist"
        case .clipMissing(let clip): "clip '\(clip)' does not exist"
        case .cancelled: "drag cancelled"
        case .custom(let message): message
        }
    }
}

public struct TimelineDragPreview: Sendable, Equatable {
    public let kind: TimelineDragKind
    public let rawDelta: Int64
    public let delta: Int64
    public let snap: SnapMatch?
    public let altBypass: Bool
    public let primaryDiff: ClipDiff
    public let rippleDiffs: [ClipDiff]
    public fileprivate(set) var rejection: TimelineRejectReason?
    public var isValid: Bool { rejection == nil }
    public var allDiffs: [ClipDiff] { [primaryDiff] + rippleDiffs }
    public var deltaReadout: String { formatFrameDelta(delta) }
}

public enum TimelineDragTransaction: Sendable, Equatable {
    case begin(id: UInt64, kind: TimelineDragKind, anchorFrame: Int64, snapshot: [ClipSnapshot])
    case preview(id: UInt64, preview: TimelineDragPreview)
    case commit(id: UInt64, kind: TimelineDragKind, delta: Int64, diffs: [ClipDiff])
    case reject(id: UInt64, kind: TimelineDragKind, reason: TimelineRejectReason, restored: [ClipSnapshot])
}

public typealias DragValidator = (TimelineDragPreview) -> String?

extension TimelineState {
    public func collectSnapCandidates(excluding id: String) -> [SnapCandidate] {
        var targets: [SnapCandidate] = []
        if snapConfig.snapToPlayhead {
            targets.append(SnapCandidate(frame: playhead, source: .playhead))
        }
        if snapConfig.snapToMarkers {
            targets += markers.map { SnapCandidate(frame: $0.frame, source: .marker($0.id)) }
        }
        if snapConfig.snapToClips {
            for clip in clips where clip.id != id {
                targets.append(SnapCandidate(frame: clip.start, source: .clipStart(clip.id)))
                targets.append(SnapCandidate(frame: clip.end, source: .clipEnd(clip.id)))
            }
        }
        if snapConfig.snapToGrid {
            for tick in visibleRulerTicks() where tick.major {
                targets.append(SnapCandidate(frame: tick.frame, source: .grid))
            }
        }
        return targets
    }

    /// Snapshot the primary clip and the downstream clips in ripple scope exactly once.
    @discardableResult
    public mutating func beginDrag(
        _ kind: TimelineDragKind, anchorFrame: Int64
    ) throws(TimelineRejectReason) -> TimelineDragTransaction {
        guard let clip = clip(kind.clipID) else { throw .clipMissing(kind.clipID) }
        guard phase == .idle else { throw .custom("Another timeline interaction is active") }
        let snapshot = captureSnapshot(kind, clip: clip)
        let id = allocateTransactionID()
        interaction = .draggingClip(txID: id, kind: kind, anchorFrame: anchorFrame, anchorPx: .zero,
                                    snapshot: snapshot, preview: nil, moved: true)
        readoutText.set("Δ 0f")
        return .begin(id: id, kind: kind, anchorFrame: anchorFrame, snapshot: snapshot)
    }

    func captureSnapshot(_ kind: TimelineDragKind, clip: TimelineClip) -> [ClipSnapshot] {
        var snapshot = [ClipSnapshot(clip)]
        if kind.isRipple {
            let scope: Set<String> = rippleScope == .activeTrack
                ? [clip.trackID] : Set(tracks.filter { !$0.locked }.map(\.id))
            for candidate in clips where candidate.id != clip.id && candidate.start >= clip.end
                && scope.contains(candidate.trackID) {
                snapshot.append(ClipSnapshot(candidate))
            }
        }
        return snapshot
    }

    mutating func allocateTransactionID() -> UInt64 {
        let id = nextTransactionID
        nextTransactionID = max(1, id &+ 1)
        return id
    }

    @discardableResult
    public mutating func previewDrag(
        _ rawDelta: Double, targetTrackID: String? = nil, altBypass: Bool = false, validator: DragValidator? = nil
    ) -> TimelineDragTransaction? {
        guard case let .draggingClip(id, originalKind, anchor, point, snapshot, _, _) = interaction else { return nil }
        guard let before = snapshot.first, clip(before.clipID) != nil else {
            return rejectDrag(.clipMissing(originalKind.clipID))
        }
        var kind = originalKind
        let edges: [Int64]
        switch kind {
        case .move:
            if let targetTrackID { kind = .move(clipID: before.clipID, targetTrackID: targetTrackID) }
            edges = [before.start, before.end]
        case .trimStart: edges = [before.start]
        case .trimEnd: edges = [before.end]
        }
        let snap = snapConfig.enabled && !altBypass ? findBestSnap(
            edges.map { (Double($0) + rawDelta, $0) },
            candidates: collectSnapCandidates(excluding: before.clipID),
            pxPerFrame: pxPerFrame, thresholdPx: snapConfig.thresholdPx
        ) : nil
        let delta = snap?.delta ?? quantizeDelta(rawDelta)
        var after = before
        var shift = delta
        switch kind {
        case .move(_, let target):
            after.trackID = target
            after.start = before.start.timelineAdding(delta)
        case .trimStart(_, let ripple):
            shift = delta == .min ? .max : -delta
            if !ripple { after.start = before.start.timelineAdding(delta) }
            after.duration = before.duration.timelineAdding(shift)
            after.sourceIn = before.sourceIn.timelineAdding(delta)
        case .trimEnd:
            after.duration = before.duration.timelineAdding(delta)
        }
        var ripple: [ClipDiff] = shift == 0 ? [] : snapshot.dropFirst().map { item in
            var next = item
            next.start = item.start.timelineAdding(shift)
            return ClipDiff(before: item, after: next, isRipple: true)
        }
        ripple.sort { ($0.before.start, $0.clipID) < ($1.before.start, $1.clipID) }
        var preview = TimelineDragPreview(
            kind: kind, rawDelta: quantizeDelta(rawDelta), delta: delta, snap: snap?.match,
            altBypass: altBypass, primaryDiff: ClipDiff(before: before, after: after, isRipple: false),
            rippleDiffs: ripple, rejection: nil
        )
        preview.rejection = validate(preview)
        if preview.isValid, let message = validator?(preview) { preview.rejection = .custom(message) }
        interaction = .draggingClip(txID: id, kind: kind, anchorFrame: anchor, anchorPx: point,
                                    snapshot: snapshot, preview: preview, moved: true)
        readoutText.set(preview.deltaReadout)
        syncLanesShape()
        syncOverlayShape()
        return .preview(id: id, preview: preview)
    }

    /// Validate the *resulting* tracks, allowing a ripple to occupy space vacated in the same edit.
    private func validate(_ preview: TimelineDragPreview) -> TimelineRejectReason? {
        let original = Dictionary(uniqueKeysWithValues: clips.map { ($0.id, $0) })
        let lanes = Dictionary(uniqueKeysWithValues: tracks.map { ($0.id, $0) })
        var overrides: [String: ClipSnapshot] = [:]
        var touched: Set<String> = []
        for diff in preview.allDiffs {
            let id = diff.clipID
            guard let clip = original[id] else { return .clipMissing(id) }
            if clip.locked { return .clipLocked(id) }
            if ClipSnapshot(clip) != diff.before { return .custom("Clip changed during drag") }
            let proposed = diff.after
            for trackID in [clip.trackID, proposed.trackID] {
                guard let track = lanes[trackID] else { return .targetTrackMissing(trackID) }
                if track.locked { return .trackLocked(trackID) }
            }
            if proposed.start < 0 { return .negativeFrame(clipID: id, attemptedStart: proposed.start) }
            if proposed.duration < clip.minDuration {
                return .belowMinDuration(clipID: id, minDuration: clip.minDuration, attemptedDuration: proposed.duration)
            }
            let sourceEnd = proposed.sourceIn.timelineAdding(proposed.duration)
            if proposed.sourceIn < 0 || sourceEnd > (clip.sourceLength ?? .max) {
                return .beyondSourceMedia(
                    clipID: id, attemptedIn: proposed.sourceIn, attemptedEnd: sourceEnd,
                    sourceLength: clip.sourceLength ?? clip.sourceIn.timelineAdding(clip.duration)
                )
            }
            overrides[id] = proposed
            if lanes[proposed.trackID]?.allowOverlap == false { touched.insert(proposed.trackID) }
        }
        var intervals: [String: [ClipSnapshot]] = [:]
        for clip in clips {
            let item = overrides[clip.id] ?? ClipSnapshot(clip)
            if touched.contains(item.trackID) { intervals[item.trackID, default: []].append(item) }
        }
        for trackID in touched.sorted() {
            let ordered = (intervals[trackID] ?? []).sorted { ($0.start, $0.end) < ($1.start, $1.end) }
            for (a, b) in zip(ordered, ordered.dropFirst()) where a.end > b.start {
                let first = a.clipID == preview.kind.clipID
                return .overlapConflict(clipID: first ? a.clipID : b.clipID, blockingClipID: first ? b.clipID : a.clipID)
            }
        }
        return nil
    }

    @discardableResult
    public mutating func commitDrag() -> TimelineDragTransaction? {
        guard case .draggingClip(let id, let kind, let snapshot) = phase else { return nil }
        let preview = activePreview
        interaction = .idle
        return finalizeDrag(id: id, kind: kind, snapshot: snapshot, preview: preview)
    }

    /// Revalidate on release. While a pointer is captured the app can still
    /// lock tracks, replace a clip, or change the duration of its source.
    mutating func finalizeDrag(
        id: UInt64, kind: TimelineDragKind, snapshot: [ClipSnapshot], preview: TimelineDragPreview?
    ) -> TimelineDragTransaction {
        guard let preview else { return finishRejection(id, kind, snapshot, .cancelled) }
        if let reason = preview.rejection ?? validate(preview) {
            return finishRejection(id, kind, snapshot, reason)
        }
        let diffs = preview.allDiffs.filter { !$0.isNoop }
        let changes = Dictionary(uniqueKeysWithValues: diffs.map { ($0.clipID, $0.after) })
        for i in clips.indices {
            guard let next = changes[clips[i].id] else { continue }
            clips[i].trackID = next.trackID
            clips[i].start = next.start
            clips[i].duration = next.duration
            clips[i].sourceIn = next.sourceIn
        }
        readoutText.set("")
        syncIfMounted()
        return .commit(id: id, kind: kind, delta: preview.delta, diffs: diffs)
    }

    @discardableResult
    public mutating func rejectDrag(_ reason: TimelineRejectReason) -> TimelineDragTransaction? {
        guard case .draggingClip(let id, let kind, let snapshot) = phase else { return nil }
        interaction = .idle
        return finishRejection(id, kind, snapshot, reason)
    }

    func finishRejection(
        _ id: UInt64, _ kind: TimelineDragKind, _ snapshot: [ClipSnapshot], _ reason: TimelineRejectReason
    ) -> TimelineDragTransaction {
        readoutText.set("")
        syncLanesShape()
        syncOverlayShape()
        return .reject(id: id, kind: kind, reason: reason, restored: snapshot)
    }

    @discardableResult
    public mutating func cancelInteraction() -> TimelineDragTransaction? {
        var tx = Tx()
        return cancelInteraction(&tx).first
    }

    @discardableResult
    public mutating func cancelInteraction(_ tx: inout Tx) -> [TimelineDragTransaction] {
        stepInteraction(.cancelInteraction, tx: &tx)
    }
}
#endif
