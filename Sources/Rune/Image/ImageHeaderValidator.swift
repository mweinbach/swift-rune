import Foundation

// MARK: - Pre-Decode Image Header & AVIF Limits Validation (`crates/rune-image/src/header.rs`, `avif/limits.rs`)

/// Pre-decode ISO-BMFF and AV1 header validation so oversized or malformed AVIF inputs fail
/// before a decoder allocates raster buffers (`crates/rune-image/src/avif/limits.rs`).
public enum AvifLimits: Sendable {
    public static let alphaAuxURN: [UInt8] = Array("urn:mpeg:mpegB:cicp:systems:auxiliary:alpha".utf8)

    private static func tooLarge() -> ImageLoadError { ImageLoadError("AVIF is too large") }
    private static func invalid(_ msg: String) -> ImageLoadError { ImageLoadError("AVIF: \(msg)") }

    /// An AVIF brand declared in an ISO-BMFF `ftyp` box (`avif/mod.rs::FtypBrand`, `5a228fe80`).
    public enum FtypBrand: Sendable, Equatable {
        /// `avif`: a still image.
        case still
        /// `avis`: an image sequence.
        case sequence
    }

    /// The AVIF brand an ISO-BMFF `ftyp` box declares, checking the major brand and the first 32
    /// compatible brands like Chromium's AVIF sniffer (`avis` wins over `avif`).
    public static func ftypBrand(_ bytes: UnsafeBufferPointer<UInt8>) -> FtypBrand? {
        guard bytes.count >= 12,
              bytes[4] == 0x66, bytes[5] == 0x74, bytes[6] == 0x79, bytes[7] == 0x70 else {
            return nil
        }
        let size32 = readBE32(bytes, 0)
        let hdr: Int
        let end: Int
        if size32 == 0 {
            hdr = 8; end = bytes.count
        } else if size32 == 1 {
            guard bytes.count >= 16 else { return nil }
            let s64 = readBE64(bytes, 8)
            guard s64 >= 16, s64 <= UInt64(Int.max) else { return nil }
            hdr = 16; end = min(Int(s64), bytes.count)
        } else if size32 < 8 {
            return nil
        } else {
            hdr = 8; end = min(Int(clamping: size32), bytes.count)
        }
        guard end >= hdr + 4 else { return nil }
        func matches(_ at: Int, _ b0: UInt8, _ b1: UInt8, _ b2: UInt8, _ b3: UInt8) -> Bool {
            bytes[at] == b0 && bytes[at + 1] == b1 && bytes[at + 2] == b2 && bytes[at + 3] == b3
        }
        var hasStill = matches(hdr, 0x61, 0x76, 0x69, 0x66) // "avif"
        if matches(hdr, 0x61, 0x76, 0x69, 0x73) { // "avis"
            return .sequence
        }
        if end >= hdr + 12 {
            var p = hdr + 8
            var checked = 0
            while p + 4 <= end && checked < 32 {
                if matches(p, 0x61, 0x76, 0x69, 0x73) { return .sequence }
                if matches(p, 0x61, 0x76, 0x69, 0x66) { hasStill = true }
                p += 4
                checked += 1
            }
        }
        return hasStill ? .still : nil
    }

    public static func ftypBrand(_ data: Data) -> FtypBrand? {
        data.withUnsafeBytes { raw in
            ftypBrand(raw.bindMemory(to: UInt8.self))
        }
    }

    public static func ftypBrand(_ bytes: [UInt8]) -> FtypBrand? {
        bytes.withUnsafeBufferPointer { ftypBrand($0) }
    }

    /// Sniffs whether `bytes` starts with an ISO-BMFF `ftyp` box with `avif` or `avis` in its
    /// major brand or first 32 compatible brands (`avif/mod.rs::is_avif`, `5a228fe80`).
    public static func isAvif(_ data: Data) -> Bool {
        ftypBrand(data) != nil
    }

    public static func check(_ data: Data, limits: ImageLimits = .new()) throws {
        _ = try inspect(data, limits: limits)
    }

    /// Validates an AVIF still container and its AV1 sequence/frame headers against `limits`,
    /// returning any embedded primary-item ICC profile from `colr` (`prof`/`rICC`).
    public static func inspect(_ data: Data, limits: ImageLimits = .new()) throws -> Data? {
        let bytes = Array(data)
        return try inspect(bytes, limits: limits)
    }

    public static func inspect(_ bytes: [UInt8], limits: ImageLimits = .new()) throws -> Data? {
        try inspectWithDimensions(bytes, limits: limits).icc
    }

    internal static func inspectWithDimensions(
        _ bytes: [UInt8], limits: ImageLimits
    ) throws -> (icc: Data?, dimensions: (UInt32, UInt32)) {
        var top = BoxIter(bytes: bytes, start: 0, end: bytes.count, base: 0)
        guard let first = try top.nextBox() else { throw invalid("empty file") }
        guard first.kind == fourCC("ftyp") else { throw invalid("ftyp box must occur first") }
        guard first.end - first.start >= 4 else { throw invalid("truncated ftyp") }
        let brand = fourCCAt(bytes, first.start)
        if brand == fourCC("avis") { throw invalid("animated AVIF is not supported") }
        if brand != fourCC("avif") { throw invalid("ftyp major brand must be avif") }

        var meta: Meta?
        var mdats: [Mdat] = []
        while let b = try top.nextBox() {
            if b.kind == fourCC("meta") {
                if meta != nil { throw invalid("duplicate meta box") }
                meta = try parseMeta(bytes, start: b.start, end: b.end)
            } else if b.kind == fourCC("mdat"), b.end > b.start {
                mdats.append(Mdat(offset: b.fileOffset, start: b.start, end: b.end))
            }
        }
        guard let meta else { throw invalid("missing meta box") }
        guard let primaryId = meta.primaryItemId else { throw invalid("missing pitm box") }
        let alphaId = meta.auxlRefs
            .filter { $0.1 == primaryId }
            .map { $0.0 }
            .first { meta.hasAlphaAux($0) }

        var icc: Data?
        var primarySize: (UInt32, UInt32)?
        for (itemId, propIdx) in meta.associations {
            if itemId != primaryId && itemId != alphaId { continue }
            guard propIdx < meta.properties.count else { continue }
            switch meta.properties[propIdx] {
            case .ispe(let w, let h):
                guard limits.fits(width: w, height: h, bytesPerPixel: 4) else { throw tooLarge() }
                if itemId == primaryId { primarySize = (w, h) }
            case .colrIcc(let start, let end):
                if itemId == primaryId && icc == nil {
                    icc = Data(bytes[start..<end])
                }
            case .alphaAux, .other:
                break
            }
        }

        guard let ilocRange = meta.iloc else { throw invalid("missing iloc box") }
        let (primaryExtents, alphaExtents) = try parseIloc(bytes, start: ilocRange.lowerBound, end: ilocRange.upperBound, primaryId: primaryId, alphaId: alphaId)
        let primary = try resolveExtents(primaryExtents, mdats: mdats, bytes: bytes, maxLen: bytes.count)
        let alpha: [UInt8]? = alphaExtents.isEmpty ? nil : try resolveExtents(alphaExtents, mdats: mdats, bytes: bytes, maxLen: bytes.count)

        try checkAV1Bitstream(primary, isAlpha: false, hasAlpha: alpha != nil, limits: limits)
        if let alpha {
            try checkAV1Bitstream(alpha, isAlpha: true, hasAlpha: false, limits: limits)
        }
        // An ispe property is optional. Without it, charge the full square allowed by the budget.
        let side = max(1, min(limits.effectiveMaxSide, UInt32(Double(limits.effectiveMaxPixels).squareRoot())))
        return (icc, primarySize ?? (side, side))
    }

    private struct BmffBox {
        let kind: UInt32
        let start: Int
        let end: Int
        let fileOffset: UInt64
    }

    private struct BoxIter {
        let bytes: [UInt8]
        var pos: Int
        let limit: Int
        let base: UInt64

        init(bytes: [UInt8], start: Int, end: Int, base: UInt64) {
            self.bytes = bytes
            self.pos = start
            self.limit = end
            self.base = base
        }

        mutating func nextBox(orientationScan: Bool = false) throws -> BmffBox? {
            if pos == limit { return nil }
            guard limit - pos >= 8 else { throw AvifLimits.invalid("truncated box header") }
            let size32 = readBE32Arr(bytes, pos)
            let kind = readBE32Arr(bytes, pos + 4)
            let size64: UInt64
            var hdr: Int
            if size32 == 0 {
                guard orientationScan else { throw AvifLimits.invalid("unknown sized box") }
                size64 = UInt64(limit - pos)
                hdr = 8
            } else if size32 == 1 {
                guard limit - pos >= 16 else { throw AvifLimits.invalid("truncated wide box") }
                let s = readBE64Arr(bytes, pos + 8)
                guard s >= 16 else { throw AvifLimits.invalid("malformed wide box size") }
                size64 = s
                hdr = 16
            } else if size32 < 8 {
                throw AvifLimits.invalid("malformed box size")
            } else {
                size64 = UInt64(size32)
                hdr = 8
            }
            guard size64 <= UInt64(Int.max) else { throw AvifLimits.invalid("box size exceeds input") }
            let size = Int(size64)
            let (end, overflow) = pos.addingReportingOverflow(size)
            guard !overflow && end <= limit else { throw AvifLimits.invalid("box extends past input") }
            if kind == fourCC("uuid") {
                guard !orientationScan || size >= hdr + 16 else { throw AvifLimits.invalid("truncated UUID box") }
                if size >= hdr + 16 { hdr += 16 }
            }
            let fileOffset = base &+ UInt64(pos + hdr)
            let payloadStart = pos + hdr
            pos = end
            return BmffBox(kind: kind, start: payloadStart, end: end, fileOffset: fileOffset)
        }
    }

