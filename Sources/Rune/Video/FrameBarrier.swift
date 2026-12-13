public enum ReadinessKind: Sendable, Hashable, CustomStringConvertible {
    case videoDecoder, image, font

    public var description: String {
        switch self {
        case .videoDecoder: "video decoder"
        case .image: "image"
        case .font: "font"
        }
    }
}

@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct SeekReceipt: Sendable, Hashable {
    public let frame: FrameIndex
    public let presentationTime: RationalTime
    public let generation: UInt64
}

public struct ReadinessToken: Sendable, Hashable {
    public let id: Int
    public let generation: UInt64
    public let frame: FrameIndex
    public let kind: ReadinessKind
}

public enum BarrierStatus: Sendable, Equatable {
    case pending(remaining: Int)
    case ready
    case failed(failed: Int, remaining: Int)

    public var isReady: Bool { self == .ready }
    public var isPending: Bool {
        if case .pending = self { return true }
        return false
    }
    public var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
    public var isFinished: Bool {
        switch self {
        case .ready, .failed(_, 0): true
        default: false
        }
    }
}

public enum TokenResolution: Sendable, Equatable {
    case applied(BarrierStatus)
    case duplicate(BarrierStatus)
    case stale

    public var isStale: Bool { self == .stale }
    public var status: BarrierStatus? {
        switch self {
        case .applied(let status), .duplicate(let status): status
        case .stale: nil
        }
    }
}

public struct BarrierFailure: Sendable, Equatable {
    public let token: ReadinessToken
    public let reason: String
}

/// Each seek gets its own generation. Late replies from superseded seeks cannot settle this one.
@available(macOS 15, iOS 18, tvOS 18, watchOS 11, visionOS 2, *)
public struct FrameBarrier: Sendable {
    public let receipt: SeekReceipt
    public var frame: FrameIndex { receipt.frame }
    public var generation: UInt64 { receipt.generation }
    public var presentationTime: RationalTime { receipt.presentationTime }

    private var entries: [(token: ReadinessToken, resolved: Bool, failure: String?)] = []

    /// Failures follow registration order, independent of worker completion order.
    public var failures: [BarrierFailure] {
        entries.compactMap { entry in
            entry.failure.map { BarrierFailure(token: entry.token, reason: $0) }
        }
    }
    public var isReady: Bool { status.isReady }
    public var isFinished: Bool { status.isFinished }
    public private(set) var pendingCount = 0
    public var totalCount: Int { entries.count }
    public private(set) var failedCount = 0
    public var readyCount: Int { totalCount - pendingCount - failedCount }
    public var status: BarrierStatus {
        if failedCount > 0 { return .failed(failed: failedCount, remaining: pendingCount) }
        return pendingCount == 0 ? .ready : .pending(remaining: pendingCount)
    }

    public init(frame: FrameIndex, presentationTime: RationalTime, generation: UInt64) {
        receipt = SeekReceipt(frame: frame, presentationTime: presentationTime, generation: generation)
    }

    public func pendingByKind(_ kind: ReadinessKind) -> Int {
        entries.count { !$0.resolved && $0.token.kind == kind }
    }

    public mutating func register(_ kind: ReadinessKind) -> ReadinessToken {
        let token = ReadinessToken(id: entries.count + 1, generation: generation, frame: frame, kind: kind)
        entries.append((token, false, nil))
        pendingCount += 1
        return token
    }

    public mutating func registerMany(_ kinds: [ReadinessKind]) -> [ReadinessToken] {
        kinds.map { register($0) }
    }

    @discardableResult
    public mutating func markReady(_ token: ReadinessToken) -> TokenResolution {
        resolve(token, failure: nil)
    }

    @discardableResult
    public mutating func markFailed(_ token: ReadinessToken, reason: String) -> TokenResolution {
        resolve(token, failure: reason)
    }

    private mutating func resolve(_ token: ReadinessToken, failure: String?) -> TokenResolution {
        guard token.id > 0, token.id <= entries.count, entries[token.id - 1].token == token else { return .stale }
        guard !entries[token.id - 1].resolved else { return .duplicate(status) }
        entries[token.id - 1].resolved = true
        pendingCount -= 1
        if let failure {
            entries[token.id - 1].failure = failure
            failedCount += 1
        }
        return .applied(status)
    }
}
