import RuneMotion

public let POSE_VIRTUAL_REBASE_LIMIT_PT: Double = 131_072
public let POSE_MAX_REARM_COMMITS: UInt8 = 16

/// Range of logical vertical offsets retaining the last delivered scroll
/// observer values. Endpoints describe exact Double values, before pixel snapping.
public struct ScrollThresholdBounds: Equatable, Sendable {
    public var scrollMaxYPt: Double
    public var minPt: Double
    public var maxPt: Double
    public var minInclusive: Bool
    public var maxInclusive: Bool

    public init(scrollMaxYPt: Double = .infinity, minPt: Double = -.infinity, maxPt: Double = .infinity,
                minInclusive: Bool = true, maxInclusive: Bool = true) {
        self.scrollMaxYPt = scrollMaxYPt
        self.minPt = minPt
        self.maxPt = maxPt
        self.minInclusive = minInclusive
        self.maxInclusive = maxInclusive
    }

    public static let unconstrained = Self()

    public var isConstrained: Bool { scrollMaxYPt.isFinite || minPt > -.infinity || maxPt < .infinity }

    public func admits(_ scrollY: Double) -> Bool {
        guard scrollY.isFinite, scrollMaxYPt >= 0, !minPt.isNaN, !maxPt.isNaN else { return false }
        let y = scrollMaxYPt.isFinite ? min(max(0, scrollY), scrollMaxYPt) : scrollY
        return (minInclusive ? y >= minPt : y > minPt) && (maxInclusive ? y <= maxPt : y < maxPt)
    }
}

/// Captures the precise ranges that can scroll without changing mounted rows
/// or notifying a visible-row observer. All list calculations stay in Double.
public struct VirtualWindowCertificate: Sendable, Equatable {
    public var ownerNode: NodeId
    public var listNode: NodeId
    public var commitGen: UInt64
    public var nodesGen: UInt64
    public var keysGen: UInt64
    public var layoutGen: UInt64
    public var extentsGen: UInt64
    public var totalRows: Int
    public var mountedStart: Int
    public var mountedEnd: Int
    public var contentOrigin: Vec2
    public var viewport: PresentRect
    public var dpiScale: Float
    public var listTopPt: Double
    public var listPadTopPt: Double
    public var listViewportPt: Double
    public var scrollMaxYPt: Double
    public var maxListOffsetPt: Double
    public var edgePt: Double
    public var mountedStartEndPt: Double
    public var mountedEndStartPt: Double
    public var paintedInterval: PopulatedRange
    public var hasVisibleRowsObserver: Bool
    public var observedVisibleStart: Int
    public var observedVisibleEnd: Int
    public var visibleOffsetMinPt: Double
    public var visibleOffsetMaxExclPt: Double
    public var visibleBottomMinExclPt: Double
    public var visibleBottomMaxInclPt: Double
    public var offsetMinPt: Double
    public var offsetMaxPt: Double
    public var offsetMinInclusive: Bool
    public var offsetMaxInclusive: Bool

    public init(ownerNode: NodeId, listNode: NodeId, commitGen: UInt64 = 0, nodesGen: UInt64 = 0,
                keysGen: UInt64 = 0, layoutGen: UInt64 = 0, extentsGen: UInt64 = 0, totalRows: Int = 0,
                mountedStart: Int = 0, mountedEnd: Int = 0, contentOrigin: Vec2 = .zero, viewport: PresentRect,
                dpiScale: Float = 1, listTopPt: Double = 0, listPadTopPt: Double = 0, listViewportPt: Double,
                scrollMaxYPt: Double = 0, maxListOffsetPt: Double = 0, edgePt: Double = 0,
                mountedStartEndPt: Double = 0, mountedEndStartPt: Double = 0, paintedInterval: PopulatedRange,
                hasVisibleRowsObserver: Bool = false, observedVisibleStart: Int = 0, observedVisibleEnd: Int = 0,
                visibleOffsetMinPt: Double = 0, visibleOffsetMaxExclPt: Double = 0,
                visibleBottomMinExclPt: Double = 0, visibleBottomMaxInclPt: Double = 0,
                offsetMinPt: Double = -.infinity, offsetMaxPt: Double = .infinity,
                offsetMinInclusive: Bool = true, offsetMaxInclusive: Bool = true) {
        self.ownerNode = ownerNode
        self.listNode = listNode
        self.commitGen = commitGen
        self.nodesGen = nodesGen
        self.keysGen = keysGen
        self.layoutGen = layoutGen
        self.extentsGen = extentsGen
        self.totalRows = totalRows
        self.mountedStart = mountedStart
        self.mountedEnd = mountedEnd
        self.contentOrigin = contentOrigin
        self.viewport = viewport
        self.dpiScale = dpiScale
        self.listTopPt = listTopPt
        self.listPadTopPt = listPadTopPt
        self.listViewportPt = listViewportPt
        self.scrollMaxYPt = scrollMaxYPt
        self.maxListOffsetPt = maxListOffsetPt
        self.edgePt = edgePt
        self.mountedStartEndPt = mountedStartEndPt
        self.mountedEndStartPt = mountedEndStartPt
        self.paintedInterval = paintedInterval
        self.hasVisibleRowsObserver = hasVisibleRowsObserver
        self.observedVisibleStart = observedVisibleStart
        self.observedVisibleEnd = observedVisibleEnd
        self.visibleOffsetMinPt = visibleOffsetMinPt
        self.visibleOffsetMaxExclPt = visibleOffsetMaxExclPt
        self.visibleBottomMinExclPt = visibleBottomMinExclPt
        self.visibleBottomMaxInclPt = visibleBottomMaxInclPt
        self.offsetMinPt = offsetMinPt
        self.offsetMaxPt = offsetMaxPt
        self.offsetMinInclusive = offsetMinInclusive
        self.offsetMaxInclusive = offsetMaxInclusive
    }

