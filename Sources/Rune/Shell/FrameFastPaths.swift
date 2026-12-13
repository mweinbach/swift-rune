// Cumulative per-window counters. A producer id or epoch change breaks
// continuity, even when a replacement renderer already has larger totals.
private extension UInt64 {
    func frameAdding(_ other: UInt64) -> UInt64 {
        let (sum, overflow) = addingReportingOverflow(other)
        return overflow ? .max : sum
    }
}

/// First cross-boundary hazard detected during each remount admission check.
/// These counters refine the cross-boundary total without increasing it.
public struct CrossBoundaryCounts: Hashable, Sendable {
    public var layoutRead: UInt64
    public var scrollportState: UInt64
    public var exteriorHazard: UInt64
    public var interiorHazard: UInt64
    public var ancestorHazard: UInt64
    public var overlayPortal: UInt64
    public var shadowCheck: UInt64

    public init(
        layoutRead: UInt64 = 0,
        scrollportState: UInt64 = 0,
        exteriorHazard: UInt64 = 0,
        interiorHazard: UInt64 = 0,
        ancestorHazard: UInt64 = 0,
        overlayPortal: UInt64 = 0,
        shadowCheck: UInt64 = 0
    ) {
        self.layoutRead = layoutRead
        self.scrollportState = scrollportState
        self.exteriorHazard = exteriorHazard
        self.interiorHazard = interiorHazard
        self.ancestorHazard = ancestorHazard
        self.overlayPortal = overlayPortal
        self.shadowCheck = shadowCheck
    }

    public func isMonotonic(from previous: Self) -> Bool {
        layoutRead >= previous.layoutRead
            && scrollportState >= previous.scrollportState
            && exteriorHazard >= previous.exteriorHazard
            && interiorHazard >= previous.interiorHazard
            && ancestorHazard >= previous.ancestorHazard
            && overlayPortal >= previous.overlayPortal
            && shadowCheck >= previous.shadowCheck
    }

    public func checkedDelta(since baseline: Self) -> Self? {
        guard isMonotonic(from: baseline) else { return nil }
        return Self(
            layoutRead: layoutRead - baseline.layoutRead,
            scrollportState: scrollportState - baseline.scrollportState,
            exteriorHazard: exteriorHazard - baseline.exteriorHazard,
            interiorHazard: interiorHazard - baseline.interiorHazard,
            ancestorHazard: ancestorHazard - baseline.ancestorHazard,
            overlayPortal: overlayPortal - baseline.overlayPortal,
            shadowCheck: shadowCheck - baseline.shadowCheck
        )
    }
}

public struct RemountBlockerCounts: Hashable, Sendable {
    public var multiOrItems: UInt64
    public var sizingOrEpoch: UInt64
    public var scrollport: UInt64
    public var boundaryStyle: UInt64
    public var interiorHazard: UInt64
    public var crossBoundary: UInt64
    public var crossBoundaryReasons: CrossBoundaryCounts
    public var postCheck: UInt64

    public init(
        multiOrItems: UInt64 = 0,
        sizingOrEpoch: UInt64 = 0,
        scrollport: UInt64 = 0,
        boundaryStyle: UInt64 = 0,
        interiorHazard: UInt64 = 0,
        crossBoundary: UInt64 = 0,
        crossBoundaryReasons: CrossBoundaryCounts = .init(),
        postCheck: UInt64 = 0
    ) {
        self.multiOrItems = multiOrItems
        self.sizingOrEpoch = sizingOrEpoch
        self.scrollport = scrollport
        self.boundaryStyle = boundaryStyle
        self.interiorHazard = interiorHazard
        self.crossBoundary = crossBoundary
        self.crossBoundaryReasons = crossBoundaryReasons
        self.postCheck = postCheck
    }