    private enum Property {
        case ispe(UInt32, UInt32)
        case alphaAux
        case colrIcc(Int, Int)
        case other
    }

    private struct Meta {
        var primaryItemId: UInt32?
        var iloc: Range<Int>?
        var auxlRefs: [(UInt32, UInt32)] = []
        var properties: [Property] = []
        var associations: [(UInt32, Int)] = []

        func hasAlphaAux(_ itemId: UInt32) -> Bool {
            associations.contains { id, propIdx in
                guard id == itemId, propIdx < properties.count else { return false }
                if case .alphaAux = properties[propIdx] { return true }
                return false
            }
        }
    }

    private struct Extent {
        let start: UInt64
        let len: UInt64?
    }

    private struct Mdat {
        let offset: UInt64
        let start: Int
        let end: Int
    }

    private static func splitFullbox(_ bytes: [UInt8], start: Int, end: Int) throws -> (UInt8, UInt32, Int) {
        guard end - start >= 4 else { throw invalid("truncated full box") }
        let flags = (UInt32(bytes[start + 1]) << 16) | (UInt32(bytes[start + 2]) << 8) | UInt32(bytes[start + 3])
        return (bytes[start], flags, start + 4)
    }

    private static func parseMeta(_ bytes: [UInt8], start: Int, end: Int) throws -> Meta {
        let (version, flags, rest) = try splitFullbox(bytes, start: start, end: end)
        guard version == 0 && flags == 0 else { throw invalid("unsupported meta header") }
        var meta = Meta()
        var iter = BoxIter(bytes: bytes, start: rest, end: end, base: 0)
        while let b = try iter.nextBox() {
            if b.kind == fourCC("pitm") {
                guard meta.primaryItemId == nil else { throw invalid("duplicate pitm box") }
                let (v, f, d) = try splitFullbox(bytes, start: b.start, end: b.end)
                guard f == 0 else { throw invalid("unexpected pitm flags") }
                var cur = d
                let id: UInt32
                if v == 0 {
                    id = UInt32(try takeU16(bytes, &cur, end: b.end))
                } else if v == 1 {
                    id = try takeU32(bytes, &cur, end: b.end)
                } else {
                    throw invalid("unsupported pitm version")
                }
                meta.primaryItemId = id
            } else if b.kind == fourCC("iinf") {
                let (v, f, d) = try splitFullbox(bytes, start: b.start, end: b.end)
                guard f == 0 else { throw invalid("unexpected iinf flags") }
                var cur = d
                let count: Int
                if v == 0 {
                    count = Int(try takeU16(bytes, &cur, end: b.end))
                } else if v == 1 {
                    let c = try takeU32(bytes, &cur, end: b.end)
                    guard UInt64(c) <= UInt64(Int.max) else { throw invalid("iinf count overflow") }
                    count = Int(c)
                } else {
                    throw invalid("unsupported iinf version")
                }
                if count > (b.end - cur) / 12 { throw invalid("iinf entry count exceeds box size") }
            } else if b.kind == fourCC("iloc") {
                guard meta.iloc == nil else { throw invalid("duplicate iloc box") }
                meta.iloc = b.start..<b.end
            } else if b.kind == fourCC("iref") {
                try parseIref(bytes, start: b.start, end: b.end, auxlRefs: &meta.auxlRefs)
            } else if b.kind == fourCC("iprp") {
                try parseIprp(bytes, start: b.start, end: b.end, properties: &meta.properties, associations: &meta.associations)
            }
        }
        return meta
    }

    private static func parseIref(_ bytes: [UInt8], start: Int, end: Int, auxlRefs: inout [(UInt32, UInt32)]) throws {
        let (version, flags, rest) = try splitFullbox(bytes, start: start, end: end)
        guard version <= 1 && flags == 0 else { throw invalid("unsupported iref header") }
        var iter = BoxIter(bytes: bytes, start: rest, end: end, base: 0)
        while let b = try iter.nextBox() {
            var cur = b.start
            let from = version == 0 ? UInt32(try takeU16(bytes, &cur, end: b.end)) : try takeU32(bytes, &cur, end: b.end)
            let count = try takeU16(bytes, &cur, end: b.end)
            for _ in 0..<count {
                let to = version == 0 ? UInt32(try takeU16(bytes, &cur, end: b.end)) : try takeU32(bytes, &cur, end: b.end)
                guard from != to else { throw invalid("self-referential iref") }
                if b.kind == fourCC("auxl") {
                    auxlRefs.append((from, to))
                }
            }
        }
    }

    private static func parseIprp(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        properties: inout [Property],
        associations: inout [(UInt32, Int)]
    ) throws {
        var iter = BoxIter(bytes: bytes, start: start, end: end, base: 0)
        while let b = try iter.nextBox() {
            if b.kind == fourCC("ipco") {
                properties.removeAll(keepingCapacity: true)
                var props = BoxIter(bytes: bytes, start: b.start, end: b.end, base: 0)
                while let p = try props.nextBox() {
                    if p.kind == fourCC("ispe") {
                        let (v, f, d) = try splitFullbox(bytes, start: p.start, end: p.end)
                        guard v == 0 && f == 0 else { throw invalid("unsupported ispe header") }
                        var cur = d
                        let w = try takeU32(bytes, &cur, end: p.end)
                        let h = try takeU32(bytes, &cur, end: p.end)
                        properties.append(.ispe(w, h))
                    } else if p.kind == fourCC("auxC") {
                        let (v, f, d) = try splitFullbox(bytes, start: p.start, end: p.end)
                        guard v == 0 && f == 0 else { throw invalid("unsupported auxC header") }
                        var urnEnd = d
                        while urnEnd < p.end && bytes[urnEnd] != 0 { urnEnd += 1 }
                        if bytes[d..<urnEnd].elementsEqual(alphaAuxURN) {
                            properties.append(.alphaAux)
                        } else {
                            properties.append(.other)
                        }
                    } else if p.kind == fourCC("colr") {
                        if p.end - p.start > 4 {
                            let ctype = fourCCAt(bytes, p.start)
                            if ctype == fourCC("prof") || ctype == fourCC("rICC") {
                                properties.append(.colrIcc(p.start + 4, p.end))
                            } else {
                                properties.append(.other)
                            }
                        } else {
                            properties.append(.other)
                        }
                    } else {
                        properties.append(.other)
                    }
                }
            } else if b.kind == fourCC("ipma") {
                var budget = Int.max
                try parseIpma(bytes, box: b, budget: &budget, associations: &associations)
            } else {
                throw invalid("unexpected iprp child")
            }
        }
    }

    /// A rotation followed by an optional mirror. Each transform composes in
    /// association order, which can differ from the property container order.
    internal struct Orientation: Equatable, Sendable {
        private(set) var clockwise = 0
        private(set) var mirrored = false

        mutating func rotate(_ ccw: UInt8) {
            let angle = Int(ccw & 3)
            clockwise = (clockwise + (mirrored ? angle : 4 - angle)) & 3
        }

        mutating func mirror(_ axis: UInt8) {
            if axis & 1 == 0 { clockwise = (clockwise + 2) & 3 }
            mirrored.toggle()
        }

        /// Reuse the eight EXIF permutations once the AVIF transform is resolved.
        var code: UInt8 {
            let codes: [UInt8] = mirrored ? [2, 5, 4, 7] : [1, 6, 3, 8]
            return codes[clockwise]
        }

        func uprightSize(_ size: SIMD2<UInt32>) -> SIMD2<UInt32> {
            clockwise & 1 == 1 ? SIMD2(size.y, size.x) : size
        }
    }

    /// A separate metadata scan leaves decoding admission unchanged. Malformed
    /// orientation alone means an unknown upright size and identity at decode.
    internal static func orientation(_ bytes: [UInt8]) -> Orientation? {
        try? scanOrientation(bytes)
    }

    private static func scanOrientation(_ bytes: [UInt8]) throws -> Orientation {
        enum Transform {
            case rotation(UInt8), mirror(UInt8), other
        }
        var remainingBoxes = 4096
        var remainingAssociations = 4096
        func next(_ iterator: inout BoxIter) throws -> BmffBox? {
            if iterator.pos == iterator.limit { return nil }
            guard remainingBoxes > 0 else { throw invalid("orientation box limit") }
            remainingBoxes -= 1
            return try iterator.nextBox(orientationScan: true)
        }
        // Fixed-depth walk. Unrelated boxes and their descendants are skipped.
        var root = BoxIter(bytes: bytes, start: 0, end: bytes.count, base: 0)
        var metadata: BmffBox?
        while let box = try next(&root) {
            if box.kind == fourCC("meta") {
                guard metadata == nil else { throw invalid("duplicate meta box") }
                metadata = box
            }
        }
        guard let metadata else { throw invalid("missing meta box") }
        let (version, flags, rest) = try splitFullbox(bytes, start: metadata.start, end: metadata.end)
        guard version == 0, flags == 0 else { throw invalid("unsupported meta header") }
        var children = BoxIter(bytes: bytes, start: rest, end: metadata.end, base: 0)
        var primary: UInt32?
        var iprp = false, ipco = false
        var props: [Transform] = []
        var refs: [(UInt32, Int)] = []
        while let box = try next(&children) {
            if box.kind == fourCC("pitm") {
                let (v, flags, start) = try splitFullbox(bytes, start: box.start, end: box.end)
                guard primary == nil, flags == 0, v <= 1 else { throw invalid("invalid pitm") }
                var pos = start
                primary = v == 0 ? UInt32(try takeU16(bytes, &pos, end: box.end))
                                 : try takeU32(bytes, &pos, end: box.end)
            } else if box.kind == fourCC("iprp") {
                guard !iprp else { throw invalid("duplicate iprp") }
                iprp = true
                var properties = BoxIter(bytes: bytes, start: box.start, end: box.end, base: 0)
                while let child = try next(&properties) {
                    if child.kind == fourCC("ipma") {
                        try parseIpma(bytes, box: child, budget: &remainingAssociations, associations: &refs)
                    } else if child.kind == fourCC("ipco") {
                        guard !ipco else { throw invalid("duplicate ipco") }
                        ipco = true
                        var container = BoxIter(bytes: bytes, start: child.start, end: child.end, base: 0)
                        while let p = try next(&container) {
                            guard props.count < 4096 else { throw invalid("orientation property limit") }
                            if p.kind == fourCC("irot") || p.kind == fourCC("imir") {
                                guard p.end - p.start == 1 else { throw invalid("invalid transform size") }
                                let value = bytes[p.start]
                                props.append(p.kind == fourCC("irot") ? .rotation(value) : .mirror(value))
                            } else {
                                props.append(.other)
                            }
                        }
                    } else {
                        throw invalid("unexpected iprp child")
                    }
                }
            }
        }
        guard let primary else { throw invalid("missing pitm") }
        var result = Orientation()
        for (id, index) in refs where id == primary && index < props.count {
            switch props[index] {
            case .rotation(let angle): result.rotate(angle)
            case .mirror(let axis): result.mirror(axis)
            case .other: break
            }
        }
        return result
    }

