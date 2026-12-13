// crates/rune/examples/gradient_triangle_parity/banded.wgsl
import Foundation
import Rune

struct ProbeFailure: Error, CustomStringConvertible {
    let description: String
    init(_ reason: String) { description = reason }
}

enum BandShader {
    /// Use the production edge ownership, AA and clip functions verbatim.
    /// A missing source marker fails the experiment before any drawing.
    static func section(_ source: String, from: String, to: String) throws -> String {
        guard let begin = source.range(of: from)?.lowerBound,
              let end = source.range(of: to, range: begin..<source.endIndex)?.lowerBound else {
            throw ProbeFailure("Could not isolate the production shader starting at \(from)")
        }
        return String(source[begin..<end])
    }

    // Keep one interpolation kernel for GL and Metal. Both evaluate at the
    // rasterizer's pixel center, independent of interpolated vertex coordinates.
    static let interpolation = """
    float4 band_color(float2 screen, float4 params, float4 uv, float4 c0, float4 c1, uint bits) {
        if ((bits & 8u) == 0u) return c0;
        float2 d = params.zw;
        float len2 = d.x * d.x + d.y * d.y;
        float2 rel = screen - uv.zw;
        float t = (rel.x * d.x + rel.y * d.y) * (1.0 / len2);
        float u;
        if ((bits & 32u) != 0u) {
            u = clamp(t, 0.0, 1.0);
        } else if ((bits & 16u) != 0u && t < 0.0) {
            u = 0.0;
        } else if ((bits & 16u) != 0u && t > 1.0) {
            u = 1.0;
        } else {
            float bands = float(max(bits >> 6u, 1u));
            float scaled = t * bands;
            bool higher = d.y > 0.0 || (d.y == 0.0 && d.x < 0.0);
            float idx = clamp(higher ? floor(scaled) : ceil(scaled) - 1.0, 0.0, bands - 1.0);
            u = (idx / bands + (idx + 1.0) / bands) * 0.5;
        }
        float4 col = c0 + (c1 - c0) * u;
        return col.w <= 0.0005 ? float4(0.0) : col;
    }
    """
}
