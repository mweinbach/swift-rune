import Foundation

extension LayerBlurConstants {
    /// A changing blur radius should not allocate a different texture for
    /// every fractional pixel. Keep a fitting target within four times the
    /// requested area and grow only the axes that overflow.
    public static func workTargetSize(have: SIMD2<UInt32>?, target: SIMD2<Float>,
                                      cap: SIMD2<UInt32>) -> SIMD2<UInt32> {
        let cap = SIMD2(max(1, cap.x), max(1, cap.y))
        func bucket(_ value: Float, _ bound: UInt32) -> UInt32 {
            let n = value.isNaN || value <= 1 ? 1 : min(Double(value.rounded(.up)), Double(bound))
            return UInt32(min((UInt64(n) + 63) & ~UInt64(63), UInt64(bound)))
        }
        let need = SIMD2(bucket(target.x, cap.x), bucket(target.y, cap.y))
        guard let have else { return need }
        func area(_ size: SIMD2<UInt32>) -> UInt64 { UInt64(size.x) * UInt64(size.y) }
        let product = area(need).multipliedReportingOverflow(by: 4)
        let limit = product.overflow ? UInt64.max : product.partialValue
        guard area(have) <= limit else { return need }
        func axis(_ held: UInt32, _ required: UInt32, _ bound: UInt32) -> UInt32 {
            guard held < required else { return min(held, bound) }
            return min(max(UInt32(clamping: UInt64(held) * 2), required), bound)
        }
        let grown = SIMD2(axis(have.x, need.x, cap.x), axis(have.y, need.y, cap.y))
        return area(grown) <= limit ? grown : need
    }
}

/// Pass constants are computed against the content, independently of the
/// capacity of the textures used for intermediate results.
struct LayerBlurWorkPlan: Sendable {
    struct Key: Sendable, Equatable {
        let size: SIMD2<Float>
        let sigma: Float
        let additive: Bool

        init(size: SIMD2<Float>, sigma: Float, additive: Bool) {
            self.size = size
            self.sigma = max(0.001, layerBlurSigma(sigma))
            self.additive = additive
        }
    }

    let key: Key
    let kernel: LayerBlurKernel
    let reduced: SIMD2<Float>

    init(key: Key) {
        self.key = key
        kernel = .make(sigma: key.sigma, size: key.size)
        reduced = SIMD2(Float(kernel.reducedSize.width), Float(kernel.reducedSize.height))
    }

    var passCount: Int { reduced == key.size ? 2 : 4 }
    func outputSize(_ pass: Int) -> SIMD2<Float> {
        pass == passCount - 1 ? key.size : reduced
    }

    func mode(_ pass: Int) -> Int {
        guard passCount == 4 else { return pass }
        return pass == 0 ? 2 : pass == 3 ? 3 : pass - 1
    }

    static let uniformCount = 2 + LayerBlurConstants.maxTaps
    static let uniformBytes = MemoryLayout<SIMD4<Float>>.stride * uniformCount

    /// `output` is the shader's {config, mapping, taps[128]} record.
    func write(pass: Int, into output: UnsafeMutableBufferPointer<SIMD4<Float>>) {
        precondition(output.count >= Self.uniformCount)
        let mode = mode(pass)
        let taps = mode == 1 ? kernel.verticalTaps : kernel.taps
        let input = pass == 0 ? key.size : reduced
        let scale = kernel.reductionScale
        output[0] = SIMD4(input.x, input.y, Float(mode), Float(taps.count))
        switch mode {
        case 2: output[1] = SIMD4(scale.x, scale.y, 0, 0)
        case 3: output[1] = SIMD4(1 / scale.x, 1 / scale.y, 0, 0)
        default: output[1] = SIMD4(1, 1, 0, 0)
        }
        for (index, tap) in taps.enumerated() {
            output[index + 2] = SIMD4(tap.x, tap.y, 0, 0)
        }
        for index in (taps.count + 2)..<Self.uniformCount { output[index] = .zero }
    }
}
