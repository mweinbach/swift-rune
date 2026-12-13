/// Exact 1:1 sampling limits keep the nearest-tap optimization inside the
/// coordinate range where pixel and texel centers remain distinguishable.
public let MAX_UNIT_SPAN: Float = 16_384
public let MAX_CLAMPED_ORIGIN: Float = 1_048_576
public let MAX_WRAPPED_COORD: Float = 65_536
public let UNIT_SPAN_EPS: Float = 1 / 4096

@inline(__always) private func wholeImageCoordinate(_ value: Float) -> Bool {
    value.isFinite && value.rounded(.down) == value
}

/// At integer origins one bilinear tap has full weight. A small residual
/// from fitting a crop is allowed only for clamped, positive spans. Wrapped
/// images repeat their tile, so even a tiny scale mismatch can accumulate.
public func isUnitAlignedImage(_ item: RenderInstance) -> Bool {
    let p = item.params
    guard p.y == KIND_IMAGE, p.z >= 0, p.z <= 255, p.w >= 0, p.w <= 16 else { return false }
    let uv = item.uv
    guard wholeImageCoordinate(uv.x), wholeImageCoordinate(uv.y),
          uv.x >= 0, uv.y >= 0, uv.x <= MAX_CLAMPED_ORIGIN, uv.y <= MAX_CLAMPED_ORIGIN,
          uv.z.isFinite, uv.w.isFinite else { return false }
    let r = item.rect
    if UInt32(p.w + 0.5) <= 1 {
        return wholeImageCoordinate(r.x) && wholeImageCoordinate(r.y)
            && wholeImageCoordinate(r.z) && wholeImageCoordinate(r.w)
            && abs(r.x) <= MAX_CLAMPED_ORIGIN && abs(r.y) <= MAX_CLAMPED_ORIGIN
            && r.z >= 1 && r.z <= MAX_UNIT_SPAN && r.w >= 1 && r.w <= MAX_UNIT_SPAN
            && abs(uv.z - r.z) <= UNIT_SPAN_EPS && abs(uv.w - r.w) <= UNIT_SPAN_EPS
    }
    let tile = item.border
    return wholeImageCoordinate(tile.x) && wholeImageCoordinate(tile.y)
        && wholeImageCoordinate(tile.z) && wholeImageCoordinate(tile.w)
        && tile.z >= 1 && tile.z <= MAX_UNIT_SPAN && tile.w >= 1 && tile.w <= MAX_UNIT_SPAN
        && uv.z == tile.z && uv.w == tile.w
        && abs(tile.x) <= MAX_WRAPPED_COORD && abs(tile.y) <= MAX_WRAPPED_COORD
        && r.x.isFinite && r.y.isFinite && r.z.isFinite && r.w.isFinite
        && abs(r.x) <= MAX_WRAPPED_COORD && abs(r.y) <= MAX_WRAPPED_COORD
        && abs(r.x + r.z) <= MAX_WRAPPED_COORD && abs(r.y + r.w) <= MAX_WRAPPED_COORD
}

public func isPromotableUnitImage(_ item: RenderInstance) -> Bool {
    isUnitAlignedImage(item) && UInt32(item.params.z + 0.5) & IMAGE_FLAG_NEAREST == 0
}

/// Information gathered while classifying an instance span. Coordinates are
/// relative to the start of that span even when it is a non-zero-based slice.
public enum SpanImageScan: Equatable, Sendable {
    case provenNone
    case bounds(first: Int, last: Int)
    case prefix(scanned: Int, bounds: ClosedRange<Int>?)
    case unknown

    public mutating func observe(offset: Int, instance: RenderInstance) {
        if instance.params.y == KIND_IMAGE && isPromotableUnitImage(instance) {
            recordPromotable(offset: offset)
        }
    }

    public mutating func recordPromotable(offset: Int) {
        switch self {
        case .provenNone: self = .bounds(first: offset, last: offset)
        case .bounds(let first, let last): self = .bounds(first: min(first, offset), last: max(last, offset))
        case .prefix, .unknown: break
        }
    }

    public func truncated(at offset: Int) -> Self {
        guard offset > 0 else { return .unknown }
        switch self {
        case .provenNone: return .prefix(scanned: offset, bounds: nil)
        case .bounds(let first, let last):
            guard first <= last else { return .unknown }
            return .prefix(scanned: offset, bounds: first...last)
        case .prefix, .unknown: return self
        }
    }

    public mutating func mergeShifted(prefixLength: Int, next: Self) {
        let prior: ClosedRange<Int>?
        switch self {
        case .unknown, .prefix: return
        case .provenNone: prior = nil
        case .bounds(let first, let last):
            guard first <= last else { self = .unknown; return }
            prior = first...last
        }
        guard prefixLength >= 0 else { self = .unknown; return }
        func shifted(_ value: Int) -> Int? {
            guard value >= 0, value <= Int.max - prefixLength else { return nil }
            return prefixLength + value
        }
        switch next {
        case .provenNone: break
        case .bounds(let first, let last):
            guard let begin = shifted(first), let end = shifted(last), begin <= end else {
                self = .unknown
                return
            }
            self = .bounds(first: prior?.lowerBound ?? begin, last: end)
        case .prefix(let scanned, let bounds):
            guard let count = shifted(scanned) else { self = .unknown; return }
            var merged = prior
            if let bounds {
                guard let begin = shifted(bounds.lowerBound), let end = shifted(bounds.upperBound) else {
                    self = .unknown
                    return
                }
                merged = (prior?.lowerBound ?? begin)...end
            }
            self = .prefix(scanned: count, bounds: merged)
        case .unknown:
            self = truncated(at: prefixLength)
        }
    }

