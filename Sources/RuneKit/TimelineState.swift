#if !RuneKitCoreOnly || RuneKitTimeline
import Foundation
import Rune

public enum ClipTone: Equatable, Sendable {
    case neutral, accent, success, warning, danger, info

    func color(_ k: Kit) -> Color {
        switch self {
        case .neutral: k.c.textMuted
        case .accent: k.c.textAccent
        case .success: k.c.success.icon
        case .warning: k.c.warning.icon
        case .danger: k.c.danger.icon
        case .info: k.c.info.icon
        }
    }
}

public struct TimelineTrack: Sendable, Equatable {
    public let id: String
    public var name: String
    public var height: Float {
        didSet { height = height.isFinite ? max(16, height) : oldValue }
    }
    public var locked: Bool
    public var muted: Bool
    public var solo: Bool
    public var allowOverlap: Bool
    public var tone: ClipTone

    public init(
        _ id: String, _ name: String, height: Float = TimelineDefaults.trackHeight, locked: Bool = false,
        muted: Bool = false, solo: Bool = false, allowOverlap: Bool = false, tone: ClipTone = .neutral
    ) {
        self.id = id
        self.name = name
        self.height = height.isFinite ? max(16, height) : TimelineDefaults.trackHeight
        self.locked = locked
        self.muted = muted
        self.solo = solo
        self.allowOverlap = allowOverlap
        self.tone = tone
    }

    public func height(_ value: Float) -> Self { var copy = self; copy.height = value; return copy }
    public func locked(_ value: Bool = true) -> Self { var copy = self; copy.locked = value; return copy }
    public func muted(_ value: Bool = true) -> Self { var copy = self; copy.muted = value; return copy }
    public func solo(_ value: Bool = true) -> Self { var copy = self; copy.solo = value; return copy }
    public func allowOverlap(_ value: Bool = true) -> Self { var copy = self; copy.allowOverlap = value; return copy }
    public func tone(_ value: ClipTone) -> Self { var copy = self; copy.tone = value; return copy }
}

public struct TimelineClip: Sendable, Equatable {
    public let id: String
    public var trackID: String
    public var label: String
    public var start: Int64 { didSet { start = max(0, start) } }
    public var duration: Int64 { didSet { duration = max(minDuration, duration) } }
    public var sourceIn: Int64 { didSet { sourceIn = max(0, sourceIn) } }
    public var sourceLength: Int64? { didSet { sourceLength = sourceLength.map { max(1, $0) } } }
    public var minDuration: Int64 {
        didSet {
            minDuration = max(1, minDuration)
            duration = max(minDuration, duration)
        }
    }
    public var locked: Bool
    public var tone: ClipTone
    public var color: Color?

    public init(
        _ id: String, trackID: String, start: Int64, duration: Int64, label: String? = nil,
        sourceIn: Int64 = 0, sourceLength: Int64? = nil, minDuration: Int64 = TimelineDefaults.minClipDuration,
        locked: Bool = false, tone: ClipTone = .accent, color: Color? = nil
    ) {
        self.id = id
        self.trackID = trackID
        self.label = label ?? id
        self.start = max(0, start)
        self.duration = max(1, minDuration, duration)
        self.sourceIn = max(0, sourceIn)
        self.sourceLength = sourceLength.map { max(1, $0) }
        self.minDuration = max(1, minDuration)
        self.locked = locked
        self.tone = tone
        self.color = color
    }

    public var end: Int64 { start.timelineAdding(duration) }
    public func snapshot() -> ClipSnapshot { ClipSnapshot(self) }