    public var total: UInt64 {
        multiOrItems
            .frameAdding(sizingOrEpoch)
            .frameAdding(scrollport)
            .frameAdding(boundaryStyle)
            .frameAdding(interiorHazard)
            .frameAdding(crossBoundary)
            .frameAdding(postCheck)
    }

    public func isMonotonic(from previous: Self) -> Bool {
        multiOrItems >= previous.multiOrItems
            && sizingOrEpoch >= previous.sizingOrEpoch
            && scrollport >= previous.scrollport
            && boundaryStyle >= previous.boundaryStyle
            && interiorHazard >= previous.interiorHazard
            && crossBoundary >= previous.crossBoundary
            && crossBoundaryReasons.isMonotonic(from: previous.crossBoundaryReasons)
            && postCheck >= previous.postCheck
    }

    public func checkedDelta(since baseline: Self) -> Self? {
        guard isMonotonic(from: baseline),
              let reasons = crossBoundaryReasons.checkedDelta(since: baseline.crossBoundaryReasons) else { return nil }
        return Self(
            multiOrItems: multiOrItems - baseline.multiOrItems,
            sizingOrEpoch: sizingOrEpoch - baseline.sizingOrEpoch,
            scrollport: scrollport - baseline.scrollport,
            boundaryStyle: boundaryStyle - baseline.boundaryStyle,
            interiorHazard: interiorHazard - baseline.interiorHazard,
            crossBoundary: crossBoundary - baseline.crossBoundary,
            crossBoundaryReasons: reasons,
            postCheck: postCheck - baseline.postCheck
        )
    }
}

public struct RemountFastPathSnapshot: Hashable, Sendable {
    public let producerID: UInt64
    public var bounded: UInt64
    public var blockers: RemountBlockerCounts

    public init(producerID: UInt64 = 0, bounded: UInt64 = 0, blockers: RemountBlockerCounts = .init()) {
        self.producerID = producerID
        self.bounded = bounded
        self.blockers = blockers
    }

    public var blockedTotal: UInt64 { blockers.total }
    public var classifiedTotal: UInt64 { bounded.frameAdding(blockedTotal) }

    public func isMonotonic(from previous: Self) -> Bool {
        producerID == previous.producerID && bounded >= previous.bounded
            && blockers.isMonotonic(from: previous.blockers)
    }

    public func checkedDelta(since baseline: Self) -> (bounded: UInt64, blockers: RemountBlockerCounts)? {
        guard producerID == baseline.producerID, bounded >= baseline.bounded,
              let delta = blockers.checkedDelta(since: baseline.blockers) else { return nil }
        return (bounded - baseline.bounded, delta)
    }
}

public struct UploadRejectCounts: Hashable, Sendable {
    public var noShadowBaseline: UInt64
    public var streamOrPaintMismatch: UInt64
    public var deviceOrBufferChanged: UInt64
    public var atlasEpochChanged: UInt64
    public var imageEpochChanged: UInt64
    public var surfaceOrEnvChanged: UInt64
    public var layerOrEffectActive: UInt64
    public var guardMismatch: UInt64

    public init(
        noShadowBaseline: UInt64 = 0,
        streamOrPaintMismatch: UInt64 = 0,
        deviceOrBufferChanged: UInt64 = 0,
        atlasEpochChanged: UInt64 = 0,
        imageEpochChanged: UInt64 = 0,
        surfaceOrEnvChanged: UInt64 = 0,
        layerOrEffectActive: UInt64 = 0,
        guardMismatch: UInt64 = 0
    ) {
        self.noShadowBaseline = noShadowBaseline
        self.streamOrPaintMismatch = streamOrPaintMismatch
        self.deviceOrBufferChanged = deviceOrBufferChanged
        self.atlasEpochChanged = atlasEpochChanged
        self.imageEpochChanged = imageEpochChanged
        self.surfaceOrEnvChanged = surfaceOrEnvChanged
        self.layerOrEffectActive = layerOrEffectActive
        self.guardMismatch = guardMismatch
    }

