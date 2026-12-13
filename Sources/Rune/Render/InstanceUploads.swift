import Foundation
import RunePerf

/// Storage on the host used to prepare instance uploads. Metal can keep
/// multiple in-flight buffers. GL has a single active CPU baseline.
final class InstanceUploadMemory {
    private static let gauge = MemoryGauge.heap("rune.render.uploads")
    private let lease = MemoryLease.empty(gauge: gauge)

    var bytes: Int { Int(clamping: lease.bytes) }

    func set(_ bytes: Int) {
        lease.set(Int64(clamping: bytes))
    }
}

internal enum UploadRejectReason: Equatable {
    case noShadowBaseline, streamOrPaintMismatch, deviceOrBufferChanged, atlasEpochChanged,
         imageEpochChanged, surfaceOrEnvChanged, layerOrEffectActive, guardMismatch

    func record(in counts: inout UploadRejectCounts) {
        switch self {
        case .noShadowBaseline: counts.noShadowBaseline &+= 1
        case .streamOrPaintMismatch: counts.streamOrPaintMismatch &+= 1
        case .deviceOrBufferChanged: counts.deviceOrBufferChanged &+= 1
        case .atlasEpochChanged: counts.atlasEpochChanged &+= 1
        case .imageEpochChanged: counts.imageEpochChanged &+= 1
        case .surfaceOrEnvChanged: counts.surfaceOrEnvChanged &+= 1
        case .layerOrEffectActive: counts.layerOrEffectActive &+= 1
        case .guardMismatch: counts.guardMismatch &+= 1
        }
    }
}

internal enum UploadPrefixDecision: Equatable {
    case noCandidate
    case admitted(prefix: Int, checked: UInt64, suffix: Int = 0)
    case rejected(UploadRejectReason, checked: UInt64)

    var skipped: Int {
        if case let .admitted(prefix, _, _) = self { return prefix }
        return 0
    }

    var skippedSuffix: Int {
        if case let .admitted(_, _, suffix) = self { return suffix }
        return 0
    }
}

/// The byte baseline belongs to one physical instance buffer. A manual stream
/// or a quiet window keeps only block digests. Runtime streams share native
/// Swift array storage with the frame, retaining exact bytes for sparse diffs.
internal struct InstanceUploadBaseline {
    enum Content {
        case shadow([RenderInstance])
        case hashes([InstanceBlockDigest])
    }
    var environment: UploadEnvironment
    var stream: InstanceStream?
    var content: Content
    var count: Int
    var flat: Bool
    var lastUsed: TimeInterval
    var occlusion = InstanceOcclusion()
    var scopes: [ClosedRange<Int>] = []
    var exclusions: [Range<Int>] = []

    var shadow: [RenderInstance]? {
        if case let .shadow(held) = content { return held }
        return nil
    }

    var heapBytes: Int {
        let ranges = scopes.capacity * MemoryLayout<ClosedRange<Int>>.stride
            + exclusions.capacity * MemoryLayout<Range<Int>>.stride
        switch content {
        case let .shadow(held): return ranges + held.capacity * InstanceBytes.stride
        case let .hashes(blocks): return ranges + blocks.capacity * MemoryLayout<InstanceBlockDigest>.stride
        }
    }

    var retainedBytes: Int {
        heapBytes + occlusion.heapBytes + DamageMemory.bytes(environment.surfaceFences)
    }

    var shadowCapacity: Int { shadow?.capacity ?? 0 }
    var hashBlockCount: Int {
        if case let .hashes(blocks) = content { return blocks.count }
        return 0
    }
    var hashBlockCapacity: Int {
        if case let .hashes(blocks) = content { return blocks.capacity }
        return 0
    }

    func heldInstances(paint: UInt64, length: Int) -> [RenderInstance]? {
        guard stream?.paint == paint, count == length else { return nil }
        return shadow
    }

    @discardableResult
    mutating func demote() -> Bool {
        guard case let .shadow(held) = content else { return false }
        content = .hashes(InstanceBlockDigest.blocks(held))
        stream = nil
        return true
    }

