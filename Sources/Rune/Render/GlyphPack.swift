import Foundation

public struct GlyphPackReasonBucket: Sendable, Equatable {
    public var draws: UInt64 = 0
    public var glyphs: UInt64 = 0

    public init() {}
    public mutating func record(_ count: UInt64) {
        draws &+= 1
        glyphs &+= count
    }

    public mutating func merge(_ other: Self) {
        draws &+= other.draws
        glyphs &+= other.glyphs
    }
}

public struct GlyphPackRejectReasons: Sendable, Equatable {
    public var subpixelLCD = GlyphPackReasonBucket()
    public var rotatedTransformed = GlyphPackReasonBucket()
    public var colorEmoji = GlyphPackReasonBucket()
    public var gradientClipFade = GlyphPackReasonBucket()
    public var mixedWithNonGlyph = GlyphPackReasonBucket()
    public var styleTableOverflow = GlyphPackReasonBucket()
    public var nonPlainPass = GlyphPackReasonBucket()
    public var invalidOrOtherGlyph = GlyphPackReasonBucket()

    public init() {}
    public mutating func merge(_ other: Self) {
        subpixelLCD.merge(other.subpixelLCD)
        rotatedTransformed.merge(other.rotatedTransformed)
        colorEmoji.merge(other.colorEmoji)
        gradientClipFade.merge(other.gradientClipFade)
        mixedWithNonGlyph.merge(other.mixedWithNonGlyph)
        styleTableOverflow.merge(other.styleTableOverflow)
        nonPlainPass.merge(other.nonPlainPass)
        invalidOrOtherGlyph.merge(other.invalidOrOtherGlyph)
    }
}

/// Draw-weighted analysis is independent of logical frame counts. Damage may
/// repaint a run several times and opaque occluders may skip it altogether.
public struct GlyphPackStats: Sendable, Equatable {
    public var logical = LogicalGlyphStats()
    public var emittedDraws: UInt64 = 0
    public var emittedInstances: UInt64 = 0
    public var emittedGlyphInstances: UInt64 = 0
    public var eligibleGrayGlyphInstances: UInt64 = 0
    public var eligibleWholeDrawRuns: UInt64 = 0
    public var eligibleWholeDrawGlyphs: UInt64 = 0
    public var eligiblePinnedGlyphRuns: UInt64 = 0
    public var eligiblePinnedGlyphs: UInt64 = 0
    public var compactStyleEntries: UInt64 = 0
    /// Run lengths 1, 2–4, 5–8, 9–16, 17–32, 33–64, 65–256 and greater.
    public private(set) var eligibleRunLenHistogram = SIMD8<UInt64>(repeating: 0)
    public var nonEligibleGlyphDraws: UInt64 = 0
    public var nonEligibleGlyphInstances: UInt64 = 0
    public var rejectReasons = GlyphPackRejectReasons()
    public var unmeasuredShadowAbsentDraws: UInt64 = 0
    public var unmeasuredShadowAbsentInstances: UInt64 = 0
    public var unmeasuredShadowAbsentGlyphs: UInt64 = 0
    public var splitSpans: UInt64 = 0
    public var unsplitSpans: UInt64 = 0
    public var pipelineBinds: UInt64 = 0
    public var bindGroupBinds: UInt64 = 0
    public var vertexBufferBinds: UInt64 = 0
    public var currentEmittedInstanceBytes: UInt64 = 0
    public var currentEmittedGlyphBytes: UInt64 = 0
    public var hypotheticalCompactGlyphBytes: UInt64 = 0
    public var hypotheticalStyleTableBytes: UInt64 = 0
    public var grossGlyphBytesSaved: UInt64 = 0
    public var actualUploadSpans: UInt64 = 0
    public var actualUploadInstances: UInt64 = 0
    public var actualUploadBytes: UInt64 = 0
    public var cpuInstancesCapBytes: UInt64 = 0
    public var gpuInstancesCapBytes: UInt64 = 0
    public var stagingDirectWrites: UInt64 = 0
    public var stagingStagedWrites: UInt64 = 0
    public var compactDrawnRuns: UInt64 = 0
    public var compactDrawnGlyphs: UInt64 = 0
    public var compactUploadGlyphs: UInt64 = 0
    public var compactUploadBytes: UInt64 = 0
    public var compactStyleUploadBytes: UInt64 = 0

    public init() {}