    private static func parseIpma(
        _ bytes: [UInt8], box: BmffBox, budget: inout Int, associations: inout [(UInt32, Int)]
    ) throws {
        let (v, flags, start) = try splitFullbox(bytes, start: box.start, end: box.end)
        var cur = start
        let count = try takeU32(bytes, &cur, end: box.end)
        let minEntry = v == 0 ? 3 : 5
        guard count <= (box.end - cur) / minEntry, count <= budget, budget == .max || v <= 1 else {
            throw invalid("ipma entry count exceeds box size or scan limit")
        }
        let wide = flags & 1 != 0
        for _ in 0..<count {
            guard budget > 0 else { throw invalid("orientation association limit") }
            let item = v == 0 ? UInt32(try takeU16(bytes, &cur, end: box.end))
                              : try takeU32(bytes, &cur, end: box.end)
            let n = Int(try takeU8(bytes, &cur, end: box.end))
            guard n <= (box.end - cur) / (wide ? 2 : 1), n < budget else { throw invalid("invalid ipma association count") }
            budget -= n + 1
            for _ in 0..<n {
                let index: UInt16 = wide ? try takeU16(bytes, &cur, end: box.end) & 0x7fff
                                         : UInt16(try takeU8(bytes, &cur, end: box.end) & 0x7f)
                if index != 0 { associations.append((item, Int(index) - 1)) }
            }
        }
    }

    private static func fieldSize(_ n: UInt8) throws -> UInt8 {
        switch n {
        case 0, 4, 8: return n
        default: throw invalid("invalid iloc field size")
        }
    }

    private static func parseIloc(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        primaryId: UInt32,
        alphaId: UInt32?
    ) throws -> ([Extent], [Extent]) {
        let (v, f, d) = try splitFullbox(bytes, start: start, end: end)
        guard v <= 2 && f == 0 else { throw invalid("unsupported iloc header") }
        var cur = d
        let b0 = try takeU8(bytes, &cur, end: end)
        let b1 = try takeU8(bytes, &cur, end: end)
        let offsetSize = try fieldSize(b0 >> 4)
        let lengthSize = try fieldSize(b0 & 0x0f)
        let baseOffsetSize = try fieldSize(b1 >> 4)
        let indexSize = v == 0 ? UInt8(0) : try fieldSize(b1 & 0x0f)
        let itemCount = v < 2 ? UInt32(try takeU16(bytes, &cur, end: end)) : try takeU32(bytes, &cur, end: end)
        let minItem = v == 0 ? 6 : (v == 1 ? 8 : 10)
        guard UInt64(itemCount) <= UInt64((end - cur) / minItem) else {
            throw invalid("iloc item count exceeds box size")
        }

        var primary: [Extent] = []
        var alpha: [Extent] = []
        for _ in 0..<itemCount {
            let itemId = v < 2 ? UInt32(try takeU16(bytes, &cur, end: end)) : try takeU32(bytes, &cur, end: end)
            let method = v == 0 ? UInt16(0) : (try takeU16(bytes, &cur, end: end) & 0x0f)
            let dataRef = try takeU16(bytes, &cur, end: end)
            guard dataRef == 0 else { throw invalid("external iloc references are not supported") }
            let baseOffset = try takeVarU64(bytes, &cur, end: end, width: baseOffsetSize)
            let extentCount = try takeU16(bytes, &cur, end: end)
            guard extentCount > 0 else { throw invalid("iloc item has zero extents") }
            let isPrimary = itemId == primaryId
            let isAlpha = alphaId == itemId
            if (isPrimary || isAlpha) && method != 0 {
                throw invalid("unsupported iloc construction method")
            }
            let extentBytes = Int(indexSize) + Int(offsetSize) + Int(lengthSize)
            if extentBytes == 0 && extentCount > 1 {
                throw tooLarge()
            }
            if extentBytes > 0 && Int(extentCount) > (end - cur) / extentBytes {
                throw invalid("iloc extent count exceeds box size")
            }
            for _ in 0..<extentCount {
                _ = try takeVarU64(bytes, &cur, end: end, width: indexSize)
                let offset = try takeVarU64(bytes, &cur, end: end, width: offsetSize)
                let length = try takeVarU64(bytes, &cur, end: end, width: lengthSize)
                let (extStart, ov1) = baseOffset.addingReportingOverflow(offset)
                guard !ov1 else { throw invalid("iloc offset overflow") }
                if length != 0 {
                    let (_, ov2) = extStart.addingReportingOverflow(length)
                    guard !ov2 else { throw invalid("iloc end overflow") }
                }
                if isPrimary {
                    primary.append(Extent(start: extStart, len: length != 0 ? length : nil))
                } else if isAlpha {
                    alpha.append(Extent(start: extStart, len: length != 0 ? length : nil))
                }
            }
        }
        guard cur == end else { throw invalid("trailing bytes in iloc") }
        return (primary, alpha)
    }

    private static func resolveExtents(_ extents: [Extent], mdats: [Mdat], bytes: [UInt8], maxLen: Int) throws -> [UInt8] {
        guard !extents.isEmpty else { throw invalid("item has no iloc extents") }
        func sliceRange(_ ext: Extent) throws -> Range<Int> {
            for m in mdats {
                guard ext.start >= m.offset else { continue }
                let rel64 = ext.start - m.offset
                guard rel64 <= UInt64(Int.max) else { continue }
                let rel = Int(rel64)
                let mlen = m.end - m.start
                if rel >= mlen { continue }
                if let l = ext.len {
                    guard l <= UInt64(Int.max) else { throw invalid("extent exceeds mdat") }
                    let len = Int(l)
                    let (endRel, ov) = rel.addingReportingOverflow(len)
                    guard !ov && endRel <= mlen else { throw invalid("extent crosses mdat boundary") }
                    return (m.start + rel)..<(m.start + endRel)
                } else {
                    return (m.start + rel)..<m.end
                }
            }
            throw invalid("iloc extent is not in mdat")
        }
        if extents.count == 1 {
            let r = try sliceRange(extents[0])
            return Array(bytes[r])
        }
        var out: [UInt8] = []
        for ext in extents {
            let r = try sliceRange(ext)
            if r.count > maxLen - out.count { throw tooLarge() }
            out.append(contentsOf: bytes[r])
        }
        return out
    }

    private enum AdaptiveBool { case off, on, adaptive }

    private struct SeqHdr {
        let reduced: Bool
        let decoderModelInfoPresent: Bool
        let equalPictureInterval: Bool
        let bufferRemovalDelayLength: UInt8
        let framePresentationDelayLength: UInt8
        let operatingPoints: [(UInt16, Bool)]
        let widthBits: UInt8
        let heightBits: UInt8
        let maxWidth: UInt32
        let maxHeight: UInt32
        let frameIdNumbersPresent: Bool
        let deltaFrameIdBits: UInt8
        let frameIdBits: UInt8
        let orderHint: Bool
        let orderHintBits: UInt8
        let screenContentTools: AdaptiveBool
        let forceIntegerMv: AdaptiveBool
        let highBitDepth: Bool
        let monochrome: Bool
    }

