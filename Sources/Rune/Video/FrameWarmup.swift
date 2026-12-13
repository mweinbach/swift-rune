public struct FrameKey: Hashable, Comparable, Sendable {
    public let streamId: UInt64
    public let frame: FrameIndex

    public init(streamId: UInt64, rawFrame: Int64) {
        self.init(streamId: streamId, frame: FrameIndex(rawFrame))
    }

    public static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.streamId, lhs.frame) < (rhs.streamId, rhs.frame)
    }

    public init(streamId: UInt64, frame: FrameIndex) {
        self.streamId = streamId
        self.frame = frame
    }
}

public enum DecodePriority: Int, Sendable, Comparable {
    case cutNeighbor, neighbor, playhead
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

public enum ScrubDirection: Sendable {
    case stationary, forward, backward

    public init(delta: Int64) {
        self = delta > 0 ? .forward : (delta < 0 ? .backward : .stationary)
    }
}

/// A half-open interval of timeline frames backed by one decoder stream.
public struct MediaTimelineClip: Sendable, Hashable {
    public let streamId: UInt64
    public let timeline: Range<FrameIndex>
    public let sourceStart: FrameIndex

    public init?(streamId: UInt64, timeline: Range<FrameIndex>, sourceStart: FrameIndex = .zero) {
        guard !timeline.isEmpty else { return nil }
        self.streamId = streamId
        self.timeline = timeline
        self.sourceStart = sourceStart
    }

    public init?(streamId: UInt64, timelineStart: FrameIndex, timelineEnd: FrameIndex,
                 sourceStart: FrameIndex = .zero) {
        guard timelineStart < timelineEnd else { return nil }
        self.init(streamId: streamId, timeline: timelineStart..<timelineEnd, sourceStart: sourceStart)
    }

    public var timelineStart: FrameIndex { timeline.lowerBound }
    public var timelineEnd: FrameIndex { timeline.upperBound }
    public var length: UInt64 { UInt64(timelineEnd.saturatingSub(timelineStart.rawValue).rawValue) }
    public var isEmpty: Bool { timeline.isEmpty }
    public func contains(_ frame: FrameIndex) -> Bool { timeline.contains(frame) }

    public func sourceFrame(_ frame: FrameIndex) -> FrameIndex? {
        guard timeline.contains(frame) else { return nil }
        return sourceStart.saturatingAdd(frame.saturatingSub(timeline.lowerBound.rawValue).rawValue)
    }
}

public typealias TimelineClip = MediaTimelineClip

public struct NeighborWindow: Sendable, Equatable {
    public let behind, ahead, maxWarmStreams: Int

    public init(behind: Int = 3, ahead: Int = 6, maxWarmStreams: Int = 3) {
        self.behind = max(0, behind)
        self.ahead = max(0, ahead)
        self.maxWarmStreams = max(0, maxWarmStreams)
    }
}

public struct FrameRequest: Sendable, Equatable {
    public let key: FrameKey
    public let timelineFrame: FrameIndex
    public let priority: DecodePriority

    public init(key: FrameKey, timelineFrame: FrameIndex, priority: DecodePriority) {
        self.key = key
        self.timelineFrame = timelineFrame
        self.priority = priority
    }
}

public struct WarmupPlan: Sendable, Equatable {
    public private(set) var playhead: FrameRequest?
    public var activeStream: UInt64? { playhead?.key.streamId }
    public private(set) var warmStreams: [UInt64] = []
    public private(set) var desiredFrames: [FrameRequest] = []
    public internal(set) var missingFrames: [FrameRequest] = []
    public internal(set) var coldStreams: [UInt64] = []
    public internal(set) var cancelledTickets: Int = 0

    /// Visit the playhead first and then alternate leading and trailing frames.
    /// Keep adjacent decoders warm even when the window ends just before a cut.
    public init(playhead: FrameIndex, direction: ScrubDirection, clips: [MediaTimelineClip],
                window: NeighborWindow = NeighborWindow()) {
        guard !clips.isEmpty else { return }
        var seen: Set<FrameKey> = []
        func warm(_ stream: UInt64) {
            if warmStreams.count < window.maxWarmStreams && !warmStreams.contains(stream) {
                warmStreams.append(stream)
            }
        }
        func request(_ offset: Int64) {
            let time = playhead.saturatingAdd(offset)
            guard let clip = clips.first(where: { $0.timeline.contains(time) }),
                  let source = clip.sourceFrame(time) else { return }
            let key = FrameKey(streamId: clip.streamId, frame: source)
            guard seen.insert(key).inserted else { return }
            let priority: DecodePriority = offset == 0 ? .playhead
                : (clip.streamId == activeStream ? .neighbor : .cutNeighbor)
            let request = FrameRequest(key: key, timelineFrame: time, priority: priority)
            if offset == 0 { self.playhead = request }
            desiredFrames.append(request)
            warm(clip.streamId)
        }
        request(0)
        let sign: Int64 = direction == .backward ? -1 : 1
        for step in 0..<max(window.ahead, window.behind) {
            let offset = sign * Int64(step + 1)
            if step < window.ahead { request(offset) }
            if step < window.behind { request(-offset) }
        }
        if warmStreams.count < window.maxWarmStreams {
            // At the signed frame limits several distances can saturate
            // to the same value. Keep the first clip on ties, as for cuts.
            var next: (distance: FrameIndex, stream: UInt64)?
            var previous: (distance: FrameIndex, stream: UInt64)?
            for clip in clips {
                if clip.timelineStart > playhead {
                    let distance = clip.timelineStart.saturatingSub(playhead.rawValue)
                    if next.map({ distance < $0.distance }) ?? true { next = (distance, clip.streamId) }
                } else if clip.timelineEnd <= playhead {
                    let distance = playhead.saturatingSub(clip.timelineEnd.rawValue)
                    if previous.map({ distance < $0.distance }) ?? true { previous = (distance, clip.streamId) }
                }
            }
            let order = direction == .backward ? [previous, next] : [next, previous]
            for case let candidate? in order { warm(candidate.stream) }
        }
        missingFrames = desiredFrames
    }
}

/// Produces the priority-ordered decode requests without consulting a cache.
public func buildWarmupPlan(playhead: FrameIndex, direction: ScrubDirection, clips: [TimelineClip],
                            window: NeighborWindow = NeighborWindow()) -> WarmupPlan {
    WarmupPlan(playhead: playhead, direction: direction, clips: clips, window: window)
}