    public func label(_ value: String) -> Self { var copy = self; copy.label = value; return copy }
    public func sourceIn(_ value: Int64) -> Self { var copy = self; copy.sourceIn = value; return copy }
    public func sourceLength(_ value: Int64) -> Self { var copy = self; copy.sourceLength = value; return copy }
    public func minDuration(_ value: Int64) -> Self { var copy = self; copy.minDuration = value; return copy }
    public func locked(_ value: Bool = true) -> Self { var copy = self; copy.locked = value; return copy }
    public func tone(_ value: ClipTone) -> Self { var copy = self; copy.tone = value; return copy }
    public func color(_ value: Color) -> Self { var copy = self; copy.color = value; return copy }
}

extension Int64 {
    func timelineAdding(_ other: Int64) -> Int64 {
        let (value, overflow) = addingReportingOverflow(other)
        return overflow ? (other > 0 ? .max : .min) : value
    }
}

public struct TimelineMarker: Sendable, Equatable {
    public let id: String
    public let frame: Int64
    public var label: String
    public var tone: ClipTone

    public init(_ id: String, frame: Int64, label: String? = nil, tone: ClipTone = .warning) {
        self.id = id
        self.frame = max(0, frame)
        self.label = label ?? id
        self.tone = tone
    }

    public func label(_ value: String) -> Self { var copy = self; copy.label = value; return copy }
    public func tone(_ value: ClipTone) -> Self { var copy = self; copy.tone = value; return copy }
}

public enum TimelineHit: Sendable, Equatable {
    case clipTrimStart(trackID: String, clipID: String, frame: Int64)
    case clipTrimEnd(trackID: String, clipID: String, frame: Int64)
    case clipBody(trackID: String, clipID: String, frame: Int64)
    case trackEmpty(trackID: String, frame: Int64)
    case empty(frame: Int64)

    public var frame: TimelineFrame {
        switch self {
        case .clipTrimStart(_, _, let frame), .clipTrimEnd(_, _, let frame),
             .clipBody(_, _, let frame), .trackEmpty(_, let frame), .empty(let frame): frame
        }
    }

    public var clipID: String? {
        switch self {
        case let .clipTrimStart(_, id, _), let .clipTrimEnd(_, id, _), let .clipBody(_, id, _): id
        case .trackEmpty, .empty: nil
        }
    }
}

public enum RippleScope: Sendable, Equatable {
    case activeTrack, allUnlockedTracks
}

public enum TimelinePhase: Sendable, Equatable {
    case idle
    case scrubbing(initialFrame: Int64)
    case panning(scrollFrame: Double, scrollY: Float)
    case draggingClip(id: UInt64, kind: TimelineDragKind, snapshot: [ClipSnapshot])
}

/// App-owned timeline model. The viewport excludes the fixed header column and ruler.
public struct TimelineState: Sendable, Equatable {
    public private(set) var tracks: [TimelineTrack] = []
    public internal(set) var clips: [TimelineClip] = []
    public private(set) var markers: [TimelineMarker] = []
    public private(set) var selectedClips: Set<String> = []
    public internal(set) var hoveredClip: String?
    public private(set) var playhead: Int64 = 0
    public private(set) var fps = TimelineDefaults.fps
    let surfaces = TimelineSurfaces()
    var modelViewport = TimelineViewport()
    public var viewport: TimelineViewport {
        var viewport = modelViewport
        viewport.viewportSize = surfaces.size
        return viewport
    }
    public var snapConfig: SnapConfig
    public var rippleScope: RippleScope = .activeTrack
    public var rippleMode = false
    public var trimHandlePx = TimelineDefaults.trimHandlePx {
        didSet { if !trimHandlePx.isFinite || trimHandlePx < 1 { trimHandlePx = oldValue } }
    }
    public internal(set) var interaction: TimelineInteraction = .idle
    public var phase: TimelinePhase { interaction.phase }
    public var activePreview: TimelineDragPreview? { interaction.activePreview }
    public var activeDeltaReadout: String? { activePreview?.deltaReadout }
    var nextTransactionID: UInt64 = 1