    private static func checkAV1Bitstream(_ data: [UInt8], isAlpha: Bool, hasAlpha: Bool, limits: ImageLimits) throws {
        var pos = 0
        var seq: (SeqHdr, UInt64)?
        while pos < data.count {
            let b0 = try takeU8(data, &pos, end: data.count)
            guard (b0 & 0x80) == 0 else { throw invalid("invalid AV1 OBU forbidden bit") }
            let obuType = (b0 >> 3) & 0x0f
            let hasExtension = (b0 & 0x04) != 0
            let hasSize = (b0 & 0x02) != 0
            let temporalId: UInt8
            let spatialId: UInt8
            if hasExtension {
                let ext = try takeU8(data, &pos, end: data.count)
                temporalId = (ext >> 5) & 0x07
                spatialId = (ext >> 3) & 0x03
            } else {
                temporalId = 0
                spatialId = 0
            }
            let obuSize = hasSize ? try readLEB128(data, &pos) : (data.count - pos)
            guard obuSize <= data.count - pos else { throw invalid("truncated AV1 OBU") }
            let payloadStart = pos
            let payloadEnd = pos + obuSize
            pos = payloadEnd

            if obuType == 1 {
                let hdr = try parseSeqHdr(data, start: payloadStart, end: payloadEnd)
                let sampleBytes: UInt64 = hdr.highBitDepth ? 2 : 1
                // Budget the planes `rav1d` actually allocates: an alpha item is mono by spec but
                // may declare 4:2:0/4:2:2/4:4:4 (3 channels × 2 bytes = 6 B/px at high bit depth),
                // and the primary carries one more plane when an alpha item exists (`5a228fe80`).
                let planeChannels: UInt64 = hdr.monochrome ? 1 : 3
                let bpp: UInt64
                if isAlpha {
                    bpp = planeChannels * sampleBytes
                } else {
                    bpp = max((planeChannels + (hasAlpha ? 1 : 0)) * sampleBytes, 4)
                }
                guard limits.fits(width: hdr.maxWidth, height: hdr.maxHeight, bytesPerPixel: bpp) else {
                    throw tooLarge()
                }
                seq = (hdr, bpp)
            } else if obuType == 3 || obuType == 6 || obuType == 7 {
                guard let (hdr, bpp) = seq else { throw invalid("AV1 frame before sequence header") }
                try checkFrameHdr(data, start: payloadStart, end: payloadEnd, seq: hdr, temporalId: temporalId, spatialId: spatialId, bpp: bpp, limits: limits)
            }
        }
        if seq == nil { throw invalid("missing AV1 sequence header") }
    }

    private struct Bits {
        let bytes: [UInt8]
        let base: Int
        let end: Int
        var bitPos: Int = 0

        mutating func readBit() throws -> Bool {
            let byteIdx = base + (bitPos / 8)
            guard byteIdx < end else { throw AvifLimits.invalid("truncated AV1 header") }
            let bit = ((bytes[byteIdx] >> (7 - (bitPos % 8))) & 1) != 0
            bitPos += 1
            return bit
        }

        mutating func readU32(_ n: UInt8) throws -> UInt32 {
            var v: UInt32 = 0
            for _ in 0..<n {
                v = (v << 1) | (try readBit() ? 1 : 0)
            }
            return v
        }

        mutating func skip(_ n: Int) throws {
            let (next, ov) = bitPos.addingReportingOverflow(n)
            guard !ov, next >= 0, UInt64(next) <= UInt64(end - base) * 8 else {
                throw AvifLimits.invalid("truncated AV1 header")
            }
            bitPos = next
        }

        mutating func readUVLC() throws -> UInt32 {
            var zeros: UInt8 = 0
            while !(try readBit()) {
                zeros += 1
                if zeros >= 32 { throw AvifLimits.invalid("invalid AV1 uvlc") }
            }
            let val = try readU32(zeros)
            return val + ((UInt32(1) << zeros) - 1)
        }
    }

    private static func parseSeqHdr(_ bytes: [UInt8], start: Int, end: Int) throws -> SeqHdr {
        var b = Bits(bytes: bytes, base: start, end: end)
        let profile = UInt8(try b.readU32(3))
        guard profile <= 2 else { throw invalid("invalid AV1 profile") }
        let stillPicture = try b.readBit()
        let reduced = try b.readBit()
        if reduced && !stillPicture { throw invalid("invalid AV1 reduced still header") }

        var decoderModelInfoPresent = false
        var equalPictureInterval = false
        var bufferRemovalDelayLength: UInt8 = 0
        var framePresentationDelayLength: UInt8 = 0
        var operatingPoints: [(UInt16, Bool)] = []
        if reduced {
            try b.skip(5)
        } else {
            var bufferDelayLength: UInt8 = 0
            if try b.readBit() {
                try b.skip(64)
                equalPictureInterval = try b.readBit()
                if equalPictureInterval { _ = try b.readUVLC() }
                decoderModelInfoPresent = try b.readBit()
                if decoderModelInfoPresent {
                    bufferDelayLength = UInt8(try b.readU32(5)) + 1
                    try b.skip(32)
                    bufferRemovalDelayLength = UInt8(try b.readU32(5)) + 1
                    framePresentationDelayLength = UInt8(try b.readU32(5)) + 1
                }
            }
            let displayModelInfoPresent = try b.readBit()
            let opCount = Int(try b.readU32(5)) + 1
            operatingPoints.reserveCapacity(opCount)
            for _ in 0..<opCount {
                let idc = UInt16(try b.readU32(12))
                let level = UInt8(try b.readU32(5))
                if level > 7 { try b.skip(1) }
                let opDecoderModel = decoderModelInfoPresent ? try b.readBit() : false
                if opDecoderModel {
                    try b.skip(Int(bufferDelayLength) * 2 + 1)
                }
                if try displayModelInfoPresent && b.readBit() { try b.skip(4) }
                operatingPoints.append((idc, opDecoderModel))
            }
        }

        let widthBits = UInt8(try b.readU32(4)) + 1
        let heightBits = UInt8(try b.readU32(4)) + 1
        let maxWidth = try b.readU32(widthBits) + 1
        let maxHeight = try b.readU32(heightBits) + 1

        let frameIdNumbersPresent: Bool
        let deltaFrameIdBits: UInt8
        let frameIdBits: UInt8
        if try !reduced && b.readBit() {
            deltaFrameIdBits = UInt8(try b.readU32(4)) + 2
            frameIdBits = UInt8(try b.readU32(3)) + deltaFrameIdBits + 1
            frameIdNumbersPresent = true
        } else {
            frameIdNumbersPresent = false
            deltaFrameIdBits = 0
            frameIdBits = 0
        }
        try b.skip(3)
        let orderHint: Bool
        let orderHintBits: UInt8
        let screenContentTools: AdaptiveBool
        let forceIntegerMv: AdaptiveBool
        if reduced {
            orderHint = false
            orderHintBits = 0
            screenContentTools = .adaptive
            forceIntegerMv = .adaptive
        } else {
            try b.skip(4)
            orderHint = try b.readBit()
            if orderHint { try b.skip(2) }
            if try b.readBit() {
                screenContentTools = .adaptive
            } else if try b.readBit() {
                screenContentTools = .on
            } else {
                screenContentTools = .off
            }
            if screenContentTools != .off {
                if try b.readBit() {
                    forceIntegerMv = .adaptive
                } else if try b.readBit() {
                    forceIntegerMv = .on
                } else {
                    forceIntegerMv = .off
                }
            } else {
                forceIntegerMv = .adaptive
            }
            orderHintBits = orderHint ? (UInt8(try b.readU32(3)) + 1) : 0
        }
        try b.skip(3)
        var hbd: UInt8 = (try b.readBit()) ? 1 : 0
        if profile == 2 && hbd != 0 {
            hbd += (try b.readBit()) ? 1 : 0
        }
        let monochrome = profile != 1 ? try b.readBit() : false

        return SeqHdr(
            reduced: reduced,
            decoderModelInfoPresent: decoderModelInfoPresent,
            equalPictureInterval: equalPictureInterval,
            bufferRemovalDelayLength: bufferRemovalDelayLength,
            framePresentationDelayLength: framePresentationDelayLength,
            operatingPoints: operatingPoints,
            widthBits: widthBits,
            heightBits: heightBits,
            maxWidth: maxWidth,
            maxHeight: maxHeight,
            frameIdNumbersPresent: frameIdNumbersPresent,
            deltaFrameIdBits: deltaFrameIdBits,
            frameIdBits: frameIdBits,
            orderHint: orderHint,
            orderHintBits: orderHintBits,
            screenContentTools: screenContentTools,
            forceIntegerMv: forceIntegerMv,
            highBitDepth: hbd != 0,
            monochrome: monochrome
        )
    }

    private static func checkFrameHdr(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        seq: SeqHdr,
        temporalId: UInt8,
        spatialId: UInt8,
        bpp: UInt64,
        limits: ImageLimits
    ) throws {
        if seq.reduced { return }
        var b = Bits(bytes: bytes, base: start, end: end)
        if try b.readBit() { return }
        let frameType = UInt8(try b.readU32(2))
        let showFrame = try b.readBit()
        if showFrame {
            if seq.decoderModelInfoPresent && !seq.equalPictureInterval {
                try b.skip(Int(seq.framePresentationDelayLength))
            }
        } else {
            try b.skip(1)
        }
        let errorResilient = try (frameType == 0 && showFrame) || frameType == 3 || b.readBit()
        try b.skip(1)
        let allowScreenContent: Bool
        switch seq.screenContentTools {
        case .adaptive: allowScreenContent = try b.readBit()
        case .on: allowScreenContent = true
        case .off: allowScreenContent = false
        }
        if allowScreenContent && seq.forceIntegerMv == .adaptive { try b.skip(1) }
        if seq.frameIdNumbersPresent { try b.skip(Int(seq.frameIdBits)) }
        let frameSizeOverride = frameType == 3 ? true : try b.readBit()
        if !frameSizeOverride { return }

        if seq.orderHint { try b.skip(Int(seq.orderHintBits)) }
        let isInterOrSwitch = frameType == 1 || frameType == 3
        if !errorResilient && isInterOrSwitch { try b.skip(3) }
        if try seq.decoderModelInfoPresent && b.readBit() {
            for (idc, paramPresent) in seq.operatingPoints {
                if paramPresent && (idc == 0 || (((idc >> temporalId) & 1) != 0 && ((idc >> (spatialId + 8)) & 1) != 0)) {
                    try b.skip(Int(seq.bufferRemovalDelayLength))
                }
            }
        }
        if !isInterOrSwitch {
            let refresh = (frameType == 0 && showFrame) ? UInt8(0xff) : UInt8(try b.readU32(8))
            if refresh != 0xff && errorResilient && seq.orderHint {
                try b.skip(8 * Int(seq.orderHintBits))
            }
        } else {
            if frameType != 3 { try b.skip(8) }
            if errorResilient && seq.orderHint { try b.skip(8 * Int(seq.orderHintBits)) }
            let shortSignaling = try seq.orderHint && b.readBit()
            if shortSignaling { try b.skip(6) }
            for _ in 0..<7 {
                if !shortSignaling { try b.skip(3) }
                if seq.frameIdNumbersPresent { try b.skip(Int(seq.deltaFrameIdBits)) }
            }
            if !errorResilient {
                for _ in 0..<7 {
                    if try b.readBit() { return }
                }
            }
        }
        let w = try b.readU32(seq.widthBits) + 1
        let h = try b.readU32(seq.heightBits) + 1
        guard limits.fits(width: w, height: h, bytesPerPixel: bpp) else { throw tooLarge() }
    }

