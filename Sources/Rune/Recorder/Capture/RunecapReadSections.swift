extension RunecapJSONReader {

    mutating func runecap() throws -> Runecap {
        var item: Runecap = Runecap()
        try object("runecap", required: ["captureKind", "coverage", "exactReplaySupported", "frameIntervals",
            "identity", "observedEvents", "perfObservations", "privacy", "schemaVersion",
            "semantic", "semanticDeltas", "timelineElements", "timelineFrames", "truncation",
            "unsupportedFeatures"], optional: ["surfaceCounts"]) { key, c in
            switch key {
            case "captureKind": item.captureKind = try c.string()
            case "coverage": item.coverage = try c.coverage()
            case "exactReplaySupported": item.exactReplaySupported = try c.bool()
            case "frameIntervals": item.frameIntervals = try c.array("frameIntervals", max: Runecap.maxIntervals) { try $0.frameInterval() }
            case "identity": item.identity = try c.identity()
            case "observedEvents": item.observedEvents = try c.array("observedEvents", max: Runecap.maxObservedEvents) { try $0.observedEvent() }
            case "perfObservations": item.perfObservations = try c.array("perfObservations", max: Runecap.maxPerfObservations) { try $0.perfObservation() }
            case "privacy": item.privacy = try c.privacyReport()
            case "schemaVersion": item.schemaVersion = try c.int()
            case "semantic": item.semantic = try c.semanticSnapshot()
            case "semanticDeltas": item.semanticDeltas = try c.array("semanticDeltas", max: Runecap.maxSemanticDeltas) { try $0.semanticDelta() }
            case "surfaceCounts": item.surfaceCounts = try c.optional { try $0.surfaceCounts() }
            case "timelineElements": item.timelineElements = try c.array("timelineElements", max: Runecap.maxElements) { try $0.timelineElement() }
            case "timelineFrames": item.timelineFrames = try c.array("timelineFrames", max: Runecap.maxFrames) { try $0.timelineFrame() }
            case "truncation": item.truncation = try c.truncation()
            case "unsupportedFeatures": item.unsupportedFeatures = try c.array("unsupportedFeatures", max: Runecap.maxUnsupportedFeatures) { try $0.unsupportedFeature() }
            default: throw Error.invalidPayload("unknown runecap key")
            }
        }
        return item
    }

    mutating func identity() throws -> Runecap.Identity {
        var item: Runecap.Identity = .init()
        try object("identity", required: ["commitRevision", "darkSystem", "deviceScale", "presentedFrame", "reducedMotion",
            "runeVersion", "targetArch", "targetOs", "viewportPt"], optional: ["buildId", "windowLabel"]) { key, c in
            switch key {
            case "buildId": item.buildID = try c.optional { try $0.string() }
            case "commitRevision": item.commitRevision = try c.int()
            case "darkSystem": item.darkSystem = try c.bool()
            case "deviceScale": item.deviceScale = try c.float()
            case "presentedFrame": item.presentedFrame = try c.int()
            case "reducedMotion": item.reducedMotion = try c.bool()
            case "runeVersion": item.runeVersion = try c.string()
            case "targetArch": item.targetArch = try c.string()
            case "targetOs": item.targetOS = try c.string()
            case "viewportPt": item.viewportPt = try c.viewport()
            case "windowLabel": item.windowLabel = try c.optional { try $0.string() }
            default: throw Error.invalidPayload("unknown identity key")
            }
        }
        return item
    }

    mutating func omittedInputs() throws -> Runecap.OmittedInputs {
        var item: Runecap.OmittedInputs = .init()
        try object("omittedInputs", required: ["externalPayloads", "imeTextEvents", "keyEvents", "secureEvents", "secureNodes",
            "unmarkedKeys"]) { key, c in
            switch key {
            case "externalPayloads": item.externalPayloads = try c.int()
            case "imeTextEvents": item.imeTextEvents = try c.int()
            case "keyEvents": item.keyEvents = try c.int()
            case "secureEvents": item.secureEvents = try c.int()
            case "secureNodes": item.secureNodes = try c.int()
            case "unmarkedKeys": item.unmarkedKeys = try c.int()
            default: throw Error.invalidPayload("unknown omittedInputs key")
            }
        }
        return item
    }

    mutating func privacyReport() throws -> Runecap.PrivacyReport {
        var item: Runecap.PrivacyReport = .init()
        try object("privacyReport", required: ["dynamicKeysExcluded", "externalEffectsExcluded", "imeTextEventsExcluded",
            "mode", "omitted", "rawTextExcluded", "secureInputExcluded"]) { key, c in
            switch key {
            case "dynamicKeysExcluded": item.dynamicKeysExcluded = try c.bool()
            case "externalEffectsExcluded": item.externalEffectsExcluded = try c.bool()
            case "imeTextEventsExcluded": item.imeTextEventsExcluded = try c.bool()
            case "mode": item.mode = try c.string()
            case "omitted": item.omitted = try c.omittedInputs()
            case "rawTextExcluded": item.rawTextExcluded = try c.bool()
            case "secureInputExcluded": item.secureInputExcluded = try c.bool()
            default: throw Error.invalidPayload("unknown privacyReport key")
            }
        }
        return item
    }

    mutating func coverage() throws -> Runecap.Coverage {
        var item: Runecap.Coverage = .init()
        try object("coverage", required: ["droppedEvents", "droppedIntervals", "droppedOldestFrames", "droppedPerfObservations",
            "droppedSemanticDeltas", "droppedSemanticNodes", "observedElements",
            "observedEvents", "observedFrames", "observedIntervals", "observedPerfObservations",
            "observedSemanticDeltas", "observedSemanticNodes", "observedWindowSecs",
            "retainedElements", "retainedEvents", "retainedFrames", "retainedIntervals",
            "retainedPerfObservations", "retainedSemanticDeltas", "retainedSemanticNodes",
            "retainedWindowSecs"]) { key, c in
            switch key {
            case "droppedEvents": item.droppedEvents = try c.int()
            case "droppedIntervals": item.droppedIntervals = try c.int()
            case "droppedOldestFrames": item.droppedOldestFrames = try c.int()
            case "droppedPerfObservations": item.droppedPerfObservations = try c.int()
            case "droppedSemanticDeltas": item.droppedSemanticDeltas = try c.int()
            case "droppedSemanticNodes": item.droppedSemanticNodes = try c.int()
            case "observedElements": item.observedElements = try c.int()
            case "observedEvents": item.observedEvents = try c.int()
            case "observedFrames": item.observedFrames = try c.int()
            case "observedIntervals": item.observedIntervals = try c.int()
            case "observedPerfObservations": item.observedPerfObservations = try c.int()
            case "observedSemanticDeltas": item.observedSemanticDeltas = try c.int()
            case "observedSemanticNodes": item.observedSemanticNodes = try c.int()
            case "observedWindowSecs": item.observedWindowSecs = try c.double()
            case "retainedElements": item.retainedElements = try c.int()
            case "retainedEvents": item.retainedEvents = try c.int()
            case "retainedFrames": item.retainedFrames = try c.int()
            case "retainedIntervals": item.retainedIntervals = try c.int()
            case "retainedPerfObservations": item.retainedPerfObservations = try c.int()
            case "retainedSemanticDeltas": item.retainedSemanticDeltas = try c.int()
            case "retainedSemanticNodes": item.retainedSemanticNodes = try c.int()
            case "retainedWindowSecs": item.retainedWindowSecs = try c.double()
            default: throw Error.invalidPayload("unknown coverage key")
            }
        }
        return item
    }

    mutating func surfaceCounts() throws -> Runecap.SurfaceCounts {
        var item: Runecap.SurfaceCounts = .init()
        try object("surfaceCounts", required: ["configures", "occluded", "outdated", "presents", "redraws", "skipped",
            "timeouts", "unpaced"]) { key, c in
            switch key {
            case "configures": item.configures = try c.int()
            case "occluded": item.occluded = try c.int()
            case "outdated": item.outdated = try c.int()
            case "presents": item.presents = try c.int()
            case "redraws": item.redraws = try c.int()
            case "skipped": item.skipped = try c.int()
            case "timeouts": item.timeouts = try c.int()
            case "unpaced": item.unpaced = try c.int()
            default: throw Error.invalidPayload("unknown surfaceCounts key")
            }
        }
        return item
    }

    mutating func truncation() throws -> Runecap.Truncation {
        var item: Runecap.Truncation = .init()
        try object("truncation", required: ["byteBudget", "encodedBytes", "reasons", "truncated"]) { key, c in
            switch key {
            case "byteBudget": item.byteBudget = try c.size()
            case "encodedBytes": item.encodedBytes = try c.size()
            case "reasons": item.reasons = try c.array("reasons", max: 16) { try $0.reason() }
            case "truncated": item.truncated = try c.bool()
            default: throw Error.invalidPayload("unknown truncation key")
            }
        }
        return item
    }

    mutating func semanticFlags() throws -> Runecap.SemanticFlags {
        var item: Runecap.SemanticFlags = .init()
        try object("semanticFlags", required: ["b"], optional: ["exp", "lvl"]) { key, c in
            switch key {
            case "b": item.bits = try c.bits()
            case "exp": item.expanded = try c.optional { try $0.bool() }
            case "lvl": item.level = try c.optional { try $0.int() }
            default: throw Error.invalidPayload("unknown semanticFlags key")
            }
        }
        return item
    }

    mutating func semanticNode() throws -> Runecap.SemanticNode {
        var item: Runecap.SemanticNode = .init(id: 0, role: "")
        try object("semanticNode", required: ["f", "id", "o", "r", "role"], optional: ["name", "p"]) { key, c in
            switch key {
            case "f": item.flags = try c.semanticFlags()
            case "id": item.id = try c.int()
            case "name": item.staticName = try c.optional { try $0.string() }
            case "o": item.opacityQ = try c.int()
            case "p": item.parent = try c.optional { try $0.int() }
            case "r": item.rectQ = try c.rect()
            case "role": item.role = try c.string()
            default: throw Error.invalidPayload("unknown semanticNode key")
            }
        }
        return item
    }

    mutating func semanticSnapshot() throws -> Runecap.SemanticSnapshot {
        var item: Runecap.SemanticSnapshot = .init()
        try object("semanticSnapshot", required: ["nodes", "revision"]) { key, c in
            switch key {
            case "nodes": item.nodes = try c.array("nodes", max: Runecap.maxSemanticNodes) { try $0.semanticNode() }
            case "revision": item.revision = try c.int()
            default: throw Error.invalidPayload("unknown semanticSnapshot key")
            }
        }
        return item
    }

    mutating func semanticNodeUpdate() throws -> Runecap.SemanticNodeUpdate {
        var item: Runecap.SemanticNodeUpdate = .init(node: .init(id: 0, role: ""), changedFields: [])
        try object("semanticNodeUpdate", required: ["changedFields", "node"]) { key, c in
            switch key {
            case "changedFields": item.changedFields = try c.array("changedFields", max: 16) { try $0.string() }
            case "node": item.node = try c.semanticNode()
            default: throw Error.invalidPayload("unknown semanticNodeUpdate key")
            }
        }
        return item
    }

    mutating func semanticDelta() throws -> Runecap.SemanticDelta {
        var item: Runecap.SemanticDelta = .init(baseRevision: 0, revision: 0)
        try object("semanticDelta", required: ["added", "baseRevision", "removed", "revision", "updated"]) { key, c in
            switch key {
            case "added": item.added = try c.array("added", max: Runecap.maxSemanticNodes) { try $0.semanticNode() }
            case "baseRevision": item.baseRevision = try c.int()
            case "removed": item.removed = try c.array("removed", max: Runecap.maxSemanticNodes) { try $0.int() }
            case "revision": item.revision = try c.int()
            case "updated": item.updated = try c.array("updated", max: Runecap.maxSemanticNodes) { try $0.semanticNodeUpdate() }
            default: throw Error.invalidPayload("unknown semanticDelta key")
            }
        }
        return item
    }

    mutating func timelineElement() throws -> Runecap.TimelineElement {
        var item: Runecap.TimelineElement = .init(id: 0)
        try object("timelineElement", required: ["id"], optional: ["name", "q"]) { key, c in
            switch key {
            case "id": item.id = try c.int()
            case "name": item.staticName = try c.optional { try $0.string() }
            case "q": item.initialQ = try c.optional { try $0.quantized() }
            default: throw Error.invalidPayload("unknown timelineElement key")
            }
        }
        return item
    }

    mutating func perfObservation() throws -> Runecap.PerfObservation {
        var item: Runecap.PerfObservation = .init(frameIndex: 0, kind: "")
        try object("perfObservation", required: ["d", "f", "k"], optional: ["ms"]) { key, c in
            switch key {
            case "d": item.detailCode = try c.string()
            case "f": item.frameIndex = try c.int()
            case "k": item.kind = try c.string()
            case "ms": item.valueMS = try c.optional { try $0.float() }
            default: throw Error.invalidPayload("unknown perfObservation key")
            }
        }
        return item
    }

    mutating func unsupportedFeature() throws -> Runecap.UnsupportedFeature {
        var item: Runecap.UnsupportedFeature = .init(feature: "")
        try object("unsupportedFeature", required: ["count", "feature"], optional: ["sampleId"]) { key, c in
            switch key {
            case "count": item.count = try c.int()
            case "feature": item.feature = try c.string()
            case "sampleId": item.sampleCaptureID = try c.optional { try $0.int() }
            default: throw Error.invalidPayload("unknown unsupportedFeature key")
            }
        }
        return item
    }
}
