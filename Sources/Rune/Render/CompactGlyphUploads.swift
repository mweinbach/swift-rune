import Foundation

/// CPU shadows may be released on idle without invalidating GPU contents.
/// Buffer replacement is different because the GPU then needs a complete copy.
public enum CompactGPUSync: Sendable, Equatable {
    case unsynced, syncedWithShadow, syncedIdle
    public var isSynced: Bool { self != .unsynced }

    @discardableResult
    public mutating func step(_ event: CompactSyncEvent) -> CompactSyncEffect {
        switch event {
        case .buffersRecreated:
            self = .unsynced
            return .none
        case .uploadedWithShadow:
            self = .syncedWithShadow
            return .none
        case .shadowReleased:
            if self == .syncedWithShadow { self = .syncedIdle }
            return .clearShadow
        case .forgotten:
            self = .unsynced
            return .clearPlanAndShadow
        }
    }
}

public enum CompactSyncEvent: Sendable, Equatable {
    case buffersRecreated, uploadedWithShadow, shadowReleased, forgotten
}

public enum CompactSyncEffect: Sendable, Equatable {
    case none, clearShadow, clearPlanAndShadow
}

/// Each in-flight wide buffer owns its own compact stream, preventing writes
/// intended for one command from changing what an earlier command sees.
struct CompactGlyphState: Sendable {
    var sync: CompactGPUSync = .unsynced
    var plan = CompactGlyphPlan()
    var wideSkipped: [Range<Int>] = []
    var wideCount = 0
    var glyphCount = 0
    var styleCount = 0
    var enabled = false
    var lastUpload: TimeInterval = 0

    mutating func trimCPUShadow(at time: TimeInterval? = nil) {
        if time == nil || time! - lastUpload >= 2 {
            if sync.step(.shadowReleased) == .clearShadow { plan.discardShadow() }
        }
        plan.shrinkOversized()
        if wideSkipped.capacity > 2 * max(16, wideSkipped.count) {
            wideSkipped = wideSkipped.map { $0 }
        }
    }

    var heapBytes: Int { plan.heapBytes + wideSkipped.capacity * MemoryLayout<Range<Int>>.stride }
}

/// A transactional delta. Graphics backends install `next` only if the
/// submission actually consumed the arrays. In particular, presenting
/// unchanged damage must not promote a skipped write to resident data.
struct CompactGlyphUpload {
    var next = CompactGlyphState()
    var glyphWrites = 0..<0
    var styleWrites: [Range<Int>] = []
    var dirtyWithRepairs: [Range<Int>]
    var wideWrites: [Range<Int>] = []
    var uploadedStyleBytes: Int { styleWrites.reduce(0) { $0 + $1.count * COMPACT_STYLE_ENTRY_BYTES } }