    private static func readLEB128(_ bytes: [UInt8], _ pos: inout Int) throws -> Int {
        var val: UInt64 = 0
        for i in 0..<8 {
            let b = try takeU8(bytes, &pos, end: bytes.count)
            val |= UInt64(b & 0x7f) << UInt64(7 * i)
            if (b & 0x80) == 0 {
                guard val <= UInt64(UInt32.max), val <= UInt64(Int.max) else { throw invalid("AV1 OBU size overflow") }
                return Int(val)
            }
        }
        throw invalid("unterminated AV1 LEB128")
    }

    private static func takeU8(_ bytes: [UInt8], _ pos: inout Int, end: Int) throws -> UInt8 {
        guard pos < end else { throw invalid("unexpected EOF") }
        let v = bytes[pos]; pos += 1; return v
    }

    private static func takeU16(_ bytes: [UInt8], _ pos: inout Int, end: Int) throws -> UInt16 {
        guard pos + 2 <= end else { throw invalid("unexpected EOF") }
        let v = (UInt16(bytes[pos]) << 8) | UInt16(bytes[pos + 1]); pos += 2; return v
    }

    private static func takeU32(_ bytes: [UInt8], _ pos: inout Int, end: Int) throws -> UInt32 {
        guard pos + 4 <= end else { throw invalid("unexpected EOF") }
        let v = readBE32Arr(bytes, pos); pos += 4; return v
    }

    private static func takeVarU64(_ bytes: [UInt8], _ pos: inout Int, end: Int, width: UInt8) throws -> UInt64 {
        switch width {
        case 0: return 0
        case 4: return UInt64(try takeU32(bytes, &pos, end: end))
        case 8:
            guard pos + 8 <= end else { throw invalid("unexpected EOF") }
            let v = readBE64Arr(bytes, pos); pos += 8; return v
        default: throw invalid("invalid iloc field size")
        }
    }
}

/// Pre-decode image header validation matching Chrome's accepted raster formats (`crates/rune-image/src/header.rs`).
public enum ImageHeaderValidator: Sendable {
    public static let jxlContainerSig: [UInt8] = [
        0x00, 0x00, 0x00, 0x0c, 0x4a, 0x58, 0x4c, 0x20, 0x0d, 0x0a, 0x87, 0x0a,
    ]
    public static let maxAvisScanBytes: Int = 256 * 1024
    public static let maxAvisFrames: UInt32 = 3_600
    public static let maxAvisDurationSeconds: UInt64 = 300

    public static func check(_ data: Data, limits: ImageLimits = .new()) throws {
        try check(Array(data), limits: limits)
    }

    public static func check(_ bytes: [UInt8], limits: ImageLimits = .new()) throws {
        if bytes.starts(with: OpenEXR.signature) {
            throw ImageLoadError("unsupported image format (web accepts only formats Chrome decodes)")
        }
        _ = try probeDimensions(bytes, limits: limits)
    }

    private typealias Dimensions = (UInt32, UInt32)

    /// Return the largest validated declared image, including nested frames and icon entries.
    internal static func probeDimensions(_ bytes: [UInt8], limits: ImageLimits) throws -> (UInt32, UInt32) {
        try probeWithLimits(bytes, limits: limits).dimensions
    }

    /// The validated header chooses both the family and the encoded dimensions.
    internal static func probeWithLimits(_ bytes: [UInt8], limits: ImageLimits) throws
        -> (format: RasterFormat, dimensions: (UInt32, UInt32)) {
        if bytes.starts(with: OpenEXR.signature) {
            return (.exr, try OpenEXR.header(bytes, limits: limits).dimensions)
        }
        if bytes.starts(with: KTX2Codec.signature) {
            do { return (.ktx2, try KTX2Codec.probe(bytes, limits: limits)) }
            catch { throw ImageLoadError(String(describing: error)) }
        }
        if bytes.starts(with: [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
            return (.png, try checkPNG(bytes, limits: limits))
        } else if bytes.starts(with: [0xff, 0xd8]) {
            return (.jpeg, try checkJPEG(bytes, limits: limits))
        } else if bytes.starts(with: [0x47, 0x49, 0x46, 0x38, 0x37, 0x61]) || bytes.starts(with: [0x47, 0x49, 0x46, 0x38, 0x39, 0x61]) {
            return (.gif, try checkGIF(bytes, limits: limits))
        } else if bytes.count >= 12 && bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46
                    && bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50 {
            return (.webp, try checkWebP(bytes, limits: limits))
        } else if bytes.starts(with: [0x42, 0x4d]) {
            return (.bmp, try checkBMP(bytes, limits: limits))
        } else if isICO(bytes) {
            return (.ico, try checkICO(bytes, limits: limits))
        } else if let kind = avifKind(bytes) {
            switch kind {
            case .still:
                return (.avif, try AvifLimits.inspectWithDimensions(bytes, limits: limits).dimensions)
            case .sequence:
                return (.avif, try checkAvis(bytes, limits: limits))
            }
        } else if bytes.starts(with: [0xff, 0x0a]) {
            return (.jxl, try checkJXLCodestream(bytes, limits: limits))
        } else if bytes.starts(with: jxlContainerSig) {
            return (.jxl, try checkJXLContainer(bytes, limits: limits))
        } else {
            throw ImageLoadError("unsupported image format (web accepts only formats Chrome decodes)")
        }
    }

    private static func largest(_ a: Dimensions, _ b: Dimensions) -> Dimensions {
        UInt64(b.0) * UInt64(b.1) > UInt64(a.0) * UInt64(a.1) ? b : a
    }

    private static func checkDimensions(_ w: UInt32, _ h: UInt32, limits: ImageLimits) throws -> Dimensions {
        if w == 0 || h == 0 {
            throw ImageLoadError("\(w)×\(h) has zero dimension")
        }
        if w > limits.effectiveMaxSide || h > limits.effectiveMaxSide {
            throw ImageLoadError("\(w)×\(h) is over \(limits.effectiveMaxSide) pixels a side")
        }
        if !limits.fits(width: w, height: h, bytesPerPixel: 4) {
            throw ImageLoadError("\(w)×\(h) exceeds maximum decoded size")
        }
        return (w, h)
    }

    private static func checkPNG(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        guard bytes.count >= 24 else { throw ImageLoadError("invalid PNG header") }
        let ihdrLen = readBE32Arr(bytes, 8)
        guard ihdrLen == 13 && fourCCAt(bytes, 12) == fourCC("IHDR") else {
            throw ImageLoadError("invalid PNG header")
        }
        let w = readBE32Arr(bytes, 16)
        let h = readBE32Arr(bytes, 20)
        return try checkDimensions(w, h, limits: limits)
    }

    private static func checkJPEG(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid JPEG header")
        var i = 2
        while i < bytes.count {
            guard bytes[i] == 0xff else { throw invalid }
            while i < bytes.count && bytes[i] == 0xff { i += 1 }
            guard i < bytes.count else { throw invalid }
            let marker = bytes[i]
            i += 1
            switch marker {
            case 0x01, 0xd0...0xd8:
                continue
            case 0x00, 0xd9, 0xda:
                throw invalid
            case 0xc0...0xc3, 0xc5...0xc7, 0xc9...0xcb, 0xcd...0xcf:
                guard i + 7 <= bytes.count else { throw invalid }
                let len = Int((UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1]))
                guard len >= 8 else { throw invalid }
                let h = UInt32((UInt16(bytes[i + 3]) << 8) | UInt16(bytes[i + 4]))
                let w = UInt32((UInt16(bytes[i + 5]) << 8) | UInt16(bytes[i + 6]))
                return try checkDimensions(w, h, limits: limits)
            default:
                guard i + 2 <= bytes.count else { throw invalid }
                let len = Int((UInt16(bytes[i]) << 8) | UInt16(bytes[i + 1]))
                guard len >= 2 && i + len <= bytes.count else { throw invalid }
                i += len
            }
        }
        throw invalid
    }

    private static func checkGIF(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid GIF header")
        guard bytes.count >= 10 else { throw invalid }
        let w = UInt32(UInt16(bytes[6]) | (UInt16(bytes[7]) << 8))
        let h = UInt32(UInt16(bytes[8]) | (UInt16(bytes[9]) << 8))
        let dimensions = try checkDimensions(w, h, limits: limits)
        guard bytes.count >= 13 else { return dimensions }
        let packed = bytes[10]
        var i = 13
        if (packed & 0x80) != 0 {
            let gct = 3 << (Int(packed & 0x07) + 1)
            guard i + gct <= bytes.count else { return dimensions }
            i += gct
        }
        while i < bytes.count {
            let tag = bytes[i]
            if tag == 0x21 {
                i += 2
                guard i <= bytes.count else { return dimensions }
                while i < bytes.count {
                    let n = Int(bytes[i])
                    i += 1
                    if n == 0 { break }
                    if i + n > bytes.count { return dimensions }
                    i += n
                }
            } else if tag == 0x2c {
                guard i + 10 <= bytes.count else { throw invalid }
                let fw = UInt32(UInt16(bytes[i + 5]) | (UInt16(bytes[i + 6]) << 8))
                let fh = UInt32(UInt16(bytes[i + 7]) | (UInt16(bytes[i + 8]) << 8))
                return largest(dimensions, try checkDimensions(fw, fh, limits: limits))
            } else {
                break
            }
        }
        return dimensions
    }