    public func eligibleGlyphPct() -> Double? {
        guard emittedGlyphInstances > 0 else { return nil }
        return 100 * Double(eligibleWholeDrawGlyphs) / Double(emittedGlyphInstances)
    }

    public func hypotheticalNetGlyphBytes() -> UInt64 {
        let (bytes, overflow) = hypotheticalCompactGlyphBytes.addingReportingOverflow(hypotheticalStyleTableBytes)
        return overflow ? .max : bytes
    }

    public func hypotheticalFixedBlockStyleBytes() -> UInt64 {
        let (bytes, overflow) = eligibleWholeDrawRuns.multipliedReportingOverflow(by: UInt64(COMPACT_STYLE_BLOCK_BYTES))
        return overflow ? .max : bytes
    }

    public func netGlyphBytesSaved() -> UInt64 {
        let bytes = hypotheticalNetGlyphBytes()
        return bytes < currentEmittedGlyphBytes ? currentEmittedGlyphBytes - bytes : 0
    }

    private static func bucket(_ count: UInt64) -> Int {
        switch count {
        case 0...1: 0
        case 2...4: 1
        case 5...8: 2
        case 9...16: 3
        case 17...32: 4
        case 33...64: 5
        case 65...256: 6
        default: 7
        }
    }

    private mutating func countDraw(_ length: UInt64) {
        emittedDraws &+= 1
        emittedInstances &+= length
        currentEmittedInstanceBytes &+= length &* UInt64(WIDE_INSTANCE_BYTES)
    }

    public mutating func recordEmittedDraw(_ instances: [RenderInstance], run: Range<Int>,
                                          slot: RunPipeline, eligibleWindowPass: Bool, expectedPage: UInt32) {
        guard !run.isEmpty else { return }
        let length = UInt64(run.count)
        countDraw(length)
        var glyphs: UInt64 = 0, gray: UInt64 = 0, lcdEligible: UInt64 = 0
        var lcd = false, transform = false, emoji = false, fade = false, invalid = false
        var mixed = run.lowerBound < 0 || run.upperBound > instances.count
        var overflow = false, styleCount = 0
        withUnsafeTemporaryAllocation(of: GlyphStyleKey.self, capacity: COMPACT_MAX_STYLES) { styles in
            styles.initialize(repeating: .zero)
            defer { styles.deinitialize() }
            for instance in instances[run.clamped(to: instances.indices)] {
                switch classifyGlyphInstance(instance, expectedPage: expectedPage) {
                case .eligibleGrayGlyph(let key), .eligibleLCDGlyph(let key):
                    if instance.radii.x > 0.5 {
                        guard slot == .lcd else {
                            lcd = true
                            glyphs &+= 1
                            continue
                        }
                        lcdEligible &+= 1
                    } else {
                        gray &+= 1
                    }
                    if !overflow, (styleCount == 0 || styles[styleCount - 1] != key),
                       !styles[..<styleCount].contains(key) {
                        if styleCount < COMPACT_MAX_STYLES {
                            styles[styleCount] = key
                            styleCount += 1
                        } else { overflow = true }
                    }
                case .subpixelLCD: lcd = true
                case .rotatedOrTransformed: transform = true
                case .clipFade: fade = true
                case .invalidOrOtherGlyph: invalid = true
                case .nonGlyph(let kind):
                    mixed = true
                    if kind == .image { emoji = true }
                    if kind == .gradient || kind == .radial { fade = true }
                    continue
                }
                glyphs &+= 1
            }
        }
        guard glyphs > 0 else { return }
        emittedGlyphInstances &+= glyphs
        eligibleGrayGlyphInstances &+= gray
        currentEmittedGlyphBytes &+= glyphs &* UInt64(WIDE_INSTANCE_BYTES)
        if gray > 0 && lcdEligible > 0 { lcd = true }
        if eligibleWindowPass && (gray == length || lcdEligible == length) && !overflow && !mixed {
            eligibleWholeDrawRuns &+= 1
            eligibleWholeDrawGlyphs &+= glyphs
            if slot == .pinnedGlyph || slot == .pinnedGlyphAtlas || slot == .lcd {
                eligiblePinnedGlyphRuns &+= 1
                eligiblePinnedGlyphs &+= glyphs
            }
            compactStyleEntries &+= UInt64(styleCount)
            eligibleRunLenHistogram[Self.bucket(glyphs)] &+= 1
            hypotheticalCompactGlyphBytes &+= glyphs &* UInt64(COMPACT_GLYPH_BYTES)
            hypotheticalStyleTableBytes &+= UInt64(styleCount * COMPACT_STYLE_ENTRY_BYTES)
            grossGlyphBytesSaved &+= glyphs &* UInt64(GLYPH_PACK_SAVED_BYTES_PER_GLYPH)
        } else {
            nonEligibleGlyphDraws &+= 1
            nonEligibleGlyphInstances &+= glyphs
            hypotheticalCompactGlyphBytes &+= glyphs &* UInt64(WIDE_INSTANCE_BYTES)
            if lcd { rejectReasons.subpixelLCD.record(glyphs) }
            if transform { rejectReasons.rotatedTransformed.record(glyphs) }
            if emoji { rejectReasons.colorEmoji.record(glyphs) }
            if fade { rejectReasons.gradientClipFade.record(glyphs) }
            if mixed { rejectReasons.mixedWithNonGlyph.record(glyphs) }
            if overflow { rejectReasons.styleTableOverflow.record(glyphs) }
            if !eligibleWindowPass { rejectReasons.nonPlainPass.record(glyphs) }
            if invalid { rejectReasons.invalidOrOtherGlyph.record(glyphs) }
        }
    }