    @discardableResult
    mutating func demoteIfQuiet(at now: TimeInterval) -> Bool {
        guard now - lastUsed >= 1 else { return false }
        return demote()
    }

    /// Visible rest drops the exact copy immediately. Periodic maintenance
    /// only demotes after a quiet interval, retaining a warm UI stream and
    /// shrinking unusually large allocations while the window is active.
    @discardableResult
    mutating func trimUnused(at now: TimeInterval?) -> Bool {
        let demoted: Bool
        if let now { demoted = demoteIfQuiet(at: now) }
        else { demoted = demote() }
        switch content {
        case let .shadow(held):
            let target = max(256, held.count)
            if held.isEmpty {
                if held.capacity != 0 { content = .shadow([]) }
            } else if held.capacity > target + (target * 3) / 20 {
                // Leave 1/16 headroom so a gradual increase in the number of
                // visible instances does not trigger a fresh trim every frame.
                var kept: [RenderInstance] = []
                kept.reserveCapacity(target + target / 16)
                kept.append(contentsOf: held)
                content = .shadow(kept)
            }
        case let .hashes(blocks):
            let target = max(16, blocks.count)
            if blocks.isEmpty {
                if blocks.capacity != 0 { content = .hashes([]) }
            } else if blocks.capacity > target + target / 2 {
                content = .hashes(blocks.map { $0 })
            }
        }
        if scopes.capacity > max(16, scopes.count) * 2 { scopes = scopes.map { $0 } }
        occlusion.trimUnused()
        return demoted
    }

