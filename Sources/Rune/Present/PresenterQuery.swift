import RuneMotion

public struct CapturedGesture: Sendable, Equatable {
    public var target: TargetId
    public var targetGeneration: TargetGeneration
    public var layer: RetainedLayerId
    public var layerGeneration: TargetGeneration

    public init(target: TargetId, targetGeneration: TargetGeneration, layer: RetainedLayerId,
                layerGeneration: TargetGeneration) {
        self.target = target
        self.targetGeneration = targetGeneration
        self.layer = layer
        self.layerGeneration = layerGeneration
    }
}

public enum PointerQueryKind: Sendable, Equatable {
    case press, release, hover
    case capturedMove(capture: CapturedGesture)
}

public enum HitStalenessPolicy: Sendable, Equatable {
    case rejectStaleTargets, allowHistorical
}

public struct HitQuery: Sendable {
    public var point: Vec2
    public var eventTimeS: Double
    public var kind: PointerQueryKind
    public var frameHint: FrameId?
    public var expectedTarget: (TargetId, TargetGeneration)?
    public var expectedSurfaceGen: SurfaceGeneration?
    public var expectedDeviceGen: DeviceGeneration?
    public var capturedLocalRect: PresentRect?
    public var allowPredictedFallback: Bool
    public var staleness: HitStalenessPolicy

    public init(point: Vec2, eventTimeS: Double, kind: PointerQueryKind, frameHint: FrameId? = nil,
                expectedTarget: (TargetId, TargetGeneration)? = nil,
                expectedSurfaceGen: SurfaceGeneration? = nil, expectedDeviceGen: DeviceGeneration? = nil,
                capturedLocalRect: PresentRect? = nil, allowPredictedFallback: Bool = true,
                staleness: HitStalenessPolicy = .rejectStaleTargets) {
        self.point = point
        self.eventTimeS = eventTimeS
        self.kind = kind
        self.frameHint = frameHint
        self.expectedTarget = expectedTarget
        self.expectedSurfaceGen = expectedSurfaceGen
        self.expectedDeviceGen = expectedDeviceGen
        self.capturedLocalRect = capturedLocalRect
        self.allowPredictedFallback = allowPredictedFallback
        self.staleness = staleness
    }

    public static func press(_ point: Vec2, eventTimeS: Double) -> Self {
        Self(point: point, eventTimeS: eventTimeS, kind: .press)
    }

    public static func release(_ point: Vec2, eventTimeS: Double) -> Self {
        Self(point: point, eventTimeS: eventTimeS, kind: .release)
    }

    public static func hover(_ point: Vec2, eventTimeS: Double) -> Self {
        Self(point: point, eventTimeS: eventTimeS, kind: .hover)
    }

    public static func capturedMove(_ point: Vec2, eventTimeS: Double, capture: CapturedGesture) -> Self {
        Self(point: point, eventTimeS: eventTimeS, kind: .capturedMove(capture: capture))
    }

    public func withFrameHint(_ frame: FrameId) -> Self { var c = self; c.frameHint = frame; return c }
    public func confirmedOnly() -> Self { var c = self; c.allowPredictedFallback = false; return c }
    public func withStaleness(_ policy: HitStalenessPolicy) -> Self { var c = self; c.staleness = policy; return c }

    public func withExpectedTarget(_ id: TargetId, generation: TargetGeneration) -> Self {
        var c = self
        c.expectedTarget = (id, generation)
        return c
    }

    public func withExpectedSurface(_ generation: SurfaceGeneration) -> Self {
        var c = self
        c.expectedSurfaceGen = generation
        return c
    }

    public func withExpectedDevice(_ generation: DeviceGeneration) -> Self {
        var c = self
        c.expectedDeviceGen = generation
        return c
    }

    public func withCapturedLocalRect(_ rect: PresentRect) -> Self {
        var c = self
        c.capturedLocalRect = rect
        return c
    }
}

public enum HitTimestampTrust: Sendable, Equatable {
    case confirmed, predicted
    case extrapolated(clampedDtS: Double, wasClamped: Bool, baseConfirmed: Bool)
}

public struct HitResult: Sendable, Equatable {
    public var target: TargetId
    public var targetGeneration: TargetGeneration
    public var layer: RetainedLayerId
    public var layerGeneration: TargetGeneration
    public var frameId: FrameId
    public var sceneGen: SceneGeneration
    public var surfaceGen: SurfaceGeneration
    public var deviceGen: DeviceGeneration
    public var dpiScale: Float
    public var windowPoint: Vec2
    public var localPoint: Vec2
    public var trust: HitTimestampTrust

    public init(target: TargetId, targetGeneration: TargetGeneration, layer: RetainedLayerId,
                layerGeneration: TargetGeneration, frameId: FrameId, sceneGen: SceneGeneration,
                surfaceGen: SurfaceGeneration, deviceGen: DeviceGeneration, dpiScale: Float, windowPoint: Vec2,
                localPoint: Vec2, trust: HitTimestampTrust) {
        self.target = target
        self.targetGeneration = targetGeneration
        self.layer = layer
        self.layerGeneration = layerGeneration
        self.frameId = frameId
        self.sceneGen = sceneGen
        self.surfaceGen = surfaceGen
        self.deviceGen = deviceGen
        self.dpiScale = dpiScale
        self.windowPoint = windowPoint
        self.localPoint = localPoint
        self.trust = trust
    }
}

public enum HitRejectReason: Error, Sendable, Equatable {
    case invalidInput, noPresentedFrame
    case frameDiscarded(frameId: FrameId)
    case frameNotFound(frameId: FrameId)
    case futureFrameHint(frameId: FrameId, eventTimeS: Double, frameTimeS: Double)
    case historyEvicted(eventTimeS: Double, oldestTimeS: Double)
    case unconfirmedFrameOnly
    case staleSurfaceGeneration(expected: SurfaceGeneration, actual: SurfaceGeneration)
    case staleDeviceGeneration(expected: DeviceGeneration, actual: DeviceGeneration)
    case staleTargetGeneration(target: TargetId, expected: TargetGeneration, current: TargetGeneration)
    case targetRemoved(target: TargetId, expected: TargetGeneration)
    case staleLayerGeneration(layer: RetainedLayerId, expected: TargetGeneration, current: TargetGeneration)
    case layerRemoved(layer: RetainedLayerId, expected: TargetGeneration)
}

public enum HitOutcome: Sendable, Equatable {
    case hit(HitResult)
    case miss(frameId: FrameId, trust: HitTimestampTrust)
    case rejected(HitRejectReason)
}
