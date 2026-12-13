import Foundation

/// Area-weighted linear-light resampling with one input scanline and two
/// target-width scratch rows. Color is premultiplied only while accumulating.
internal final class ImageRowDownsampler {
    private struct Span {
        let left: Double
        let right: Double
        let pixels: Range<Int>
    }

    private static let linear = LinearMipGenerator.srgbToLinearTable.map(Double.init)
    // SourcePixel::alpha in the full-canvas path normalizes to Float.
    // Streaming codecs deliver integer scanlines directly to a Double filter.
    private static let canvasAlpha = (0..<256).map { Double(Float($0) / 255) }
    private static let rowAlpha = (0..<256).map { Double($0) / 255 }
    private let sourceWidth: Int
    private let sourceHeight: Int
    private let targetHeight: Int
    private let spans: [Span]
    private let opaque: Bool
    private var horizontal: [SIMD4<Double>]
    private var accumulated: [SIMD4<Double>]
    private var output = [UInt8]()
    private(set) var rowsFed = 0
    private var y = 0

    init(width: UInt32, height: UInt32, targetWidth: UInt32, targetHeight: UInt32, opaque: Bool) throws {
        guard width > 0, height > 0, UInt64(width) <= UInt64(Int.max / 4), UInt64(height) <= UInt64(Int.max),
              targetWidth > 0, targetHeight > 0, targetWidth <= IMAGE_MAX_SIDE, targetHeight <= IMAGE_MAX_SIDE else {
            throw ImageLoadError("image dimensions are invalid for scaling")
        }
        self.sourceWidth = Int(width)
        self.sourceHeight = Int(height)
        self.targetHeight = Int(targetHeight)
        self.opaque = opaque
        let count = Int(targetWidth)
        self.spans = (0..<count).map { x in
            let left = Double(x) * Double(width) / Double(count)
            let right = Double(x + 1) * Double(width) / Double(count)
            return Span(left: left, right: right, pixels: Int(left)..<min(Int(width), Int(right.rounded(.up))))
        }
        self.horizontal = Array(repeating: .zero, count: count)
        self.accumulated = Array(repeating: .zero, count: count)
        self.output.reserveCapacity(count * Int(targetHeight) * 4)
    }

    func resample(_ canvas: UnsafeBufferPointer<UInt8>) throws -> [UInt8] {
        let stride = sourceWidth * (opaque ? 3 : 4)
        guard rowsFed == 0, canvas.count.isMultiple(of: stride), canvas.count / stride == sourceHeight else {
            throw ImageLoadError("RGB canvas length or row count mismatch")
        }
        for y in 0..<sourceHeight {
            let start = y * stride
            try push(UnsafeBufferPointer(rebasing: canvas[start..<(start + stride)]), alpha: Self.canvasAlpha)
        }
        return try finish()
    }

    func push(_ bytes: UnsafeBufferPointer<UInt8>) throws {
        try push(bytes, alpha: Self.rowAlpha)
    }

    private func push(_ bytes: UnsafeBufferPointer<UInt8>, alpha: [Double]) throws {
        let channels = opaque ? 3 : 4
        guard rowsFed < sourceHeight, bytes.count == sourceWidth * channels else {
            throw ImageLoadError("RGB row length or count mismatch")
        }
        let linear = Self.linear
        for (x, span) in spans.enumerated() {
            var sum = SIMD4<Double>.zero
            for sx in span.pixels {
                let p = sx * channels
                let weight = min(Double(sx + 1), span.right) - max(Double(sx), span.left)
                let coverage = opaque ? weight : alpha[Int(bytes[p + 3])] * weight
                sum.x += linear[Int(bytes[p])] * coverage
                sum.y += linear[Int(bytes[p + 1])] * coverage
                sum.z += linear[Int(bytes[p + 2])] * coverage
                sum.w += coverage
            }
            horizontal[x] = sum
        }
        let top = Double(rowsFed)
        rowsFed += 1
        let bottom = Double(rowsFed)
        while y < targetHeight {
            let start = Double(y) * Double(sourceHeight) / Double(targetHeight)
            let end = Double(y + 1) * Double(sourceHeight) / Double(targetHeight)
            if start >= bottom { break }
            let overlap = min(bottom, end) - max(top, start)
            if overlap > 0 {
                for x in spans.indices { accumulated[x] += horizontal[x] * overlap }
            }
            guard end <= bottom || rowsFed == sourceHeight else { break }
            emit(height: end - start)
            y += 1
        }
    }

    private func emit(height: Double) {
        for x in spans.indices {
            let sum = accumulated[x]
            accumulated[x] = .zero
            let area = height * (spans[x].right - spans[x].left)
            let alpha: UInt8 = opaque ? 255 : UInt8(clamping: Int((Float(sum.w / area) * 255).rounded()))
            if alpha == 0 || sum.w <= 0 {
                output.append(contentsOf: [0, 0, 0, 0])
            } else {
                let inverse = 1 / sum.w
                output.append(LinearMipGenerator.linearToSrgb(Float(sum.x * inverse)))
                output.append(LinearMipGenerator.linearToSrgb(Float(sum.y * inverse)))
                output.append(LinearMipGenerator.linearToSrgb(Float(sum.z * inverse)))
                output.append(alpha)
            }
        }
    }

    func finish() throws -> [UInt8] {
        guard rowsFed == sourceHeight, y == targetHeight, output.count == spans.count * targetHeight * 4 else {
            throw ImageLoadError("not enough rows for scaled image")
        }
        return output
    }
}