    static func validate(_ proof: UploadPrefixProof?, against previous: Self?,
                         instances: [RenderInstance], environment env: UploadEnvironment,
                         strict: Bool, deviceChanged: Bool = false) -> UploadPrefixDecision {
        guard let proof, proof.hasCleanRanges else { return .noCandidate }
        guard !deviceChanged else { return .rejected(.deviceOrBufferChanged, checked: 0) }
        guard let previous, let held = previous.shadow, let stream = previous.stream else {
            return .rejected(.noShadowBaseline, checked: 0)
        }
        let stamp = previous.environment
        guard stamp.matchesBuffer(env), instances.count <= env.bufferCapacity else {
            return .rejected(.deviceOrBufferChanged, checked: 0)
        }
        let prefix = proof.prefixLen, suffix = proof.suffixLen
        guard proof.baseStreamGen != 0, proof.baseStreamGen == stream.generation,
              proof.basePaint == stream.paint, proof.baseLen == held.count,
              prefix >= 0, suffix >= 0, prefix <= held.count, prefix <= instances.count,
              suffix <= instances.count - prefix, suffix == 0 || held.count == instances.count,
              proof.cleanSpans.ordered(between: prefix, and: min(held.count, instances.count - suffix)) else {
            return .rejected(.streamOrPaintMismatch, checked: 0)
        }
        let end = instances.count - suffix
        let firstCustom = min(env.firstCustom, stamp.firstCustom)
        let lastCustom = max(env.lastCustomEnd, stamp.lastCustomEnd)
        guard env.viewport == stamp.viewport, proof.paintVPBits == stream.viewportBits,
              proof.scaleBits == stream.scaleBits, env.srgb == stamp.srgb, env.fade == stamp.fade,
              env.targetFormat == stamp.targetFormat, !env.hasCustomDraws, !stamp.hasCustomDraws,
              firstCustom >= prefix, suffix == 0 || lastCustom <= end else {
            return .rejected(.surfaceOrEnvChanged, checked: 0)
        }
        guard env.glyphEpoch == stamp.glyphEpoch, env.glyphResets == stamp.glyphResets,
              env.matchesGlyphBindings(stamp),
              env.lcd == stamp.lcd, env.subpixel == stamp.subpixel, proof.textEmitKey == stream.textEmitKey else {
            return .rejected(.atlasEpochChanged, checked: 0)
        }
        guard env.matchesImageBindings(stamp) else {
            return .rejected(.imageEpochChanged, checked: 0)
        }
        let spans = proof.cleanSpans
        if !previous.flat {
            guard !previous.scopes.isEmpty || !previous.exclusions.isEmpty,
                  UploadLayerLayout.split(prefix, crossing: previous.scopes) == nil,
                  suffix == 0 || UploadLayerLayout.split(end, crossing: previous.scopes) == nil,
                  proof.prefixHasLayers || ((previous.scopes.first?.lowerBound ?? .max) >= prefix
                     && (suffix == 0 || (previous.scopes.last?.upperBound ?? -1) < end)),
                  !previous.exclusions.contains(where: {
                      $0.lowerBound < prefix || (suffix > 0 && $0.upperBound > end)
                  }) else {
                return .rejected(.layerOrEffectActive, checked: 0)
            }
        }
        // Carry depth across gaps. An interior range below depth zero must
        // be balanced on its own and strictly inside one old top-level scope.
        var openEffect = false, openCleanSpan = false
        func step(_ range: Range<Int>, depth: inout Int, gap: Bool = true) -> Bool {
            for instance in instances[range] {
                let k = instance.params.y
                if k == KIND_LAYER { depth += 1 }
                else if k == KIND_LAYER_END {
                    depth -= 1
                    if depth < 0 { return false }
                    if gap && depth == 0 { openEffect = false; openCleanSpan = false }
                } else if k == KIND_EFFECT || k == KIND_BACKDROP_BLUR {
                    guard gap, proof.hasEffectGaps, !openCleanSpan else { return false }
                    if depth > 0 { openEffect = true }
                }
            }
            return true
        }
        var cursor = prefix, depth = 0
        for span in spans {
            let start = Int(span.start), stop = Int(span.end)
            guard step(cursor..<start, depth: &depth) else {
                return .rejected(.layerOrEffectActive, checked: 0)
            }
            cursor = stop
            if env.crossesCustomDraw(start..<stop) || stamp.crossesCustomDraw(start..<stop) {
                return .rejected(.surfaceOrEnvChanged, checked: 0)
            }
            if previous.exclusions.contains(where: { $0.overlaps(start..<stop) }) {
                return .rejected(.layerOrEffectActive, checked: 0)
            }
            let enclosing = UploadLayerLayout.split(start, crossing: previous.scopes)
            if enclosing == nil && UploadLayerLayout.split(stop, crossing: previous.scopes) == nil {
                guard depth == 0,
                      proof.prefixHasLayers || !previous.scopes.contains(where: { $0.overlaps(start..<stop) }) else {
                    return .rejected(.layerOrEffectActive, checked: 0)
                }
            } else {
                var local = 0
                guard !openEffect, proof.prefixHasLayers, depth > 0, let enclosing, stop <= enclosing.upperBound,
                      step(start..<stop, depth: &local, gap: false), local == 0 else {
                    return .rejected(.layerOrEffectActive, checked: 0)
                }
                openCleanSpan = true
            }
        }
        guard step(cursor..<end, depth: &depth), depth == 0 else {
            return .rejected(.layerOrEffectActive, checked: 0)
        }
        return held.withUnsafeBytes { old in
            instances.withUnsafeBytes { new in
                if strict || proof.strictVerify {
                    guard InstanceBytes.same(old, new, 0, prefix) else {
                        return .rejected(.guardMismatch, checked: UInt64(prefix))
                    }
                    guard InstanceBytes.same(old, new, end, suffix) else {
                        return .rejected(.guardMismatch, checked: UInt64(prefix + suffix))
                    }
                    var verified = UInt64(prefix + suffix)
                    for i in spans.indices {
                        let span = spans[i]
                        verified &+= UInt64(span.count)
                        guard InstanceBytes.same(old, new, Int(span.start), span.count) else {
                            return .rejected(.guardMismatch, checked: verified)
                        }
                    }
                    return .admitted(prefix: prefix, checked: 0, suffix: suffix)
                }
                var checked: UInt64 = 0
                func verify(_ start: Int, _ length: Int) -> Bool {
                    guard length > 0 else { return true }
                    var last = -1
                    for offset in [0, length / 2, length - 1] where offset != last {
                        checked &+= 1
                        guard InstanceBytes.same(old, new, start + offset) else { return false }
                        last = offset
                    }
                    return true
                }
                guard verify(0, prefix), verify(end, suffix) else {
                    return .rejected(.guardMismatch, checked: checked)
                }
                for i in spans.indices where !verify(Int(spans[i].start), spans[i].count) {
                    return .rejected(.guardMismatch, checked: checked)
                }
                return .admitted(prefix: prefix, checked: checked, suffix: suffix)
            }
        }
    }
}

