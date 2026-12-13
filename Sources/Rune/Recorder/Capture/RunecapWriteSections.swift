extension RunecapJSONWriter {

    mutating func runecap(_ item: Runecap) {
        raw("{\"captureKind\":")
        string(item.captureKind)
        raw(",\"coverage\":")
        coverage(item.coverage)
        raw(",\"exactReplaySupported\":")
        bool(item.exactReplaySupported)
        raw(",\"frameIntervals\":")
        array(item.frameIntervals) { $0.frameInterval($1) }
        raw(",\"identity\":")
        identity(item.identity)
        raw(",\"observedEvents\":")
        array(item.observedEvents) { $0.observedEvent($1) }
        raw(",\"perfObservations\":")
        array(item.perfObservations) { $0.perfObservation($1) }
        raw(",\"privacy\":")
        privacyReport(item.privacy)
        raw(",\"schemaVersion\":")
        int(item.schemaVersion)
        raw(",\"semantic\":")
        semanticSnapshot(item.semantic)
        raw(",\"semanticDeltas\":")
        array(item.semanticDeltas) { $0.semanticDelta($1) }
        raw(",\"surfaceCounts\":")
        if let value = item.surfaceCounts { surfaceCounts(value) } else { raw("null") }
        raw(",\"timelineElements\":")
        array(item.timelineElements) { $0.timelineElement($1) }
        raw(",\"timelineFrames\":")
        array(item.timelineFrames) { $0.timelineFrame($1) }
        raw(",\"truncation\":")
        truncation(item.truncation)
        raw(",\"unsupportedFeatures\":")
        array(item.unsupportedFeatures) { $0.unsupportedFeature($1) }
        raw("}")
    }

    mutating func identity(_ item: Runecap.Identity) {
        raw("{\"buildId\":")
        if let value = item.buildID { string(value) } else { raw("null") }
        raw(",\"commitRevision\":")
        int(item.commitRevision)
        raw(",\"darkSystem\":")
        bool(item.darkSystem)
        raw(",\"deviceScale\":")
        float(item.deviceScale)
        raw(",\"presentedFrame\":")
        int(item.presentedFrame)
        raw(",\"reducedMotion\":")
        bool(item.reducedMotion)
        raw(",\"runeVersion\":")
        string(item.runeVersion)
        raw(",\"targetArch\":")
        string(item.targetArch)
        raw(",\"targetOs\":")
        string(item.targetOS)
        raw(",\"viewportPt\":")
        viewport(item.viewportPt)
        raw(",\"windowLabel\":")
        if let value = item.windowLabel { string(value) } else { raw("null") }
        raw("}")
    }

    mutating func omittedInputs(_ item: Runecap.OmittedInputs) {
        raw("{\"externalPayloads\":")
        int(item.externalPayloads)
        raw(",\"imeTextEvents\":")
        int(item.imeTextEvents)
        raw(",\"keyEvents\":")
        int(item.keyEvents)
        raw(",\"secureEvents\":")
        int(item.secureEvents)
        raw(",\"secureNodes\":")
        int(item.secureNodes)
        raw(",\"unmarkedKeys\":")
        int(item.unmarkedKeys)
        raw("}")
    }

    mutating func privacyReport(_ item: Runecap.PrivacyReport) {
        raw("{\"dynamicKeysExcluded\":")
        bool(item.dynamicKeysExcluded)
        raw(",\"externalEffectsExcluded\":")
        bool(item.externalEffectsExcluded)
        raw(",\"imeTextEventsExcluded\":")
        bool(item.imeTextEventsExcluded)
        raw(",\"mode\":")
        string(item.mode)
        raw(",\"omitted\":")
        omittedInputs(item.omitted)
        raw(",\"rawTextExcluded\":")
        bool(item.rawTextExcluded)
        raw(",\"secureInputExcluded\":")
        bool(item.secureInputExcluded)
        raw("}")
    }

    mutating func coverage(_ item: Runecap.Coverage) {
        raw("{\"droppedEvents\":")
        int(item.droppedEvents)
        raw(",\"droppedIntervals\":")
        int(item.droppedIntervals)
        raw(",\"droppedOldestFrames\":")
        int(item.droppedOldestFrames)
        raw(",\"droppedPerfObservations\":")
        int(item.droppedPerfObservations)
        raw(",\"droppedSemanticDeltas\":")
        int(item.droppedSemanticDeltas)
        raw(",\"droppedSemanticNodes\":")
        int(item.droppedSemanticNodes)
        raw(",\"observedElements\":")
        int(item.observedElements)
        raw(",\"observedEvents\":")
        int(item.observedEvents)
        raw(",\"observedFrames\":")
        int(item.observedFrames)
        raw(",\"observedIntervals\":")
        int(item.observedIntervals)
        raw(",\"observedPerfObservations\":")
        int(item.observedPerfObservations)
        raw(",\"observedSemanticDeltas\":")
        int(item.observedSemanticDeltas)
        raw(",\"observedSemanticNodes\":")
        int(item.observedSemanticNodes)
        raw(",\"observedWindowSecs\":")
        double(item.observedWindowSecs)
        raw(",\"retainedElements\":")
        int(item.retainedElements)
        raw(",\"retainedEvents\":")
        int(item.retainedEvents)
        raw(",\"retainedFrames\":")
        int(item.retainedFrames)
        raw(",\"retainedIntervals\":")
        int(item.retainedIntervals)
        raw(",\"retainedPerfObservations\":")
        int(item.retainedPerfObservations)
        raw(",\"retainedSemanticDeltas\":")
        int(item.retainedSemanticDeltas)
        raw(",\"retainedSemanticNodes\":")
        int(item.retainedSemanticNodes)
        raw(",\"retainedWindowSecs\":")
        double(item.retainedWindowSecs)
        raw("}")
    }

    mutating func surfaceCounts(_ item: Runecap.SurfaceCounts) {
        raw("{\"configures\":")
        int(item.configures)
        raw(",\"occluded\":")
        int(item.occluded)
        raw(",\"outdated\":")
        int(item.outdated)
        raw(",\"presents\":")
        int(item.presents)
        raw(",\"redraws\":")
        int(item.redraws)
        raw(",\"skipped\":")
        int(item.skipped)
        raw(",\"timeouts\":")
        int(item.timeouts)
        raw(",\"unpaced\":")
        int(item.unpaced)
        raw("}")
    }

    mutating func truncation(_ item: Runecap.Truncation) {
        raw("{\"byteBudget\":")
        size(item.byteBudget)
        raw(",\"encodedBytes\":")
        size(item.encodedBytes)
        raw(",\"reasons\":")
        array(item.reasons) { $0.reason($1) }
        raw(",\"truncated\":")
        bool(item.truncated)
        raw("}")
    }

    mutating func semanticFlags(_ item: Runecap.SemanticFlags) {
        raw("{\"b\":")
        bits(item.bits)
        if let value = item.expanded {
            raw(",\"exp\":")
            bool(value)
        }
        if let value = item.level {
            raw(",\"lvl\":")
            int(value)
        }
        raw("}")
    }

    mutating func semanticNode(_ item: Runecap.SemanticNode) {
        raw("{\"f\":")
        semanticFlags(item.flags)
        raw(",\"id\":")
        int(item.id)
        if let value = item.staticName {
            raw(",\"name\":")
            string(value)
        }
        raw(",\"o\":")
        int(item.opacityQ)
        if let value = item.parent {
            raw(",\"p\":")
            int(value)
        }
        raw(",\"r\":")
        rect(item.rectQ)
        raw(",\"role\":")
        string(item.role)
        raw("}")
    }

    mutating func semanticSnapshot(_ item: Runecap.SemanticSnapshot) {
        raw("{\"nodes\":")
        array(item.nodes) { $0.semanticNode($1) }
        raw(",\"revision\":")
        int(item.revision)
        raw("}")
    }

    mutating func semanticNodeUpdate(_ item: Runecap.SemanticNodeUpdate) {
        raw("{\"changedFields\":")
        array(item.changedFields) { $0.string($1) }
        raw(",\"node\":")
        semanticNode(item.node)
        raw("}")
    }

    mutating func semanticDelta(_ item: Runecap.SemanticDelta) {
        raw("{\"added\":")
        array(item.added) { $0.semanticNode($1) }
        raw(",\"baseRevision\":")
        int(item.baseRevision)
        raw(",\"removed\":")
        array(item.removed) { $0.int($1) }
        raw(",\"revision\":")
        int(item.revision)
        raw(",\"updated\":")
        array(item.updated) { $0.semanticNodeUpdate($1) }
        raw("}")
    }

    mutating func timelineElement(_ item: Runecap.TimelineElement) {
        raw("{\"id\":")
        int(item.id)
        if let value = item.staticName {
            raw(",\"name\":")
            string(value)
        }
        if let value = item.initialQ {
            raw(",\"q\":")
            quantized(value)
        }
        raw("}")
    }

    mutating func perfObservation(_ item: Runecap.PerfObservation) {
        raw("{\"d\":")
        string(item.detailCode)
        raw(",\"f\":")
        int(item.frameIndex)
        raw(",\"k\":")
        string(item.kind)
        raw(",\"ms\":")
        if let value = item.valueMS { float(value) } else { raw("null") }
        raw("}")
    }

    mutating func unsupportedFeature(_ item: Runecap.UnsupportedFeature) {
        raw("{\"count\":")
        int(item.count)
        raw(",\"feature\":")
        string(item.feature)
        raw(",\"sampleId\":")
        if let value = item.sampleCaptureID { int(value) } else { raw("null") }
        raw("}")
    }
}
