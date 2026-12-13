private func boundedPct(_ rate: Double?) -> Double? {
    guard let rate, rate.isFinite else { return nil }
    return min(100, max(0, rate * 100))
}

private func pathReasons(_ counts: [(String, UInt64)], prefix: String) -> String {
    let reasons = counts.compactMap { name, count in count == 0 ? nil : "\(name) \(count)" }
    return reasons.isEmpty ? "" : prefix + reasons.joined(separator: ", ")
}

/// Returns the label and whether blocked remounts exceed bounded remounts.
public func formatRemountFastPath(_ report: RemountFastPathsReport) -> (String, Bool) {
    guard let pct = boundedPct(report.boundedRate) else { return ("0/0", false) }
    let rate = Int(pct.rounded(.toNearestOrEven))
    return ("\(report.bounded)/\(report.classified) (\(rate)%)", report.blocked > report.bounded)
}

public func formatRemountFastPathHelp(_ report: RemountFastPathsReport) -> String {
    let frames = "\(report.observedSamples) frames)"
    guard let pct = boundedPct(report.boundedRate) else {
        return "Bounded remounts 0/0 classified (0 bounded, 0 blocked · " + frames
    }
    let b = report.blockers
    let reasons = pathReasons([
        ("multi/items", b.multiOrItems), ("sizing/epoch", b.sizingOrEpoch),
        ("scrollport", b.scrollport), ("style", b.boundaryStyle), ("interior", b.interiorHazard),
        ("cross-boundary", b.crossBoundary), ("post-check", b.postCheck),
    ], prefix: ": ")
    return "Bounded remounts \(report.bounded)/\(report.classified) classified " +
        "(\(format1(pct))% · \(report.blocked) blocked\(reasons) · \(frames)"
}

/// Candidate hit rate excludes no-proof writes and patched calls.
public func formatUploadFastPath(_ report: UploadFastPathsReport) -> (String, Bool) {
    var value = "\(report.prefixHits)h/\(report.prefixFallbacks)f"
    var cold = false
    if let pct = boundedPct(report.candidateHitRate) {
        value += " (\(Int(pct.rounded(.toNearestOrEven)))%)"
        cold = report.prefixFallbacks > report.prefixHits
    }
    value += " · \(report.noCandidateCalls)nc"
    if report.patchedCalls > 0 { value += "+\(report.patchedCalls)p" }
    return (value, cold)
}

public func formatUploadFastPathHelp(_ report: UploadFastPathsReport) -> String {
    var value = "Upload write calls \(report.writeCalls): prefix \(report.prefixHits) hits / \(report.prefixFallbacks) fallbacks"
    if let pct = boundedPct(report.candidateHitRate) {
        value += " (\(format1(pct))% of \(report.candidateCalls) candidates)"
    }
    value += "; non-candidate \(report.noCandidateCalls) no-proof, \(report.patchedCalls) patched"
    if let pct = boundedPct(report.writeCallHitRate) {
        value += " (\(format1(pct))% of write calls)"
    }
    let r = report.rejectReasons
    return value + pathReasons([
        ("no-shadow", r.noShadowBaseline), ("stream-mismatch", r.streamOrPaintMismatch),
        ("device/buffer", r.deviceOrBufferChanged), ("atlas-epoch", r.atlasEpochChanged),
        ("image-epoch", r.imageEpochChanged), ("surface/env", r.surfaceOrEnvChanged),
        ("layer/effect", r.layerOrEffectActive), ("guard", r.guardMismatch),
    ], prefix: " · fallbacks: ")
}