    public mutating func recordShadowAbsentDraw(_ kinds: [RunKind], run: Range<Int>) {
        guard !run.isEmpty else { return }
        countDraw(UInt64(run.count))
        unmeasuredShadowAbsentDraws &+= 1
        unmeasuredShadowAbsentInstances &+= UInt64(run.count)
        for kind in kinds[run.clamped(to: kinds.indices)] {
            if kind == .atlasGlyph || kind == .outlineGlyph || kind == .lcdGlyph || kind == .lcdOutlineGlyph {
                unmeasuredShadowAbsentGlyphs &+= 1
            }
        }
    }

    public mutating func merge(_ other: Self) {
        logical.merge(other.logical)
        rejectReasons.merge(other.rejectReasons)
        eligibleRunLenHistogram &+= other.eligibleRunLenHistogram
        emittedDraws &+= other.emittedDraws
        emittedInstances &+= other.emittedInstances
        emittedGlyphInstances &+= other.emittedGlyphInstances
        eligibleGrayGlyphInstances &+= other.eligibleGrayGlyphInstances
        eligibleWholeDrawRuns &+= other.eligibleWholeDrawRuns
        eligibleWholeDrawGlyphs &+= other.eligibleWholeDrawGlyphs
        eligiblePinnedGlyphRuns &+= other.eligiblePinnedGlyphRuns
        eligiblePinnedGlyphs &+= other.eligiblePinnedGlyphs
        compactStyleEntries &+= other.compactStyleEntries
        nonEligibleGlyphDraws &+= other.nonEligibleGlyphDraws
        nonEligibleGlyphInstances &+= other.nonEligibleGlyphInstances
        unmeasuredShadowAbsentDraws &+= other.unmeasuredShadowAbsentDraws
        unmeasuredShadowAbsentInstances &+= other.unmeasuredShadowAbsentInstances
        unmeasuredShadowAbsentGlyphs &+= other.unmeasuredShadowAbsentGlyphs
        splitSpans &+= other.splitSpans
        unsplitSpans &+= other.unsplitSpans
        pipelineBinds &+= other.pipelineBinds
        bindGroupBinds &+= other.bindGroupBinds
        vertexBufferBinds &+= other.vertexBufferBinds
        currentEmittedInstanceBytes &+= other.currentEmittedInstanceBytes
        currentEmittedGlyphBytes &+= other.currentEmittedGlyphBytes
        hypotheticalCompactGlyphBytes &+= other.hypotheticalCompactGlyphBytes
        hypotheticalStyleTableBytes &+= other.hypotheticalStyleTableBytes
        grossGlyphBytesSaved &+= other.grossGlyphBytesSaved
        actualUploadSpans &+= other.actualUploadSpans
        actualUploadInstances &+= other.actualUploadInstances
        actualUploadBytes &+= other.actualUploadBytes
        stagingDirectWrites &+= other.stagingDirectWrites
        stagingStagedWrites &+= other.stagingStagedWrites
        compactDrawnRuns &+= other.compactDrawnRuns
        compactDrawnGlyphs &+= other.compactDrawnGlyphs
        compactUploadGlyphs &+= other.compactUploadGlyphs
        compactUploadBytes &+= other.compactUploadBytes
        compactStyleUploadBytes &+= other.compactStyleUploadBytes
        cpuInstancesCapBytes = max(cpuInstancesCapBytes, other.cpuInstancesCapBytes)
        gpuInstancesCapBytes = max(gpuInstancesCapBytes, other.gpuInstancesCapBytes)
    }

