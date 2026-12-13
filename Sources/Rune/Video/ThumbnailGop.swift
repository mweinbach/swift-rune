@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public let DEFAULT_FALLBACK_GOP_WINDOW = RationalTime(2, 1)!

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct KeyframeEntry: Sendable, Hashable {
    public let pts: RationalTime
    public var frameIndex: FrameIndex?
    public var byteOffset: UInt64?

    public init(_ pts: RationalTime, frameIndex: FrameIndex? = nil, byteOffset: UInt64? = nil) {
        self.pts = pts
        self.frameIndex = frameIndex
        self.byteOffset = byteOffset
    }

    public func withFrameIndex(_ index: FrameIndex) -> Self {
        var entry = self
        entry.frameIndex = index
        return entry
    }

    public func withByteOffset(_ offset: UInt64) -> Self {
        var entry = self
        entry.byteOffset = offset
        return entry
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct GopRange: Sendable, Hashable {
    public let gopIndex: Int
    public let keyframePts: RationalTime
    public let nextKeyframePts: RationalTime?
    public let keyframeFrame: FrameIndex?
}

/// Sorted keyframes. A target on a boundary belongs to the following group of pictures.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct GopIndex: Sendable, Hashable {
    private static let maxGenerated = 250_000
    public let keyframes: [KeyframeEntry]
    public static let unknown = Self(ordered: [])
    public var isEmpty: Bool { keyframes.isEmpty }
    public var count: Int { keyframes.count }

    private init(ordered: [KeyframeEntry]) { keyframes = ordered }

    public init(entries: [KeyframeEntry]) {
        var sorted: [KeyframeEntry] = []
        for entry in entries.sorted(by: { $0.pts < $1.pts }) where entry.pts >= .zero {
            if sorted.last?.pts != entry.pts { sorted.append(entry) }
        }
        keyframes = sorted
    }

    public static func fromEntries(_ entries: [KeyframeEntry]) -> Self { .init(entries: entries) }
    public static func fromTimestamps(_ times: [RationalTime]) -> Self {
        .init(entries: times.map { KeyframeEntry($0) })
    }

    public static func uniform(gopDuration: RationalTime, mediaDuration: RationalTime) -> Self {
        guard gopDuration > .zero, mediaDuration >= .zero else { return .unknown }
        var entries: [KeyframeEntry] = []
        var pts = RationalTime.zero
        while pts <= mediaDuration && entries.count < maxGenerated {
            entries.append(KeyframeEntry(pts))
            guard let next = pts.checkedAdd(gopDuration), next > pts else { break }
            pts = next
        }
        return .init(ordered: entries)
    }

    public static func fromFrameRate(_ rate: FrameRate, gopFrames: UInt32, totalFrames: UInt64) -> Self {
        guard gopFrames > 0, totalFrames > 0 else { return .unknown }
        var frame: UInt64 = 0
        var entries: [KeyframeEntry] = []
        while frame < totalFrames && entries.count < maxGenerated {
            guard let value = Int64(exactly: frame) else { break }
            let index = FrameIndex(value)
            entries.append(KeyframeEntry(rate.frameTime(index), frameIndex: index))
            frame += UInt64(gopFrames)
        }
        return .init(ordered: entries)
    }

    public func gop(for pts: RationalTime) -> GopRange? {
        guard !keyframes.isEmpty else { return nil }
        var lo = 0, hi = keyframes.count
        while lo < hi {
            let mid = lo + (hi - lo) / 2
            if keyframes[mid].pts <= pts { lo = mid + 1 } else { hi = mid }
        }
        let index = max(0, lo - 1)
        let entry = keyframes[index]
        let end = index + 1 < keyframes.count ? keyframes[index + 1].pts : nil
        return .init(gopIndex: index, keyframePts: entry.pts, nextKeyframePts: end, keyframeFrame: entry.frameIndex)
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct TimestampTarget: Sendable, Hashable {
    public let pts: RationalTime
    public let slots: [Int]
    public let isKeyframe: Bool
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct GopBatch: Sendable, Hashable {
    public let gopIndex: Int
    public let seekPts: RationalTime
    public let nextKeyframePts: RationalTime?
    public let keyframeFrame: FrameIndex?
    public internal(set) var targets: [TimestampTarget]
    public var firstTargetPts: RationalTime? { targets.first?.pts }
    public var lastTargetPts: RationalTime? { targets.last?.pts }
    public var targetCount: Int { targets.count }
    public var slotCount: Int { targets.reduce(0) { $0 + $1.slots.count } }
    public var targetTimestamps: [RationalTime] { targets.map(\.pts) }
    public var seeksSaved: Int { max(0, targets.count - 1) }

    fileprivate func distance(to center: RationalTime) -> RationalTime {
        let first = firstTargetPts ?? seekPts, last = lastTargetPts ?? seekPts
        if center < first { return first.checkedSub(center) ?? .zero }
        if center > last { return center.checkedSub(last) ?? .zero }
        return .zero
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct GopBatchPlan: Sendable, Hashable {
    public let totalSlots: Int
    public let uniqueTimestamps: Int
    public let batches: [GopBatch]
    public let invalidSlots: [Int]
    public var isEmpty: Bool { batches.isEmpty }
    public var totalSeeks: Int { batches.count }
    public var seeksSaved: Int { max(0, uniqueTimestamps - batches.count) }

    public func batchOrder(forViewport center: RationalTime) -> [Int] {
        let distances = batches.map { $0.distance(to: center) }
        return batches.indices.sorted { a, b in
            if distances[a] != distances[b] { return distances[a] < distances[b] }
            if batches[a].seekPts != batches[b].seekPts { return batches[a].seekPts < batches[b].seekPts }
            return a < b
        }
    }
}

/// Coalesce duplicate timestamps, retaining all requested slot indices. Without a keyframe
/// table the fallback window is measured from the first target of each batch.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public func planGopBatches(
    _ timestamps: [RationalTime], index: GopIndex, fallbackGopWindow: RationalTime = DEFAULT_FALLBACK_GOP_WINDOW
) -> GopBatchPlan {
    var slots: [RationalTime: [Int]] = [:]
    var invalid: [Int] = []
    for (slot, pts) in timestamps.enumerated() {
        if pts < .zero { invalid.append(slot) }
        else { slots[pts, default: []].append(slot) }
    }
    var batches: [GopBatch] = []
    for pts in slots.keys.sorted() {
        if let range = index.gop(for: pts) {
            if batches.last?.gopIndex != range.gopIndex {
                batches.append(.init(gopIndex: range.gopIndex, seekPts: range.keyframePts,
                                     nextKeyframePts: range.nextKeyframePts, keyframeFrame: range.keyframeFrame,
                                     targets: []))
            }
        } else {
            let delta = batches.last.flatMap { pts.checkedSub($0.seekPts) }
            if fallbackGopWindow <= .zero || delta == nil || delta! >= fallbackGopWindow {
                batches.append(.init(gopIndex: batches.count, seekPts: pts, nextKeyframePts: nil,
                                     keyframeFrame: nil, targets: []))
            }
        }
        let last = batches.count - 1
        let isKeyframe = pts == batches[last].seekPts
        batches[last].targets.append(.init(pts: pts, slots: slots[pts]!, isKeyframe: isKeyframe))
    }
    return .init(totalSlots: timestamps.count, uniqueTimestamps: slots.count, batches: batches, invalidSlots: invalid)
}