    public init(
        fps: Double = TimelineDefaults.fps,
        pxPerFrame: Double = TimelineDefaults.pxPerFrame,
        snapConfig: SnapConfig = SnapConfig()
    ) {
        self.snapConfig = snapConfig
        setFPS(fps)
        setPxPerFrame(pxPerFrame)
    }

    public func withFPS(_ fps: Double) -> Self { var copy = self; copy.setFPS(fps); return copy }
    public func withPxPerFrame(_ scale: Double) -> Self { var copy = self; copy.setPxPerFrame(scale); return copy }
    public func withSnapConfig(_ snap: SnapConfig) -> Self { var copy = self; copy.snapConfig = snap; return copy }
    public mutating func setSnapConfig(_ snap: SnapConfig) { snapConfig = snap }
    public mutating func setSnapEnabled(_ enabled: Bool) { snapConfig.enabled = enabled }
    public mutating func setRippleScope(_ scope: RippleScope) { rippleScope = scope }
    public mutating func setRippleMode(_ enabled: Bool) { rippleMode = enabled }
    public mutating func setTrimHandlePx(_ px: Float) { trimHandlePx = px }

    public mutating func setFPS(_ fps: Double) {
        guard fps.isFinite, fps >= 1, fps != self.fps else { return }
        self.fps = fps
        playheadText.set(formatTimecode(playhead, fps: fps))
        syncIfMounted()
    }

    public mutating func setPlayhead(_ frame: Int64) {
        let next = max(0, frame)
        guard next != playhead else { return }
        playhead = next
        playheadText.set(formatTimecode(playhead, fps: fps))
        syncRulerShape()
        syncOverlayShape()
    }

    public func track(_ id: String) -> TimelineTrack? { tracks.first { $0.id == id } }
    public func clip(_ id: String) -> TimelineClip? { clips.first { $0.id == id } }