    internal static func readRiffChunk(_ bytes: [UInt8], start: Int, end: Int) -> (fourcc: UInt32, payloadStart: Int, payloadEnd: Int, next: Int)? {
        guard start >= 0, end <= bytes.count, end - start >= 8 else { return nil }
        let cc = fourCCAt(bytes, start)
        let size = Int(clamping: readLE32Arr(bytes, start + 4))
        let payloadStart = start + 8
        let avail = end - payloadStart
        let payloadEnd = payloadStart + min(size, avail)
        let next = min(end, payloadStart.addingReportingOverflow(size).partialValue.addingReportingOverflow(size & 1).partialValue)
        return (cc, payloadStart, payloadEnd, max(payloadEnd, next))
    }

    private static func checkWebP(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid WebP header")
        guard let first = readRiffChunk(bytes, start: 12, end: bytes.count) else { throw invalid }
        if first.fourcc == fourCC("VP8 ") {
            return try checkVP8(bytes, start: first.payloadStart, end: first.payloadEnd, limits: limits)
        } else if first.fourcc == fourCC("VP8L") {
            return try checkVP8L(bytes, start: first.payloadStart, end: first.payloadEnd, limits: limits)
        } else if first.fourcc == fourCC("VP8X") {
            var dimensions = try checkVP8X(bytes, start: first.payloadStart, end: first.payloadEnd, limits: limits)
            var pos = first.next
            while let chunk = readRiffChunk(bytes, start: pos, end: bytes.count) {
                if chunk.fourcc == fourCC("VP8 ") {
                    dimensions = largest(dimensions, try checkVP8(bytes, start: chunk.payloadStart, end: chunk.payloadEnd, limits: limits))
                } else if chunk.fourcc == fourCC("VP8L") {
                    dimensions = largest(dimensions, try checkVP8L(bytes, start: chunk.payloadStart, end: chunk.payloadEnd, limits: limits))
                } else if chunk.fourcc == fourCC("ANMF") {
                    dimensions = largest(dimensions, try checkWebPANMF(bytes, start: chunk.payloadStart, end: chunk.payloadEnd, limits: limits))
                }
                if chunk.next <= pos { break }
                pos = chunk.next
            }
            return dimensions
        } else {
            throw invalid
        }
    }

    private static func checkVP8(_ bytes: [UInt8], start: Int, end: Int, limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid WebP VP8 header")
        guard end - start >= 10, (bytes[start] & 1) == 0,
              bytes[start + 3] == 0x9d, bytes[start + 4] == 0x01, bytes[start + 5] == 0x2a else {
            throw invalid
        }
        let w = UInt32((UInt16(bytes[start + 6]) | (UInt16(bytes[start + 7]) << 8)) & 0x3fff)
        let h = UInt32((UInt16(bytes[start + 8]) | (UInt16(bytes[start + 9]) << 8)) & 0x3fff)
        return try checkDimensions(w, h, limits: limits)
    }

    private static func checkVP8L(_ bytes: [UInt8], start: Int, end: Int, limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid WebP VP8L header")
        guard end - start >= 5, bytes[start] == 0x2f else { throw invalid }
        let bits = readLE32Arr(bytes, start + 1)
        let w = (bits & 0x3fff) + 1
        let h = ((bits >> 14) & 0x3fff) + 1
        return try checkDimensions(w, h, limits: limits)
    }

    private static func checkVP8X(_ bytes: [UInt8], start: Int, end: Int, limits: ImageLimits) throws -> Dimensions {
        guard end - start >= 10 else { throw ImageLoadError("invalid WebP VP8X header") }
        let w = 1 + u24LE(bytes, start + 4)
        let h = 1 + u24LE(bytes, start + 7)
        return try checkDimensions(w, h, limits: limits)
    }

    private static func checkWebPANMF(_ bytes: [UInt8], start: Int, end: Int, limits: ImageLimits) throws -> Dimensions {
        guard end - start >= 16 else { throw ImageLoadError("invalid WebP ANMF chunk") }
        let w = 1 + u24LE(bytes, start + 6)
        let h = 1 + u24LE(bytes, start + 9)
        var dimensions = try checkDimensions(w, h, limits: limits)
        var pos = start + 16
        while let chunk = readRiffChunk(bytes, start: pos, end: end) {
            if chunk.fourcc == fourCC("VP8 ") {
                dimensions = largest(dimensions, try checkVP8(bytes, start: chunk.payloadStart, end: chunk.payloadEnd, limits: limits))
            } else if chunk.fourcc == fourCC("VP8L") {
                dimensions = largest(dimensions, try checkVP8L(bytes, start: chunk.payloadStart, end: chunk.payloadEnd, limits: limits))
            }
            if chunk.next <= pos { break }
            pos = chunk.next
        }
        return dimensions
    }

    private static func u24LE(_ bytes: [UInt8], _ i: Int) -> UInt32 {
        UInt32(bytes[i]) | (UInt32(bytes[i + 1]) << 8) | (UInt32(bytes[i + 2]) << 16)
    }

    private static func checkBMP(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        guard bytes.count >= 14 else { throw ImageLoadError("invalid BMP header") }
        return try checkBMPDIB(bytes, start: 14, end: bytes.count, icoHalvedHeight: false, limits: limits)
    }

    private static func checkBMPDIB(_ bytes: [UInt8], start: Int, end: Int, icoHalvedHeight: Bool, limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid BMP header")
        guard end - start >= 4 else { throw invalid }
        let size = readLE32Arr(bytes, start)
        let w: UInt32
        var h: UInt32
        if size == 12 {
            guard end - start >= 8 else { throw invalid }
            w = UInt32(UInt16(bytes[start + 4]) | (UInt16(bytes[start + 5]) << 8))
            h = UInt32(UInt16(bytes[start + 6]) | (UInt16(bytes[start + 7]) << 8))
        } else if size >= 16 {
            guard end - start >= 12 else { throw invalid }
            let wi = Int32(bitPattern: readLE32Arr(bytes, start + 4))
            guard wi > 0 else { throw invalid }
            let hi = Int32(bitPattern: readLE32Arr(bytes, start + 8))
            w = UInt32(wi)
            h = hi.magnitude
        } else {
            throw invalid
        }
        if icoHalvedHeight { h /= 2 }
        return try checkDimensions(w, h, limits: limits)
    }

    internal static func isICO(_ bytes: [UInt8]) -> Bool {
        bytes.count >= 6 && bytes[0] == 0 && bytes[1] == 0 && (bytes[2] == 1 || bytes[2] == 2) && bytes[3] == 0
    }

    private static func checkICO(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid ICO header")
        let count = Int(UInt16(bytes[4]) | (UInt16(bytes[5]) << 8))
        guard count > 0 else { throw invalid }
        let (dirBytes, ov1) = count.multipliedReportingOverflow(by: 16)
        let (dirEnd, ov2) = dirBytes.addingReportingOverflow(6)
        guard !ov1 && !ov2 && dirEnd <= bytes.count else { throw invalid }
        var dimensions: Dimensions = (1, 1)
        for idx in 0..<count {
            let entry = 6 + idx * 16
            guard let size = Int(exactly: readLE32Arr(bytes, entry + 8)),
                  let offset = Int(exactly: readLE32Arr(bytes, entry + 12)) else { throw invalid }
            guard size > 0 else { throw invalid }
            let (end, ov) = offset.addingReportingOverflow(size)
            guard !ov && end <= bytes.count else { throw invalid }
            if end - offset >= 8 && bytes[offset..<(offset + 8)].elementsEqual([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]) {
                dimensions = largest(dimensions, try checkPNG(Array(bytes[offset..<end].prefix(24)), limits: limits))
            } else {
                dimensions = largest(dimensions, try checkBMPDIB(bytes, start: offset, end: end, icoHalvedHeight: true, limits: limits))
            }
        }
        return dimensions
    }

    private enum AvifKind { case still, sequence }

    private static func avifKind(_ bytes: [UInt8]) -> AvifKind? {
        switch AvifLimits.ftypBrand(bytes) {
        case .still: return .still
        case .sequence: return .sequence
        case nil: return nil
        }
    }

    private static func readBmffBox(_ bytes: [UInt8], pos: Int, end limit: Int, invalid: ImageLoadError) throws -> (kind: UInt32, start: Int, end: Int, next: Int)? {
        if pos >= limit { return nil }
        guard pos + 8 <= limit else { throw invalid }
        let size32 = readBE32Arr(bytes, pos)
        let kind = fourCCAt(bytes, pos + 4)
        let payloadStart: Int
        let end: Int
        if size32 == 0 {
            payloadStart = pos + 8
            end = limit
        } else if size32 == 1 {
            guard pos + 16 <= limit else { throw invalid }
            let size64 = readBE64Arr(bytes, pos + 8)
            guard size64 >= 16, size64 <= UInt64(Int.max) else { throw invalid }
            let (e, ov) = pos.addingReportingOverflow(Int(size64))
            guard !ov && e <= limit else { throw invalid }
            payloadStart = pos + 16
            end = e
        } else if size32 < 8 {
            throw invalid
        } else {
            guard let size = Int(exactly: size32) else { throw invalid }
            let (e, ov) = pos.addingReportingOverflow(size)
            guard !ov && e <= limit else { throw invalid }
            payloadStart = pos + 8
            end = e
        }
        return (kind, payloadStart, end, end)
    }