    public func resolved(in slice: ArraySlice<RenderInstance>) -> Range<Int>? {
        let start = slice.startIndex
        func find(_ skip: Int) -> Range<Int>? {
            let tail = slice.dropFirst(skip)
            guard let first = tail.firstIndex(where: isPromotableUnitImage) else { return nil }
            let last = tail[first...].lastIndex(where: isPromotableUnitImage) ?? first
            return (first - start)..<(last - start + 1)
        }
        switch self {
        case .provenNone: return nil
        case .bounds(let first, let last):
            guard first >= 0, first <= last, last < slice.count else { return find(0) }
            return first..<(last + 1)
        case .prefix(let count, let bounds):
            let scanned = min(max(count, 0), slice.count)
            guard let bounds else { return find(scanned) }
            guard bounds.lowerBound >= 0, bounds.upperBound < scanned else { return find(0) }
            let last = slice.dropFirst(scanned).lastIndex(where: isPromotableUnitImage)
            return bounds.lowerBound..<((last.map { $0 - start } ?? bounds.upperBound) + 1)
        case .unknown: return find(0)
        }
    }
}

private func appendPromoted(_ slice: ArraySlice<RenderInstance>, bounds: Range<Int>,
                            to scratch: inout [RenderInstance]) {
    let start = scratch.count
    let lo = slice.startIndex + bounds.lowerBound
    let hi = slice.startIndex + bounds.upperBound
    scratch.append(contentsOf: slice[lo..<hi])
    for i in start..<scratch.count where isPromotableUnitImage(scratch[i]) {
        let bits = UInt32(scratch[i].params.z + 0.5)
        scratch[i].params.z = Float(bits | IMAGE_FLAG_NEAREST)
    }
}

/// Copies the smallest contiguous region containing every promoted image.
/// Other instances are borrowed from the immutable CPU frame by the uploader.
@discardableResult
public func preparePromotedSubslice(_ slice: ArraySlice<RenderInstance>, scratch: inout [RenderInstance],
                                   scan: SpanImageScan = .unknown) -> Range<Int>? {
    scratch.removeAll(keepingCapacity: true)
    guard let bounds = scan.resolved(in: slice) else { return nil }
    appendPromoted(slice, bounds: bounds, to: &scratch)
    return bounds
}

/// Emit a borrowed prefix, promoted region and borrowed suffix at exact byte
/// offsets while keeping the original frame and diff baseline unchanged.
public func writePromoted(_ slice: ArraySlice<RenderInstance>, start: Int, scratch: inout [RenderInstance],
                          scan: SpanImageScan = .unknown, _ write: (Int, UnsafeRawBufferPointer) -> Void) {
    guard !slice.isEmpty, start >= 0, start <= Int.max / WIDE_INSTANCE_BYTES - slice.count else { return }
    guard let bounds = preparePromotedSubslice(slice, scratch: &scratch, scan: scan) else {
        slice.withUnsafeBytes { write(start * WIDE_INSTANCE_BYTES, $0) }
        return
    }
    if bounds.lowerBound > 0 {
        slice.prefix(bounds.lowerBound).withUnsafeBytes { write(start * WIDE_INSTANCE_BYTES, $0) }
    }
    scratch.withUnsafeBytes { write((start + bounds.lowerBound) * WIDE_INSTANCE_BYTES, $0) }
    if bounds.upperBound < slice.count {
        slice.dropFirst(bounds.upperBound).withUnsafeBytes { write((start + bounds.upperBound) * WIDE_INSTANCE_BYTES, $0) }
    }
    scratch.removeAll(keepingCapacity: true)
}

/// The GL backend consumes its whole span list during a single C submission,
/// so it borrows all changed middle pieces from the same packed scratch buffer.
struct ImagePromotionScratch {
    private(set) var copies: [RenderInstance] = []
    private(set) var spans: [UInt32] = []

    mutating func prepare(_ instances: [RenderInstance], spans ranges: [Range<Int>],
                          scans: [SpanImageScan] = []) {
        clear()
        guard instances.count <= UInt32.max else { return }
        for (index, range) in ranges.enumerated() {
            let hint = scans.indices.contains(index) ? scans[index] : .unknown
            let slice = instances[range]
            guard let span = hint.resolved(in: slice) else { continue }
            spans.append(UInt32(range.lowerBound + span.lowerBound))
            spans.append(UInt32(span.count))
            spans.append(UInt32(copies.count))
            appendPromoted(slice, bounds: span, to: &copies)
        }
    }

    mutating func clear() {
        copies.removeAll(keepingCapacity: true)
        spans.removeAll(keepingCapacity: true)
    }

    mutating func trim() {
        copies.removeAll()
        spans.removeAll()
    }
}