    public var total: UInt64 {
        noShadowBaseline
            .frameAdding(streamOrPaintMismatch)
            .frameAdding(deviceOrBufferChanged)
            .frameAdding(atlasEpochChanged)
            .frameAdding(imageEpochChanged)
            .frameAdding(surfaceOrEnvChanged)
            .frameAdding(layerOrEffectActive)
            .frameAdding(guardMismatch)
    }

    public func isMonotonic(from previous: Self) -> Bool {
        noShadowBaseline >= previous.noShadowBaseline
            && streamOrPaintMismatch >= previous.streamOrPaintMismatch
            && deviceOrBufferChanged >= previous.deviceOrBufferChanged
            && atlasEpochChanged >= previous.atlasEpochChanged
            && imageEpochChanged >= previous.imageEpochChanged
            && surfaceOrEnvChanged >= previous.surfaceOrEnvChanged
            && layerOrEffectActive >= previous.layerOrEffectActive
            && guardMismatch >= previous.guardMismatch
    }

    public func checkedDelta(since baseline: Self) -> Self? {
        guard isMonotonic(from: baseline) else { return nil }
        return Self(
            noShadowBaseline: noShadowBaseline - baseline.noShadowBaseline,
            streamOrPaintMismatch: streamOrPaintMismatch - baseline.streamOrPaintMismatch,
            deviceOrBufferChanged: deviceOrBufferChanged - baseline.deviceOrBufferChanged,
            atlasEpochChanged: atlasEpochChanged - baseline.atlasEpochChanged,
            imageEpochChanged: imageEpochChanged - baseline.imageEpochChanged,
            surfaceOrEnvChanged: surfaceOrEnvChanged - baseline.surfaceOrEnvChanged,
            layerOrEffectActive: layerOrEffectActive - baseline.layerOrEffectActive,
            guardMismatch: guardMismatch - baseline.guardMismatch
        )
    }
}

public struct UploadFastPathSnapshot: Hashable, Sendable {
    private var deviceEpoch: UInt64 = 0
    private var statsEpoch: UInt64 = 0
    public var writeCalls: UInt64
    public var patchedCalls: UInt64
    public var prefixHits: UInt64
    public var prefixFallbacks: UInt64
    public var skippedPrefixInstances: UInt64
    public var skippedPrefixBytes: UInt64
    public var scannedInstances: UInt64
    public var scannedBytes: UInt64
    public var comparedInstances: UInt64
    public var proofComparedInstances: UInt64
    public var uploadedSpans: UInt64
    public var uploadedInstances: UInt64
    public var uploadedBytes: UInt64
    public var rejectReasons: UploadRejectCounts

    public init(
        writeCalls: UInt64 = 0,
        patchedCalls: UInt64 = 0,
        prefixHits: UInt64 = 0,
        prefixFallbacks: UInt64 = 0,
        skippedPrefixInstances: UInt64 = 0,
        skippedPrefixBytes: UInt64 = 0,
        scannedInstances: UInt64 = 0,
        scannedBytes: UInt64 = 0,
        comparedInstances: UInt64 = 0,
        proofComparedInstances: UInt64 = 0,
        uploadedSpans: UInt64 = 0,
        uploadedInstances: UInt64 = 0,
        uploadedBytes: UInt64 = 0,
        rejectReasons: UploadRejectCounts = .init()
    ) {
        self.writeCalls = writeCalls
        self.patchedCalls = patchedCalls
        self.prefixHits = prefixHits
        self.prefixFallbacks = prefixFallbacks
        self.skippedPrefixInstances = skippedPrefixInstances
        self.skippedPrefixBytes = skippedPrefixBytes
        self.scannedInstances = scannedInstances
        self.scannedBytes = scannedBytes
        self.comparedInstances = comparedInstances
        self.proofComparedInstances = proofComparedInstances
        self.uploadedSpans = uploadedSpans
        self.uploadedInstances = uploadedInstances
        self.uploadedBytes = uploadedBytes
        self.rejectReasons = rejectReasons
    }