/// Computes writes independently of a graphics API. Publish the baseline and
/// counters only after the corresponding buffer has actually accepted the plan.
internal struct InstanceWritePlan {
    var baseline: InstanceUploadBaseline
    var decision: UploadPrefixDecision
    var spans: [Range<Int>] = []
    var patchedSlots: Int?
    var outcome = InstanceDiffOutcome()
    var imageScans: [SpanImageScan] = []
    var compared: UInt64 = 0
    var proofCompared: UInt64 = 0
    private(set) var skippedInterior = 0
    var skippedTotal: Int {
        if case .admitted = decision { return decision.skipped + skippedInterior + decision.skippedSuffix }
        return 0
    }
    var uploadedInstances: Int { spans.reduce(0) { $0 + $1.count } }

    init(previous: InstanceUploadBaseline?, instances: [RenderInstance], stream: InstanceStream?,
         environment: UploadEnvironment, deviceChanged: Bool = false,
         strict: Bool = false, keepShadow: Bool = false, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let compatible = !deviceChanged && previous?.environment.matchesBuffer(environment) == true
            && instances.count <= environment.bufferCapacity
        let held = compatible ? previous?.shadow : nil
        let proof = stream?.patchBase == nil ? stream?.proof : nil
        decision = InstanceUploadBaseline.validate(
            proof, against: previous, instances: instances, environment: environment,
            strict: strict, deviceChanged: deviceChanged)
        let skipped = decision.skipped
        var interior = UploadCleanSpans.empty
        if case .admitted = decision, let proof {
            interior = proof.cleanSpans
            skippedInterior = interior.totalInstances()
        }
        let end = instances.count - decision.skippedSuffix
        let flat = previous?.flat == true && skipped + decision.skippedSuffix > 0
            ? !InstanceBytes.hasLayerOrEffect(instances[skipped..<end])
            : !InstanceBytes.hasLayerOrEffect(instances[...])
        let retainHashes = stream == nil && !keepShadow
        baseline = InstanceUploadBaseline(environment: environment, stream: stream, content: .shadow(instances),
                                          count: instances.count, flat: flat, lastUsed: now)
        defer {
            if let held {
                if held.count != instances.count {
                    outcome = .full(changed: true, rebatch: true)
                }
                outcome.firstChanged = spans.first?.lowerBound ?? (held.count > instances.count ? instances.count : nil)
                for span in spans {
                    let scan = outcome.classify(old: held, new: instances, range: span, scopes: previous?.scopes ?? [],
                                                patched: patchedSlots != nil)
                    imageScans.append(scan)
                }
                if retainHashes { baseline.content = .hashes(InstanceBlockDigest.blocks(instances)) }
            }
            if !flat {
                if compatible, !outcome.layerStructureChanged, !outcome.layersTouched, let previous {
                    baseline.scopes = previous.scopes
                    baseline.exclusions = previous.exclusions
                } else if let layout = UploadLayerLayout(instances) {
                    baseline.scopes = layout.scopes
                    baseline.exclusions = layout.exclusions
                } else {
                    baseline.scopes = InstanceDiffOutcome.scopes(instances)
                }
            }
            baseline.occlusion.update(previous: compatible ? previous : nil, instances: instances,
                                      spans: spans, fences: environment.surfaceFences,
                                      knownPreserved: !outcome.invalidateOcclusion)
        }
        if let held, let stream, let base = stream.patchBase, let prior = previous?.stream,
           base == prior.generation, stream.paint == prior.paint, instances.count == held.count,
           patch(held: held, instances: instances, indices: stream.patched, strict: strict) {
            patchedSlots = stream.patched.count
            compared = UInt64(stream.patched.count)
            return
        }
        proofCompared = proof?.proofComparedInstances ?? 0
        if let held {
            diff(held: held, instances: instances, skip: skipped, skipSuffix: decision.skippedSuffix, clean: interior)
        } else if compatible, case let .hashes(old) = previous?.content {
            diffHashes(instances, old: old, oldCount: previous?.count ?? 0, retainHashes: retainHashes)
            // A freshly demoted baseline carries no UI stream. Keep just the
            // digests on its first unchanged expose. A second UI frame sees
            // this stream and recovers the shadow for partial damage. Manual
            // hash passes clear the stream and rearm the one-expose grace.
            if stream != nil, previous?.stream == nil, spans.isEmpty, previous?.count == instances.count {
                baseline.content = .hashes(old)
            }
        } else if retainHashes {
            diffHashes(instances, old: [], oldCount: 0, retainHashes: true)
        } else {
            outcome = .full(changed: true, rebatch: true)
            if !instances.isEmpty {
                spans = [0..<instances.count]
                imageScans = [.unknown]
            }
        }
    }