    public func listOffsetAt(_ scrollY: Double) -> Double { max(0, scrollY - listTopPt) }

    public func needsWindowAt(_ listOffset: Double) -> Bool {
        guard totalRows > 0 else { return false }
        return (mountedStart > 0 && listOffset < mountedStartEndPt + edgePt)
            || (mountedEnd < totalRows && listOffset + listViewportPt > mountedEndStartPt - edgePt)
    }

    public func viewportUncoveredAt(_ listOffset: Double) -> Bool {
        guard totalRows > 0 else { return false }
        let offset = min(listOffset, maxListOffsetPt)
        return (mountedStart > 0 && offset < mountedStartEndPt)
            || (mountedEnd < totalRows && offset + listViewportPt > mountedEndStartPt)
    }

    public func preservesVisibleRangeAt(_ listOffset: Double) -> Bool {
        guard hasVisibleRowsObserver else { return true }
        let offset = min(maxListOffsetPt, max(0, listOffset)), bottom = offset + listViewportPt
        return offset >= visibleOffsetMinPt && offset < visibleOffsetMaxExclPt
            && bottom > visibleBottomMinExclPt && bottom <= visibleBottomMaxInclPt
    }

    private var validMount: Bool {
        totalRows > 0 && mountedStart >= 0 && mountedStart < mountedEnd && mountedEnd <= totalRows
            && listViewportPt.isFinite && listViewportPt > 0
            && listTopPt.isFinite && listTopPt >= 0 && scrollMaxYPt.isFinite && scrollMaxYPt >= 0
    }

    public func validateStatic(rootNode: NodeId, viewport: PresentRect, dpiScale: Float) -> Bool {
        guard validMount, ownerNode == rootNode, ownerNode != listNode, self.viewport == viewport,
              presentScale(dpiScale).bitPattern == presentScale(self.dpiScale).bitPattern,
              contentOrigin.x.isFinite, contentOrigin.y.isFinite,
              listPadTopPt.isFinite, listPadTopPt >= 0, maxListOffsetPt.isFinite, maxListOffsetPt >= 0,
              edgePt.isFinite, edgePt >= 0, mountedStartEndPt.isFinite, mountedEndStartPt.isFinite,
              offsetMinPt < offsetMaxPt || (offsetMinPt == offsetMaxPt && offsetMinInclusive && offsetMaxInclusive)
        else {
            return false
        }
        return !hasVisibleRowsObserver || (observedVisibleStart >= 0 && observedVisibleStart <= observedVisibleEnd
                                          && observedVisibleEnd <= totalRows)
    }

    public func preservesOffsetBoundsAt(_ scrollY: Double) -> Bool {
        ScrollThresholdBounds(minPt: offsetMinPt, maxPt: offsetMaxPt,
                              minInclusive: offsetMinInclusive, maxInclusive: offsetMaxInclusive).admits(scrollY)
    }

    public func admitsScrollOffset(scrollX: Double, scrollY: Double, viewportSize: Vec2) -> Bool {
        admitsVisualScrollOffset(scrollX: scrollX, scrollY: scrollY, viewportSize: viewportSize)
            && preservesOffsetBoundsAt(min(scrollMaxYPt, max(0, scrollY)))
    }

    public func admitsVisualScrollOffset(scrollX: Double, scrollY: Double, viewportSize: Vec2) -> Bool {
        guard validMount, scrollX.isFinite, scrollY.isFinite, viewportSize.x.isFinite,
              viewportSize.y.isFinite, viewportSize.y > 0, abs(scrollX) <= 1e-3,
              scrollY >= -1e-3, scrollY <= scrollMaxYPt + 1e-3, scrollY < POSE_VIRTUAL_REBASE_LIMIT_PT,
              abs(Double(viewportSize.y) - listViewportPt) <= 0.5 else { return false }
        let y = min(scrollMaxYPt, max(0, scrollY))
        guard paintedInterval.maxY > paintedInterval.minY,
              Float(y) >= paintedInterval.minY - 1e-3,
              Float(y) + viewportSize.y <= paintedInterval.maxY + 1e-3 else { return false }
        let offset = listOffsetAt(y)
        return !needsWindowAt(offset) && !viewportUncoveredAt(offset) && preservesVisibleRangeAt(offset)
    }

    // Pixel rounding must not change the observer's side of a threshold.
    // Both samples must still land entirely within the painted rows.
    func admits(raw: Vec2, snapped: Vec2, viewport: Vec2) -> Bool {
        admitsScrollOffset(scrollX: Double(raw.x), scrollY: Double(raw.y), viewportSize: viewport)
            && admitsVisualScrollOffset(scrollX: Double(snapped.x), scrollY: Double(snapped.y), viewportSize: viewport)
    }
}

extension ArmedPoseLayer {
    func validateVirtualSample(_ input: PoseFrameInput) throws(PoseRejectReason) {
        guard let certificate = virtualWindow else { return }
        guard certificate.validateStatic(rootNode: rootNode, viewport: input.viewport, dpiScale: input.dpiScale)
        else { throw .generationMismatch }
        let viewport = input.sample.localBounds.size
        guard certificate.admits(raw: input.sample.scrollOffset, snapped: input.sample.snappedScrollOffset,
                                 viewport: viewport) else { throw .outsidePaintedCoverage }
    }
}