    private static func checkAvis(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid AVIF sequence header")
        var dimensions: Dimensions = (1, 1)
        var pos = 0
        var sawFtyp = false
        var sawMeta = false
        var sawMoov = false
        var validAv01Tracks = 0

        while pos < bytes.count && pos < maxAvisScanBytes {
            guard let box = try readBmffBox(bytes, pos: pos, end: bytes.count, invalid: invalid) else { break }
            pos = box.next
            if !sawFtyp {
                guard box.kind == fourCC("ftyp") && box.next <= maxAvisScanBytes else { throw invalid }
                sawFtyp = true
                continue
            }
            if box.kind == fourCC("meta") {
                if sawMeta { throw invalid }
                if box.next > maxAvisScanBytes {
                    throw ImageLoadError("AVIF sequence metadata exceeds header scan limit")
                }
                sawMeta = true
                dimensions = largest(dimensions, try checkAvisMeta(bytes, start: box.start, end: box.end, limits: limits))
            } else if box.kind == fourCC("moov") {
                if sawMoov { throw invalid }
                if box.next > maxAvisScanBytes {
                    throw ImageLoadError("AVIF sequence metadata exceeds header scan limit")
                }
                sawMoov = true
                let (tracks, movie) = try checkAvisMoov(bytes, start: box.start, end: box.end, limits: limits)
                validAv01Tracks = tracks
                dimensions = largest(dimensions, movie)
            }
        }
        guard sawMoov && validAv01Tracks > 0 else {
            throw ImageLoadError("AVIF sequence metadata missing or beyond header scan limit")
        }
        return dimensions
    }

    private static func checkAvisMeta(_ bytes: [UInt8], start: Int, end: Int, limits: ImageLimits) throws -> Dimensions {
        var dimensions: Dimensions = (1, 1)
        let invalid = ImageLoadError("invalid AVIF sequence meta box")
        guard end - start >= 4, bytes[start] == 0, bytes[start + 1] == 0, bytes[start + 2] == 0, bytes[start + 3] == 0 else {
            throw invalid
        }
        var pos = start + 4
        while let box = try readBmffBox(bytes, pos: pos, end: end, invalid: invalid) {
            pos = box.next
            if box.kind == fourCC("iprp") {
                var p = box.start
                while let c = try readBmffBox(bytes, pos: p, end: box.end, invalid: invalid) {
                    p = c.next
                    if c.kind == fourCC("ipco") {
                        var q = c.start
                        while let prop = try readBmffBox(bytes, pos: q, end: c.end, invalid: invalid) {
                            q = prop.next
                            if prop.kind == fourCC("ispe") {
                                guard prop.end - prop.start >= 12,
                                      bytes[prop.start] == 0, bytes[prop.start + 1] == 0,
                                      bytes[prop.start + 2] == 0, bytes[prop.start + 3] == 0 else { throw invalid }
                                let w = readBE32Arr(bytes, prop.start + 4)
                                let h = readBE32Arr(bytes, prop.start + 8)
                                dimensions = largest(dimensions, try checkDimensions(w, h, limits: limits))
                            }
                        }
                    }
                }
            }
        }
        return dimensions
    }

    private static func checkAvisDuration(timescale: UInt32, duration: UInt64) throws {
        guard timescale > 0 else { throw ImageLoadError("AVIF sequence has zero timescale") }
        let (maxTicks, ov) = UInt64(timescale).multipliedReportingOverflow(by: maxAvisDurationSeconds)
        if !ov && duration > maxTicks {
            throw ImageLoadError("AVIF sequence duration exceeds \(maxAvisDurationSeconds)s limit")
        }
    }

    private static func readBmffTimescaleDuration(_ bytes: [UInt8], start: Int, end: Int, invalid: ImageLoadError) throws -> (UInt32, UInt64?) {
        guard start < end else { throw invalid }
        let ts: UInt32
        let dur: UInt64
        let unknown: UInt64
        switch bytes[start] {
        case 0:
            guard end - start >= 20 else { throw invalid }
            ts = readBE32Arr(bytes, start + 12)
            dur = UInt64(readBE32Arr(bytes, start + 16))
            unknown = UInt64(UInt32.max)
        case 1:
            guard end - start >= 32 else { throw invalid }
            ts = readBE32Arr(bytes, start + 20)
            dur = readBE64Arr(bytes, start + 24)
            unknown = UInt64.max
        default:
            throw invalid
        }
        let finite = (dur > 0 && dur != unknown && dur != UInt64(Int64.max)) ? dur : nil
        return (ts, finite)
    }

    private static func checkAvisMoov(_ bytes: [UInt8], start: Int, end: Int, limits: ImageLimits) throws -> (Int, Dimensions) {
        var dimensions: Dimensions = (1, 1)
        let invalid = ImageLoadError("invalid AVIF sequence moov box")
        var pos = start
        var validAv01Tracks = 0
        while let box = try readBmffBox(bytes, pos: pos, end: end, invalid: invalid) {
            pos = box.next
            if box.kind == fourCC("mvhd") {
                let (ts, finite) = try readBmffTimescaleDuration(bytes, start: box.start, end: box.end, invalid: invalid)
                if let dur = finite { try checkAvisDuration(timescale: ts, duration: dur) }
            } else if box.kind == fourCC("trak") {
                if let track = try checkAvisTrack(bytes, start: box.start, end: box.end, limits: limits) {
                    validAv01Tracks += 1
                    dimensions = largest(dimensions, track)
                }
            }
        }
        return (validAv01Tracks, dimensions)
    }

    private static func checkAvisTrack(_ bytes: [UInt8], start: Int, end: Int, limits: ImageLimits) throws -> Dimensions? {
        var dimensions: Dimensions = (1, 1)
        let invalid = ImageLoadError("invalid AVIF sequence track")
        var pos = start
        var timescale: UInt32?
        var hasAv01 = false
        var stszFrames: UInt32?
        var stts: (UInt32, UInt64)?

        while let box = try readBmffBox(bytes, pos: pos, end: end, invalid: invalid) {
            pos = box.next
            if box.kind == fourCC("tkhd") {
                guard box.start < box.end else { throw invalid }
                let (off, need): (Int, Int)
                switch bytes[box.start] {
                case 0: (off, need) = (76, 84)
                case 1: (off, need) = (88, 96)
                default: throw invalid
                }
                guard box.end - box.start >= need else { throw invalid }
                let wFP = readBE32Arr(bytes, box.start + off)
                let hFP = readBE32Arr(bytes, box.start + off + 4)
                if wFP != 0 || hFP != 0 {
                    let w = (wFP > UInt32.max - 0xffff ? UInt32.max : wFP + 0xffff) >> 16
                    let h = (hFP > UInt32.max - 0xffff ? UInt32.max : hFP + 0xffff) >> 16
                    dimensions = largest(dimensions, try checkDimensions(w, h, limits: limits))
                }
            } else if box.kind == fourCC("mdia") {
                var mp = box.start
                while let m = try readBmffBox(bytes, pos: mp, end: box.end, invalid: invalid) {
                    mp = m.next
                    if m.kind == fourCC("mdhd") {
                        let (ts, finite) = try readBmffTimescaleDuration(bytes, start: m.start, end: m.end, invalid: invalid)
                        guard ts > 0 else { throw ImageLoadError("AVIF sequence has zero timescale") }
                        if let dur = finite { try checkAvisDuration(timescale: ts, duration: dur) }
                        timescale = ts
                    } else if m.kind == fourCC("minf") {
                        var np = m.start
                        while let n = try readBmffBox(bytes, pos: np, end: m.end, invalid: invalid) {
                            np = n.next
                            if n.kind == fourCC("stbl") {
                                try checkAvisStbl(bytes, start: n.start, end: n.end, hasAv01: &hasAv01, dimensions: &dimensions, stszFrames: &stszFrames, stts: &stts, limits: limits)
                            }
                        }
                    }
                }
            }
        }

        guard hasAv01 else { return nil }
        guard let ts = timescale, let frames = stszFrames, let (sttsFrames, totalTicks) = stts else {
            throw invalid
        }
        guard frames > 0 && frames <= maxAvisFrames && sttsFrames > 0 && sttsFrames <= maxAvisFrames else {
            throw ImageLoadError("AVIF sequence exceeds \(maxAvisFrames) frame limit")
        }
        try checkAvisDuration(timescale: ts, duration: totalTicks)
        return dimensions
    }