    private mutating func append(_ range: Range<Int>, gap: Int) {
        guard !range.isEmpty else { return }
        if let last = spans.last, range.lowerBound <= last.upperBound + gap {
            spans[spans.count - 1] = last.lowerBound..<range.upperBound
        } else {
            spans.append(range)
        }
    }

    private mutating func patch(held: [RenderInstance], instances: [RenderInstance],
                                indices: [UInt32], strict: Bool) -> Bool {
        held.withUnsafeBytes { old in
            instances.withUnsafeBytes { new in
                var ranges: [Range<Int>] = []
                var last = 0
                var i = 0
                while i < indices.count {
                    let start = Int(indices[i])
                    guard start >= last else { return false }
                    var end = start + 1
                    i += 1
                    while i < indices.count && Int(indices[i]) == end { end += 1; i += 1 }
                    guard end <= held.count else { return false }
                    if strict && !InstanceBytes.same(old, new, last, start - last) { return false }
                    if !InstanceBytes.same(old, new, start, end - start) { ranges.append(start..<end) }
                    last = end
                }
                guard !strict || InstanceBytes.same(old, new, last, held.count - last) else { return false }
                spans = ranges
                return true
            }
        }
    }

    private mutating func diff(held: [RenderInstance], instances: [RenderInstance], skip: Int, skipSuffix: Int,
                               clean: UploadCleanSpans) {
        let shared = min(held.count, instances.count) - skipSuffix
        var nextRange = 0, coalesce = true
        let block = InstanceBytes.block
        held.withUnsafeBytes { old in
            instances.withUnsafeBytes { new in
                guard old.baseAddress != new.baseAddress else { return }
                var start = skip
                while start < shared {
                    if nextRange < clean.count && start == clean[nextRange].start {
                        start = Int(clean[nextRange].end)
                        nextRange += 1
                        coalesce = false
                        continue
                    }
                    let cap = nextRange < clean.count ? Int(clean[nextRange].start) : shared
                    let end = min(cap, (start / block + 1) * block)
                    defer { start = end }
                    compared &+= UInt64(end - start)
                    if InstanceBytes.same(old, new, start, end - start) { continue }
                    var first = start
                    var last = end
                    while first + 1 < end {
                        compared &+= 1
                        if !InstanceBytes.same(old, new, first) { break }
                        first += 1
                    }
                    while last > first + 1 {
                        compared &+= 1
                        if !InstanceBytes.same(old, new, last - 1) { break }
                        last -= 1
                    }
                    append(first..<last, gap: coalesce ? block : 0)
                    coalesce = true
                }
            }
        }
        if instances.count > held.count { append(held.count..<instances.count, gap: coalesce ? block : 0) }
    }