    public func formatSummary() -> String {
        let pct = eligibleGlyphPct().map { String(format: "%.1f%%", $0) } ?? "n/a"
        let r = rejectReasons
        func b(_ bucket: GlyphPackReasonBucket) -> String { "\(bucket.draws)/\(bucket.glyphs)" }
        return "draws=\(emittedDraws) inst=\(emittedInstances) glyphs=\(emittedGlyphInstances) gray_elig=\(eligibleGrayGlyphInstances) "
            + "whole_runs=\(eligibleWholeDrawRuns)/\(eligibleWholeDrawGlyphs) (\(pct)) non_elig=\(nonEligibleGlyphDraws)/\(nonEligibleGlyphInstances) "
            + "[lcd=\(b(r.subpixelLCD)) rot=\(b(r.rotatedTransformed)) emoji=\(b(r.colorEmoji)) fade=\(b(r.gradientClipFade)) "
            + "mixed=\(b(r.mixedWithNonGlyph)) style_ovf=\(b(r.styleTableOverflow)) pass=\(b(r.nonPlainPass)) other=\(b(r.invalidOrOtherGlyph))] "
            + "unmeasured=\(unmeasuredShadowAbsentDraws)/\(unmeasuredShadowAbsentGlyphs) "
            + "bytes=\(currentEmittedGlyphBytes)B->\(hypotheticalCompactGlyphBytes)B+\(hypotheticalStyleTableBytes)B(style) "
            + "save=\(grossGlyphBytesSaved)B(gross)/\(netGlyphBytesSaved())B(net) "
            + "compact=\(compactDrawnRuns)/\(compactDrawnGlyphs)/up:\(compactUploadBytes)B+\(compactStyleUploadBytes)B "
            + "spans=split:\(splitSpans)/unsplit:\(unsplitSpans) binds=pipe:\(pipelineBinds)/bg:\(bindGroupBinds)/vb:\(vertexBufferBinds) "
            + "upload=\(actualUploadSpans)spans/\(actualUploadBytes)B cap=cpu:\(cpuInstancesCapBytes)B/gpu:\(gpuInstancesCapBytes)B"
    }
}

/// An opt-in recorder. No per-instance classification or draw callback is
/// installed by a renderer until recording is enabled.
public final class GlyphPackRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var enabled = false
    private var stats = GlyphPackStats()

    public init() {}
    public var isEnabled: Bool { RenderFrameProfile.shared.reportPack || lock.withLock { enabled } }
    public func setEnabled(_ value: Bool) { lock.withLock { enabled = value } }
    public func snapshot() -> GlyphPackStats { lock.withLock { stats } }
    public func take() -> GlyphPackStats {
        lock.withLock {
            defer { stats = GlyphPackStats() }
            return stats
        }
    }
    public func reset() { lock.withLock { stats = GlyphPackStats() } }
    public func merge(_ local: GlyphPackStats) {
        lock.withLock { if enabled { stats.merge(local) } }
        RenderFrameProfile.shared.merge(local)
    }

    func recordUpload(instances: [RenderInstance], plan: InstanceWritePlan,
                      compact: CompactGlyphUpload, direct: Bool = true) {
        guard isEnabled else { return }
        var local = GlyphPackStats()
        local.logical = classifyLogicalInstances(instances)
        local.actualUploadSpans = UInt64(plan.spans.count)
        local.actualUploadInstances = UInt64(plan.uploadedInstances)
        local.actualUploadBytes = UInt64(plan.uploadedInstances * WIDE_INSTANCE_BYTES)
        local.cpuInstancesCapBytes = UInt64(instances.capacity * WIDE_INSTANCE_BYTES)
        local.gpuInstancesCapBytes = UInt64(plan.baseline.environment.bufferSize)
        let writes = UInt64(plan.spans.count + compact.styleWrites.count + (compact.glyphWrites.isEmpty ? 0 : 1))
        if direct { local.stagingDirectWrites = writes } else { local.stagingStagedWrites = writes }
        local.compactUploadGlyphs = UInt64(compact.glyphWrites.count)
        local.compactUploadBytes = UInt64(compact.glyphWrites.count * COMPACT_GLYPH_BYTES)
        local.compactStyleUploadBytes = UInt64(compact.uploadedStyleBytes)
        merge(local)
    }
}