    private static func checkAvisStbl(
        _ bytes: [UInt8],
        start: Int,
        end: Int,
        hasAv01: inout Bool,
        dimensions: inout Dimensions,
        stszFrames: inout UInt32?,
        stts: inout (UInt32, UInt64)?,
        limits: ImageLimits
    ) throws {
        let invalid = ImageLoadError("invalid AVIF sequence sample table")
        var pos = start
        while let box = try readBmffBox(bytes, pos: pos, end: end, invalid: invalid) {
            pos = box.next
            if box.kind == fourCC("stsd") {
                guard box.end - box.start >= 8 else { throw invalid }
                var ep = box.start + 8
                while let e = try readBmffBox(bytes, pos: ep, end: box.end, invalid: invalid) {
                    ep = e.next
                    if e.kind == fourCC("av01") {
                        guard e.end - e.start >= 28 else { throw invalid }
                        let w = UInt32((UInt16(bytes[e.start + 24]) << 8) | UInt16(bytes[e.start + 25]))
                        let h = UInt32((UInt16(bytes[e.start + 26]) << 8) | UInt16(bytes[e.start + 27]))
                        dimensions = largest(dimensions, try checkDimensions(w, h, limits: limits))
                        hasAv01 = true
                    }
                }
            } else if box.kind == fourCC("stsz") {
                guard box.end - box.start >= 12 else { throw invalid }
                let sampleSize = readBE32Arr(bytes, box.start + 4)
                let sampleCount = readBE32Arr(bytes, box.start + 8)
                guard sampleCount > 0 && sampleCount <= maxAvisFrames else {
                    throw ImageLoadError("AVIF sequence exceeds \(maxAvisFrames) frame limit")
                }
                if sampleSize == 0 {
                    let needed = Int(sampleCount) * 4 + 12
                    guard box.end - box.start >= needed else { throw invalid }
                }
                stszFrames = sampleCount
            } else if box.kind == fourCC("stts") {
                guard box.end - box.start >= 8 else { throw invalid }
                let entryCount = readBE32Arr(bytes, box.start + 4)
                guard entryCount > 0 && entryCount <= maxAvisFrames else {
                    throw ImageLoadError("AVIF sequence exceeds \(maxAvisFrames) frame limit")
                }
                let needed = Int(entryCount) * 8
                guard box.end - (box.start + 8) >= needed else { throw invalid }
                var totalFrames: UInt32 = 0
                var totalTicks: UInt64 = 0
                var p = box.start + 8
                for _ in 0..<entryCount {
                    let count = readBE32Arr(bytes, p)
                    let delta = readBE32Arr(bytes, p + 4)
                    p += 8
                    let (nf, ovf) = totalFrames.addingReportingOverflow(count)
                    totalFrames = ovf ? UInt32.max : nf
                    guard totalFrames <= maxAvisFrames else {
                        throw ImageLoadError("AVIF sequence exceeds \(maxAvisFrames) frame limit")
                    }
                    let (prod, ovp) = UInt64(count).multipliedReportingOverflow(by: UInt64(delta))
                    let (nt, ovt) = totalTicks.addingReportingOverflow(ovp ? UInt64.max : prod)
                    totalTicks = ovt ? UInt64.max : nt
                }
                stts = (totalFrames, totalTicks)
            }
        }
    }

    private struct JxlBits {
        let bytes: [UInt8]
        let base: Int
        let end: Int
        var bitPos: Int = 0

        mutating func read(_ n: Int) -> UInt32? {
            let (next, ov) = bitPos.addingReportingOverflow(n)
            guard !ov && next <= (end - base) * 8 else { return nil }
            var val: UInt32 = 0
            for i in 0..<n {
                let p = bitPos + i
                let bit = (bytes[base + (p / 8)] >> (p % 8)) & 1
                val |= UInt32(bit) << UInt32(i)
            }
            bitPos = next
            return val
        }

        mutating func readU2S() -> UInt32? {
            guard let sel = read(2) else { return nil }
            let width: Int
            switch sel {
            case 0: width = 9
            case 1: width = 13
            case 2: width = 18
            default: width = 30
            }
            return read(width)
        }
    }

    private static func checkJXLCodestream(_ bytes: [UInt8], start: Int = 0, end: Int? = nil, limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid JPEG XL header")
        let limit = end ?? bytes.count
        guard limit - start >= 2 && bytes[start] == 0xff && bytes[start + 1] == 0x0a else { throw invalid }
        var bits = JxlBits(bytes: bytes, base: start + 2, end: limit)
        guard let smallRaw = bits.read(1) else { throw invalid }
        let small = smallRaw != 0
        let ysize: UInt32
        if small {
            guard let v = bits.read(5) else { throw invalid }
            ysize = (v + 1) * 8
        } else {
            guard let v = bits.readU2S() else { throw invalid }
            ysize = v + 1
        }
        guard let ratio = bits.read(3) else { throw invalid }
        let xsize: UInt64
        switch ratio {
        case 0:
            if small {
                guard let v = bits.read(5) else { throw invalid }
                xsize = UInt64(v + 1) * 8
            } else {
                guard let v = bits.readU2S() else { throw invalid }
                xsize = UInt64(v + 1)
            }
        case 1: xsize = UInt64(ysize)
        case 2: xsize = UInt64(ysize) * 12 / 10
        case 3: xsize = UInt64(ysize) * 4 / 3
        case 4: xsize = UInt64(ysize) * 3 / 2
        case 5: xsize = UInt64(ysize) * 16 / 9
        case 6: xsize = UInt64(ysize) * 5 / 4
        default: xsize = UInt64(ysize) * 2
        }
        let w = xsize <= UInt64(UInt32.max) ? UInt32(xsize) : UInt32.max
        return try checkDimensions(w, ysize, limits: limits)
    }

    private static func checkJXLContainer(_ bytes: [UInt8], limits: ImageLimits) throws -> Dimensions {
        let invalid = ImageLoadError("invalid JPEG XL container")
        var pos = jxlContainerSig.count
        var version: UInt32?
        var codestream = [UInt8](repeating: 0, count: 16)
        var codestreamLen = 0
        var sawJxlp = false
        var sawLastJxlp = false
        var nextJxlp: UInt32 = 0
        var pendingJxlp = [(Range<Int>, Bool)?](repeating: nil, count: 16)

        func appendHead(_ range: Range<Int>) {
            let take = min(codestream.count - codestreamLen, range.count)
            for i in 0..<take {
                codestream[codestreamLen + i] = bytes[range.lowerBound + i]
            }
            codestreamLen += take
        }

        while let box = try readBmffBox(bytes, pos: pos, end: bytes.count, invalid: invalid) {
            pos = box.next
            if version == nil {
                guard box.kind == fourCC("ftyp"), box.end - box.start >= 8, fourCCAt(bytes, box.start) == fourCC("jxl ") else {
                    throw invalid
                }
                let ver = readBE32Arr(bytes, box.start + 4)
                guard ver <= 1 else { throw invalid }
                version = ver
                continue
            }
            if box.kind == fourCC("ftyp") {
                throw invalid
            } else if box.kind == fourCC("jxlc") {
                guard !sawJxlp else { throw invalid }
                return try checkJXLCodestream(bytes, start: box.start, end: box.end, limits: limits)
            } else if box.kind == fourCC("jxlp") {
                guard !sawLastJxlp && box.end - box.start >= 4 else { throw invalid }
                sawJxlp = true
                let raw = readBE32Arr(bytes, box.start)
                let isLast = (raw & 0x8000_0000) != 0
                let idx = raw & 0x7fff_ffff
                let chunk = (box.start + 4)..<box.end
                guard idx >= nextJxlp else { throw invalid }
                if idx == nextJxlp {
                    appendHead(chunk)
                    if isLast {
                        sawLastJxlp = true
                    } else {
                        let (n, ov) = nextJxlp.addingReportingOverflow(1)
                        guard !ov else { throw invalid }
                        nextJxlp = n
                        while Int(nextJxlp) < pendingJxlp.count, let (pchunk, plast) = pendingJxlp[Int(nextJxlp)] {
                            pendingJxlp[Int(nextJxlp)] = nil
                            appendHead(pchunk)
                            if plast {
                                sawLastJxlp = true
                                break
                            }
                            let (nn, ov2) = nextJxlp.addingReportingOverflow(1)
                            guard !ov2 else { throw invalid }
                            nextJxlp = nn
                        }
                    }
                } else {
                    guard version == 1 && Int(idx) < pendingJxlp.count && pendingJxlp[Int(idx)] == nil else {
                        throw invalid
                    }
                    pendingJxlp[Int(idx)] = (chunk, isLast)
                }
                if codestreamLen >= 11 {
                    return try checkJXLCodestream(codestream, start: 0, end: codestreamLen, limits: limits)
                }
            }
        }
        guard codestreamLen > 0 else { throw invalid }
        return try checkJXLCodestream(codestream, start: 0, end: codestreamLen, limits: limits)
    }
}

// MARK: - Byte Reading Helpers

@inline(__always)
private func fourCC(_ s: StaticString) -> UInt32 {
    s.withUTF8Buffer { buf in
        (UInt32(buf[0]) << 24) | (UInt32(buf[1]) << 16) | (UInt32(buf[2]) << 8) | UInt32(buf[3])
    }
}

@inline(__always)
private func fourCCAt(_ bytes: [UInt8], _ i: Int) -> UInt32 {
    readBE32Arr(bytes, i)
}

@inline(__always)
private func readBE32(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> UInt32 {
    (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
}

@inline(__always)
private func readBE64(_ b: UnsafeBufferPointer<UInt8>, _ i: Int) -> UInt64 {
    (UInt64(readBE32(b, i)) << 32) | UInt64(readBE32(b, i + 4))
}

@inline(__always)
private func readBE32Arr(_ bytes: [UInt8], _ i: Int) -> UInt32 {
    (UInt32(bytes[i]) << 24) | (UInt32(bytes[i + 1]) << 16) | (UInt32(bytes[i + 2]) << 8) | UInt32(bytes[i + 3])
}

@inline(__always)
private func readBE64Arr(_ bytes: [UInt8], _ i: Int) -> UInt64 {
    (UInt64(readBE32Arr(bytes, i)) << 32) | UInt64(readBE32Arr(bytes, i + 4))
}

@inline(__always)
private func readLE32Arr(_ bytes: [UInt8], _ i: Int) -> UInt32 {
    UInt32(bytes[i]) | (UInt32(bytes[i + 1]) << 8) | (UInt32(bytes[i + 2]) << 16) | (UInt32(bytes[i + 3]) << 24)
}