    /// Swift callback form of a mutable track borrow. Identity stays stable
    /// when replacing a value so existing clips keep their track.
    @discardableResult
    public mutating func trackMut(_ id: String, _ change: (inout TimelineTrack) -> Void) -> Bool {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return false }
        var track = tracks[i]
        change(&track)
        guard track.id == id else { return false }
        tracks[i] = track
        setScrollY(scrollY)
        syncLanesShape()
        return true
    }

    @discardableResult
    public mutating func clipMut(_ id: String, _ change: (inout TimelineClip) -> Void) -> Bool {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return false }
        var clip = clips[i]
        change(&clip)
        guard clip.id == id else { return false }
        clips[i] = clip
        syncLanesShape()
        return true
    }

    public mutating func addTrack(_ track: TimelineTrack) {
        if let i = tracks.firstIndex(where: { $0.id == track.id }) {
            tracks[i] = track
            setScrollY(scrollY)
        } else {
            tracks.append(track)
        }
        syncLanesShape()
    }

    @discardableResult
    public mutating func removeTrack(_ id: String) -> TimelineTrack? {
        guard let i = tracks.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = tracks.remove(at: i)
        clips.removeAll { $0.trackID == id }
        let remaining = Set(clips.map(\.id))
        selectedClips.formIntersection(remaining)
        if let id = hoveredClip, !remaining.contains(id) { hoveredClip = nil }
        setScrollY(scrollY)
        syncLanesShape()
        return removed
    }

    public mutating func addClip(_ clip: TimelineClip) {
        if let i = clips.firstIndex(where: { $0.id == clip.id }) { clips[i] = clip }
        else { clips.append(clip) }
        syncLanesShape()
    }

    @discardableResult
    public mutating func removeClip(_ id: String) -> TimelineClip? {
        guard let i = clips.firstIndex(where: { $0.id == id }) else { return nil }
        selectedClips.remove(id)
        if hoveredClip == id { hoveredClip = nil }
        defer { syncLanesShape() }
        return clips.remove(at: i)
    }

    public mutating func addMarker(_ marker: TimelineMarker) {
        if let i = markers.firstIndex(where: { $0.id == marker.id }) { markers[i] = marker }
        else { markers.append(marker) }
        syncRulerShape()
        syncOverlayShape()
    }

    @discardableResult
    public mutating func removeMarker(_ id: String) -> TimelineMarker? {
        guard let i = markers.firstIndex(where: { $0.id == id }) else { return nil }
        defer {
            syncRulerShape()
            syncOverlayShape()
        }
        return markers.remove(at: i)
    }

    public func isClipSelected(_ id: String) -> Bool { selectedClips.contains(id) }

    @discardableResult
    public mutating func selectClip(_ id: String, additive: Bool = false) -> Bool {
        guard clip(id) != nil else { return false }
        if !additive {
            guard selectedClips != [id] else { return false }
            selectedClips = [id]
        } else if !selectedClips.insert(id).inserted {
            selectedClips.remove(id)
        }
        syncLanesShape()
        return true
    }

    @discardableResult
    public mutating func clearSelection() -> Bool {
        guard !selectedClips.isEmpty else { return false }
        selectedClips.removeAll()
        syncLanesShape()
        return true
    }

    var visibleBands: [(index: Int, track: TimelineTrack, y: Float)] {
        var bands: [(Int, TimelineTrack, Float)] = []
        let height = viewport.viewportSize.y
        var y = -scrollY
        for (i, track) in tracks.enumerated() {
            if y >= height { break }
            if y + track.height > 0 { bands.append((i, track, y)) }
            y += track.height
        }
        return bands
    }

    public func visibleClipIDs(overscanPx: Float = 0) -> [String] {
        let ids = Set(visibleBands.map { $0.track.id })
        let range = visibleFrameRange(overscanPx: overscanPx)
        return clips.compactMap {
            ids.contains($0.trackID) && $0.end >= range.lowerBound && $0.start <= range.upperBound ? $0.id : nil
        }
    }

    public func trackAtY(_ y: Float) -> TimelineTrack? {
        var offset = y + scrollY
        guard offset.isFinite, offset >= 0 else { return nil }
        for track in tracks {
            if offset < track.height { return track }
            offset -= track.height
        }
        return nil
    }

    @discardableResult
    public mutating func updateHover(_ x: Float, _ y: Float) -> Bool {
        let id = hitTest(x, y).clipID
        guard id != hoveredClip else { return false }
        hoveredClip = id
        syncLanesShape()
        return true
    }

    @discardableResult
    public mutating func clearHover() -> Bool {
        guard hoveredClip != nil else { return false }
        hoveredClip = nil
        syncLanesShape()
        return true
    }

    public func hitTest(_ x: Float, _ y: Float) -> TimelineHit {
        let frame = xToFrame(x)
        guard x.isFinite, let track = trackAtY(y) else { return .empty(frame: frame) }
        // Keep the two-point hit extension for isolated trims, but a
        // neighbouring clip's extension must not steal the visible handle
        // under the pointer. Actual overlaps still prefer the topmost clip.
        var extended: TimelineHit?
        for clip in clips.reversed() where clip.trackID == track.id {
            let x0 = frameToX(Double(clip.start)), x1 = frameToX(Double(clip.end))
            guard x >= x0 - 2, x <= x1 + 2 else { continue }
            let handle = min(trimHandlePx, (x1 - x0) / 3)
            let hit: TimelineHit
            if x1 - x0 >= 6 && x <= x0 + handle {
                hit = .clipTrimStart(trackID: track.id, clipID: clip.id, frame: frame)
            } else if x1 - x0 >= 6 && x >= x1 - handle {
                hit = .clipTrimEnd(trackID: track.id, clipID: clip.id, frame: frame)
            } else {
                hit = .clipBody(trackID: track.id, clipID: clip.id, frame: frame)
            }
            if x >= x0 && x <= x1 { return hit }
            if extended == nil { extended = hit }
        }
        return extended ?? .trackEmpty(trackID: track.id, frame: frame)
    }
}
#endif