    /// Reuse unchanged hashes without repeating image or pipeline decisions.
    /// Adjacent changed blocks share one write and one relative image hint.
    private mutating func diffHashes(_ instances: [RenderInstance], old: [InstanceBlockDigest],
                                     oldCount: Int, retainHashes: Bool) {
        let block = InstanceBytes.block
        var fresh: [InstanceBlockDigest] = []
        if retainHashes { fresh.reserveCapacity((instances.count + block - 1) / block) }
        var rebatch = oldCount != instances.count
        for start in stride(from: 0, to: instances.count, by: block) {
            let index = start / block, end = min(start + block, instances.count)
            let slice = instances[start..<end]
            let (a, b) = InstanceBlockDigest.hashBytes(slice)
            if old.indices.contains(index), old[index].first == a, old[index].second == b {
                if retainHashes { fresh.append(old[index]) }
                continue
            }
            let (key, scan) = InstanceBlockDigest.hashBatchAndImages(slice)
            if !old.indices.contains(index) || old[index].batch != key { rebatch = true }
            if retainHashes { fresh.append(InstanceBlockDigest(first: a, second: b, batch: key)) }
            if let last = spans.last, last.upperBound == start {
                imageScans[imageScans.count - 1].mergeShifted(prefixLength: last.count, next: scan)
                spans[spans.count - 1] = last.lowerBound..<end
            } else {
                spans.append(start..<end)
                imageScans.append(scan)
            }
        }
        if retainHashes { baseline.content = .hashes(fresh) }
        outcome = .full(changed: oldCount != instances.count || !spans.isEmpty, rebatch: rebatch)
        outcome.firstChanged = spans.first?.lowerBound ?? (oldCount > instances.count ? instances.count : nil)
    }

    /// Compact glyph omission can split or repair a span. Negative evidence
    /// survives a split, positive bounds belong to their original slice.
    func scans(for writes: [Range<Int>]) -> [SpanImageScan] {
        if writes == spans { return imageScans }
        var cursor = 0
        return writes.map { range in
            while cursor < spans.count && spans[cursor].upperBound <= range.lowerBound { cursor += 1 }
            guard spans.indices.contains(cursor), imageScans.indices.contains(cursor),
                  spans[cursor].lowerBound <= range.lowerBound, range.upperBound <= spans[cursor].upperBound else {
                return .unknown
            }
            return range == spans[cursor] || imageScans[cursor] == .provenNone ? imageScans[cursor] : .unknown
        }
    }
}

internal struct InstanceUploadStats {
    var strictCheck = false
    private var epoch = UploadSerial.next()
    private var stats = UploadFastPathSnapshot()

    var verify: Bool {
        #if DEBUG
        true
        #else
        strictCheck
        #endif
    }

    func snapshot(device: UInt64) -> UploadFastPathSnapshot {
        stats.withProducer(deviceEpoch: device, statsEpoch: epoch)
    }

    mutating func reset() {
        epoch = UploadSerial.next()
        stats = UploadFastPathSnapshot()
    }

    mutating func record(_ plan: InstanceWritePlan) {
        let bytes = UInt64(InstanceBytes.stride)
        stats.writeCalls &+= 1
        var proofCompared = plan.proofCompared
        switch plan.decision {
        case .noCandidate: break
        case let .admitted(_, checked, _):
            let skipped = plan.skippedTotal
            stats.prefixHits &+= 1
            stats.skippedPrefixInstances &+= UInt64(skipped)
            stats.skippedPrefixBytes &+= UInt64(skipped) &* bytes
            proofCompared &+= checked
        case let .rejected(reason, checked):
            stats.prefixFallbacks &+= 1
            reason.record(in: &stats.rejectReasons)
            proofCompared &+= checked
        }
        if plan.patchedSlots != nil { stats.patchedCalls &+= 1 }
        let scanned = UInt64(plan.patchedSlots ?? (plan.baseline.count - plan.skippedTotal))
        let uploaded = UInt64(plan.uploadedInstances)
        stats.scannedInstances &+= scanned
        stats.scannedBytes &+= scanned &* bytes
        stats.proofComparedInstances &+= proofCompared
        stats.comparedInstances &+= plan.compared &+ proofCompared
        stats.uploadedSpans &+= UInt64(plan.spans.count)
        stats.uploadedInstances &+= uploaded
        stats.uploadedBytes &+= uploaded &* bytes
    }
}
