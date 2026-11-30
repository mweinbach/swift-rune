import Foundation

// MARK: - WGSL Comment & Whitespace Minifier (`crates/rune/src/render/wgsl_minify.rs`)

/// Strips WGSL `//` line comments, nested `/* ... */` block comments, blank lines, and redundant
/// horizontal whitespace while preserving token boundaries and line breaks (`#2615`).
public enum WGSLMinify {
    public static func minify(_ source: String) -> String {
        let stripped = stripBlockComments(source)
        var out = ""
        out.reserveCapacity(stripped.utf8.count)
        for rawLine in stripped.split(separator: "\n", omittingEmptySubsequences: false) {
            let lineStr: Substring
            if let range = rawLine.range(of: "//") {
                lineStr = rawLine[..<range.lowerBound]
            } else {
                lineStr = rawLine
            }
            let trimmed = lineStr.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r"))
            if trimmed.isEmpty { continue }
            if !out.isEmpty { out.append("\n") }
            var prevWs = false
            for byte in trimmed.utf8 {
                if byte == 0x20 || byte == 0x09 {
                    if !prevWs {
                        out.append(" ")
                        prevWs = true
                    }
                } else {
                    out.unicodeScalars.append(UnicodeScalar(byte))
                    prevWs = false
                }
            }
        }
        return out
    }

    private static func stripBlockComments(_ source: String) -> String {
        let bytes = Array(source.utf8)
        var outBytes: [UInt8] = []
        outBytes.reserveCapacity(bytes.count)
        var i = 0
        var depth = 0
        var inLineComment = false
        while i < bytes.count {
            if inLineComment {
                let b = bytes[i]
                outBytes.append(b)
                if b == 0x0A { inLineComment = false }
                i += 1
                continue
            }
            if depth == 0 && i + 1 < bytes.count && bytes[i] == 0x2F && bytes[i + 1] == 0x2F {
                inLineComment = true
                outBytes.append(0x2F)
                outBytes.append(0x2F)
                i += 2
                continue
            }
            if i + 1 < bytes.count && bytes[i] == 0x2F && bytes[i + 1] == 0x2A {
                if depth == 0, let last = outBytes.last, isIdentByte(last) {
                    outBytes.append(0x20)
                }
                depth += 1
                i += 2
                continue
            }
            if depth > 0 && i + 1 < bytes.count && bytes[i] == 0x2A && bytes[i + 1] == 0x2F {
                depth -= 1
                i += 2
                continue
            }
            if depth == 0 {
                outBytes.append(bytes[i])
            } else if bytes[i] == 0x0A {
                outBytes.append(0x0A)
            }
            i += 1
        }
        return String(decoding: outBytes, as: UTF8.self)
    }

    private static func isIdentByte(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39)
            || (b >= 0x41 && b <= 0x5A)
            || (b >= 0x61 && b <= 0x7A)
            || b == 0x5F
    }
}

// MARK: - RendererKind Helpers (`crates/rune/src/render/renderer_kind.rs`)

public extension RendererKind {
    var isGpu: Bool { self == .gpu }
    var isCpu: Bool { self == .cpu }
    var rawCode: UInt8 {
        switch self {
        case .gpu: return 0
        case .cpu: return 1
        }
    }
    init(rawCode: UInt8) {
        self = rawCode == 1 ? .cpu : .gpu
    }
}

// MARK: - Retained Partial-Frame Damage Planning (`crates/rune/src/render/damaged.rs`)

/// How a retained-damage draw updated the kept frame (`damaged::KeptDraw`, `#2499`).
public enum RetainedKeptDraw: Sendable, Equatable {
    /// Kept frame was current; only the armed dirty rectangles were redrawn.
    case partial
    /// Kept frame was behind (first frame, or previous frame drew whole); whole frame was drawn.
    case whole
}

/// Pure retained-damage eligibility and culling helpers (`damaged.rs`, `#2264`, `#2687`).
public enum RetainedDamagePolicy {
    public static let maxRects: Int = 4

    /// Translucent clear colors (`alpha != 1.0`) cannot use a blending clear quad over a retained
    /// frame (`#2264`).
    public static func validateArm(clearAlpha: Float, width: Int, height: Int) -> String? {
        if clearAlpha != 1.0 { return "clear" }
        if width <= 0 || height <= 0 { return "size" }
        return nil
    }

    /// Computes conservative pixel bounds `[x0, y0, x1, y1]` for an instance clamped to `(width, height)`.
    public static func pixelBounds(of inst: RenderInstance, width: Int32, height: Int32) -> SIMD4<Int32> {
        let k = inst.primitiveKind
        let bleed: Float
        switch k {
        case .shadow: bleed = max(0, inst.params.z) * 3.0 + 2.0
        case .effect: bleed = max(0, inst.params.z) + 1.0
        case .rect, .gradient, .dashed, .radial: bleed = max(0, inst.params.z) * 2.0 + 1.0
        default: bleed = 1.0
        }
        let x0 = max(inst.rect.x - bleed, inst.clip.x)
        let y0 = max(inst.rect.y - bleed, inst.clip.y)
        let x1 = min(inst.rect.x + inst.rect.z + bleed, inst.clip.z)
        let y1 = min(inst.rect.y + inst.rect.w + bleed, inst.clip.w)
        guard x0.isFinite, y0.isFinite, x1.isFinite, y1.isFinite, x1 > x0, y1 > y0 else {
            return .zero
        }
        let ix0 = max(Int32(0), min(width, Int32(floor(x0))))
        let iy0 = max(Int32(0), min(height, Int32(floor(y0))))
        let ix1 = max(ix0, min(width, Int32(ceil(x1))))
        let iy1 = max(iy0, min(height, Int32(ceil(y1))))
        return SIMD4(ix0, iy0, ix1, iy1)
    }

    /// Merges instance pixel bounds expanded by 2 px (coalescing within 8 px) into at most `maxRects`.
    public static func gatherDirtyRects(
        instances: [RenderInstance],
        width: Int32,
        height: Int32
    ) -> [SIMD4<Int32>] {
        func isEmpty(_ b: SIMD4<Int32>) -> Bool { b.z <= b.x || b.w <= b.y }
        func union(_ a: SIMD4<Int32>, _ b: SIMD4<Int32>) -> SIMD4<Int32> {
            if isEmpty(a) { return b }
            if isEmpty(b) { return a }
            return SIMD4(min(a.x, b.x), min(a.y, b.y), max(a.z, b.z), max(a.w, b.w))
        }
        func near(_ a: SIMD4<Int32>, _ b: SIMD4<Int32>) -> Bool {
            a.x <= b.z + 8 && b.x <= a.z + 8 && a.y <= b.w + 8 && b.y <= a.w + 8
        }
        var rects: [SIMD4<Int32>] = []
        for q in instances {
            let raw = pixelBounds(of: q, width: width, height: height)
            if isEmpty(raw) { continue }
            var b = SIMD4(
                max(Int32(0), raw.x - 2),
                max(Int32(0), raw.y - 2),
                min(width, raw.z + 2),
                min(height, raw.w + 2)
            )
            while let idx = rects.firstIndex(where: { near($0, b) }) {
                b = union(b, rects.remove(at: idx))
            }
            rects.append(b)
        }
        while rects.count > maxRects {
            let a = rects.removeLast()
            let b = rects.removeLast()
            rects.append(union(a, b))
        }
        return rects
    }
}