    public var producerKey: (deviceEpoch: UInt64, statsEpoch: UInt64) {
        (deviceEpoch, statsEpoch)
    }

    public func withProducer(deviceEpoch: UInt64, statsEpoch: UInt64) -> Self {
        var copy = self
        copy.deviceEpoch = deviceEpoch
        copy.statsEpoch = statsEpoch
        return copy
    }

    public var noCandidateCalls: UInt64 {
        let matched = patchedCalls.frameAdding(prefixHits).frameAdding(prefixFallbacks)
        return writeCalls > matched ? writeCalls - matched : 0
    }

    public func isMonotonic(from previous: Self) -> Bool {
        producerKey == previous.producerKey
            && noCandidateCalls >= previous.noCandidateCalls
            && rejectReasons.isMonotonic(from: previous.rejectReasons)
            && writeCalls >= previous.writeCalls
            && patchedCalls >= previous.patchedCalls
            && prefixHits >= previous.prefixHits
            && prefixFallbacks >= previous.prefixFallbacks
            && skippedPrefixInstances >= previous.skippedPrefixInstances
            && skippedPrefixBytes >= previous.skippedPrefixBytes
            && scannedInstances >= previous.scannedInstances
            && scannedBytes >= previous.scannedBytes
            && comparedInstances >= previous.comparedInstances
            && proofComparedInstances >= previous.proofComparedInstances
            && uploadedSpans >= previous.uploadedSpans
            && uploadedInstances >= previous.uploadedInstances
            && uploadedBytes >= previous.uploadedBytes
    }

    public func checkedDelta(since baseline: Self) -> Self? {
        guard isMonotonic(from: baseline),
              let reasons = rejectReasons.checkedDelta(since: baseline.rejectReasons) else { return nil }
        return Self(
            writeCalls: writeCalls - baseline.writeCalls,
            patchedCalls: patchedCalls - baseline.patchedCalls,
            prefixHits: prefixHits - baseline.prefixHits,
            prefixFallbacks: prefixFallbacks - baseline.prefixFallbacks,
            skippedPrefixInstances: skippedPrefixInstances - baseline.skippedPrefixInstances,
            skippedPrefixBytes: skippedPrefixBytes - baseline.skippedPrefixBytes,
            scannedInstances: scannedInstances - baseline.scannedInstances,
            scannedBytes: scannedBytes - baseline.scannedBytes,
            comparedInstances: comparedInstances - baseline.comparedInstances,
            proofComparedInstances: proofComparedInstances - baseline.proofComparedInstances,
            uploadedSpans: uploadedSpans - baseline.uploadedSpans,
            uploadedInstances: uploadedInstances - baseline.uploadedInstances,
            uploadedBytes: uploadedBytes - baseline.uploadedBytes,
            rejectReasons: reasons
        )
    }
}

/// Paired with a finished encoded report, before the encoded callback.
public struct FrameFastPaths: Hashable, Sendable {
    public let gateEpoch: UInt64
    public let seq: UInt64
    public let remount: RemountFastPathSnapshot
    public let upload: UploadFastPathSnapshot?
    public let damage: DamageFastPathSnapshot?

    public init(gateEpoch: UInt64, seq: UInt64, remount: RemountFastPathSnapshot,
                upload: UploadFastPathSnapshot?, damage: DamageFastPathSnapshot? = nil) {
        self.gateEpoch = gateEpoch
        self.seq = seq
        self.remount = remount
        self.upload = upload
        self.damage = damage
    }

    public func withDamage(_ snapshot: DamageFastPathSnapshot?) -> Self {
        Self(gateEpoch: gateEpoch, seq: seq, remount: remount, upload: upload, damage: snapshot)
    }
}