    init(previous: CompactGlyphState?, baseline: InstanceUploadBaseline?, instances: [RenderInstance],
         dirty: [Range<Int>], allowed: Bool, allowLCD: Bool = false,
         effectiveLCD: Bool? = nil, lcdPipelineBuilt: Bool? = nil,
         now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        dirtyWithRepairs = dirty
        let effective = effectiveLCD ?? allowLCD, built = lcdPipelineBuilt ?? allowLCD
        if let previous, previous.sync.isSynced, allowed == previous.enabled,
           previous.plan.matchesSyncBasis(effectiveLCD: effective, lcdPipelineBuilt: built),
           previous.wideCount == instances.count,
           Self.unchanged(held: baseline?.shadow, instances: instances, dirty: dirty) {
            next = previous
        } else {
            if allowed {
                if let previous, previous.enabled, previous.sync == .syncedWithShadow {
                    next.plan = previous.plan
                    next.plan.packFromWithLCD(instances, firstDirty: dirty.first?.lowerBound ?? instances.count,
                                              allowLCD: allowLCD)
                } else if hasCompactGlyphCandidate(instances) {
                    next.plan.packWithLCD(instances, allowLCD: allowLCD)
                }
            }
            next.plan.noteSyncBasis(effectiveLCD: effective, lcdPipelineBuilt: built)
            next.enabled = allowed
            next.wideCount = instances.count
            next.glyphCount = next.plan.glyphs.count
            next.styleCount = next.plan.styles.count
            next.wideSkipped = next.plan.runs.map(\.wideRange)
            next.lastUpload = now
            next.sync.step(.uploadedWithShadow)
            if previous?.sync == .syncedWithShadow, let old = previous?.plan {
                glyphWrites = Self.changed(next.plan.glyphs, old.glyphs, 0..<next.glyphCount)
                for start in stride(from: 0, to: next.styleCount, by: COMPACT_MAX_STYLES) {
                    let span = start..<min(start + COMPACT_MAX_STYLES, next.styleCount)
                    let delta = Self.changed(next.plan.styles, old.styles, span)
                    if !delta.isEmpty { styleWrites.append(delta) }
                }
            } else {
                forceCompleteUpload()
            }
        }
        if let previous, !previous.wideSkipped.isEmpty {
            forEachRepairRange(previous: previous.wideSkipped, skipped: next.wideSkipped,
                               flushed: dirty, maxLength: instances.count) {
                dirtyWithRepairs.append($0)
            }
            if dirtyWithRepairs.count > dirty.count {
                dirtyWithRepairs.sort { $0.lowerBound < $1.lowerBound }
                var merged: [Range<Int>] = []
                for range in dirtyWithRepairs {
                    if let last = merged.last, range.lowerBound <= last.upperBound {
                        merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
                    } else {
                        merged.append(range)
                    }
                }
                dirtyWithRepairs = merged
            }
        }
        if next.wideSkipped.isEmpty {
            wideWrites = dirtyWithRepairs
        } else {
            for span in dirtyWithRepairs {
                forEachWideWrite(span, excluded: next.wideSkipped) { wideWrites.append($0) }
            }
        }
    }

    /// Replacing either GPU storage buffer forces both streams to refresh.
    /// The caller must re-pack if the shadow was discarded before replacement.
    mutating func forceCompleteUpload() {
        precondition(next.glyphCount == next.plan.glyphs.count && next.styleCount == next.plan.styles.count)
        glyphWrites = 0..<next.glyphCount
        styleWrites.removeAll(keepingCapacity: true)
        for start in stride(from: 0, to: next.styleCount, by: COMPACT_MAX_STYLES) {
            styleWrites.append(start..<min(start + COMPACT_MAX_STYLES, next.styleCount))
        }
    }

    /// A rectangle-only patch cannot change text membership or style. Check
    /// both the old and new kind so transitions into and out of text are seen.
    private static func unchanged(held: [RenderInstance]?, instances: [RenderInstance],
                                  dirty: [Range<Int>]) -> Bool {
        guard !dirty.isEmpty else { return true }
        guard let held, held.count == instances.count else { return false }
        func affectsPlan(_ tag: Float) -> Bool {
            tag == KIND_GLYPH || tag == KIND_LAYER || tag == KIND_LAYER_END
        }
        for span in dirty {
            for index in span {
                if affectsPlan(instances[index].params.y) || affectsPlan(held[index].params.y) { return false }
            }
        }
        return true
    }

    /// One bounded transfer per changed style block and one for glyph vertices.
    /// Both record layouts are dense, without padding or reference fields.
    private static func changed<T>(_ new: [T], _ old: [T], _ range: Range<Int>) -> Range<Int> {
        guard !range.isEmpty, range.lowerBound < old.count else { return range }
        let shared = min(range.upperBound, old.count)
        let size = MemoryLayout<T>.stride
        return new.withUnsafeBytes { a in
            old.withUnsafeBytes { b in
                let na = a.baseAddress!, ob = b.baseAddress!
                func equal(_ i: Int) -> Bool {
                    memcmp(na.advanced(by: i * size), ob.advanced(by: i * size), size) == 0
                }
                var start = range.lowerBound, end = range.upperBound
                while start < shared && equal(start) { start += 1 }
                if end == shared {
                    while end > start && equal(end - 1) { end -= 1 }
                }
                return start..<end
            }
        }
    }
}
