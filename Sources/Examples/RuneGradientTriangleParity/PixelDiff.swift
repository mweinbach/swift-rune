// crates/rune/examples/gradient_triangle_parity/pipeline.rs
import Foundation
import Rune

struct PixelDiff: CustomStringConvertible {
    struct First {
        let x: Int
        let y: Int
        let reference: String
        let candidate: String
    }

    private(set) var bytes = 0
    private(set) var pixels = 0
    private(set) var maxDelta: Float = 0
    private(set) var first: First?
    let half: Bool

    init(_ reference: [UInt8], _ candidate: [UInt8], width: Int, format: GpuTextureFormat) throws {
        half = format == .rgba16Float
        let stride = half ? 8 : 4
        guard width > 0, reference.count == candidate.count, !reference.isEmpty,
              reference.count % stride == 0, (reference.count / stride) % width == 0 else {
            throw ProbeFailure("Mismatched offscreen readback dimensions")
        }
        func channel(_ data: [UInt8], _ i: Int) -> Float {
            let bits = UInt16(data[i]) | UInt16(data[i + 1]) << 8
            return f16BitsToF32(bits)
        }
        func formatPixel(_ data: [UInt8], _ i: Int, half: Bool) -> String {
            if !half { return String(describing: Array(data[i..<(i + 4)])) }
            let values = (0..<4).map { String(format: "%.5f", channel(data, i + 2 * $0)) }
            return "[" + values.joined(separator: ", ") + "]"
        }
        var previous = -1
        for i in reference.indices where reference[i] != candidate[i] {
            bytes += 1
            let pixel = i / stride
            if !half { maxDelta = max(maxDelta, abs(Float(reference[i]) - Float(candidate[i]))) }
            guard previous != pixel else { continue }
            pixels += 1
            previous = pixel
            let start = pixel * stride
            if half {
                for j in 0..<4 {
                    let offset = start + 2 * j
                    maxDelta = max(maxDelta, abs(channel(reference, offset) - channel(candidate, offset)))
                }
            }
            if first == nil {
                first = First(x: pixel % width, y: pixel / width,
                              reference: formatPixel(reference, start, half: half),
                              candidate: formatPixel(candidate, start, half: half))
            }
        }
    }

    var description: String {
        guard let first else { return "diff_bytes=0 (EXACT)" }
        let delta = half ? String(format: "max_delta=%.6f", maxDelta) : "max_lsb=\(Int(maxDelta))"
        return "diff_bytes=\(bytes) diff_px=\(pixels) \(delta) first=(\(first.x),\(first.y))"
            + " ref=\(first.reference) cand=\(first.candidate)"
    }
}