#if canImport(Metal) && canImport(QuartzCore)
extension MetalRenderer {
    public func setCompactGlyphsEnabled(_ enabled: Bool) { renderEngine.uploader.compactGlyphsEnabled = enabled }
    public func setGlyphPackTelemetry(_ enabled: Bool) { renderEngine.uploader.glyphPackRecorder.setEnabled(enabled) }
    public func glyphPackTelemetryEnabled() -> Bool { renderEngine.uploader.glyphPackRecorder.isEnabled }
    public func glyphPackStats() -> GlyphPackStats { renderEngine.uploader.glyphPackRecorder.snapshot() }
    public func takeGlyphPackStats() -> GlyphPackStats { renderEngine.uploader.glyphPackRecorder.take() }
    public func resetGlyphPackStats() { renderEngine.uploader.glyphPackRecorder.reset() }
}
#endif

extension OffscreenGPURenderer {
    private var glyphRecorder: GlyphPackRecorder? {
        #if canImport(Metal) && canImport(QuartzCore)
        return metal.renderEngine.uploader.glyphPackRecorder
        #elseif canImport(CRuneOffscreenGL)
        return gl.compactGlyphs.recorder
        #else
        return nil
        #endif
    }

    public func setCompactGlyphsEnabled(_ enabled: Bool) {
        #if canImport(Metal) && canImport(QuartzCore)
        metal.setCompactGlyphsEnabled(enabled)
        #elseif canImport(CRuneOffscreenGL)
        gl.setCompactGlyphsEnabled(enabled)
        #endif
    }

    public func setGlyphPackTelemetry(_ enabled: Bool) { glyphRecorder?.setEnabled(enabled) }
    public func glyphPackTelemetryEnabled() -> Bool { glyphRecorder?.isEnabled == true }
    public func glyphPackStats() -> GlyphPackStats { glyphRecorder?.snapshot() ?? GlyphPackStats() }
    public func takeGlyphPackStats() -> GlyphPackStats { glyphRecorder?.take() ?? GlyphPackStats() }
    public func resetGlyphPackStats() { glyphRecorder?.reset() }
}

/// Count only ranges reached after damage, page binding and occlusion culling.
final class GlyphDrawObservation {
    let instances: [RenderInstance]?
    let kinds: [RunKind]
    var local = GlyphPackStats()
    private var splitInstances: UInt64 = 0
    private var wholeInstances: UInt64 = 0

    func finish(_ recorder: GlyphPackRecorder) {
        RenderFrameProfile.shared.record(split: splitInstances, whole: wholeInstances)
        recorder.merge(local)
    }

    init(_ instances: [RenderInstance], hasShadow: Bool) {
        self.instances = hasShadow ? instances : nil
        kinds = hasShadow ? [] : instances.map(RunKind.of)
    }

    func observe(_ run: Range<Int>, flags: UInt32) {
        let compact = flags & 1 != 0
        let split = compact || flags & 16 != 0
        if split {
            splitInstances &+= UInt64(run.count)
            local.splitSpans &+= 1
        } else {
            wholeInstances &+= UInt64(run.count)
            local.unsplitSpans &+= 1
        }
        if compact {
            local.compactDrawnRuns &+= 1
            local.compactDrawnGlyphs &+= UInt64(run.count)
        }
        local.pipelineBinds &+= 1
        local.vertexBufferBinds &+= 1
        local.bindGroupBinds &+= 1
        guard let instances else {
            local.recordShadowAbsentDraw(kinds, run: run)
            return
        }
        let page = instances[run].first(where: { $0.params.y == KIND_GLYPH })
            .flatMap { UInt32(exactly: $0.params.z) } ?? 0
        local.recordEmittedDraw(instances, run: run, slot: flags & 4 != 0 ? .lcd : compact ? .pinnedGlyphAtlas : .general,
                                eligibleWindowPass: flags & 10 == 0, expectedPage: page)
    }
}
