import Foundation

/// Four floating-point vectors and one integer vector, shared by the CPU
/// evaluator and native shaders. All sanitization happens before encoding.
internal struct GradeUniforms: Sendable, Equatable {
    var v0: SIMD4<Float> = .zero
    var v1: SIMD4<Float> = .zero
    var v2: SIMD4<Float> = .zero
    var v3: SIMD4<Float> = .zero
    var u0: SIMD4<UInt32> = .zero

    static func primary(_ p: PrimaryGrade) -> Self {
        var result = Self()
        for c in 0..<3 {
            result.v0[c] = gradeFinite(p.lift[c], 0)
            result.v1[c] = 1 / max(gradeFinite(p.gamma[c], 1), 0.01)
            result.v2[c] = gradeFinite(p.gain[c], 1)
        }
        result.v0.w = exp2f(gradeClamped(p.exposure, -16, 16, 0))
        result.v1.w = gradeFinite(p.contrast, 1)
        result.v2.w = gradeFinite(p.pivot, DEFAULT_CONTRAST_PIVOT)
        result.v3 = SIMD4(p.whiteBalanceRGB, max(gradeFinite(p.saturation, 1), 0))
        return result
    }

    static func cdl(_ p: ASCCDL) -> Self {
        var result = Self()
        for c in 0..<3 {
            result.v0[c] = max(gradeFinite(p.slope[c], 1), 0)
            result.v1[c] = gradeFinite(p.offset[c], 0)
            result.v2[c] = max(gradeFinite(p.power[c], 1), 0.001)
        }
        result.v0.w = max(gradeFinite(p.saturation, 1), 0)
        return result
    }

    static func lut(_ p: LUTStage) -> Self {
        let range = p.lut.domainMax - p.lut.domainMin
        return Self(v0: SIMD4(p.lut.domainMin, gradeClamped(p.intensity, 0, 1, 1)),
                    v1: SIMD4(SIMD3<Float>.one / range, Float(p.lut.size)), u0: [p.lut.size, 0, 0, 0])
    }

    static func grain(_ p: FilmGrain, size: SIMD2<UInt32>) -> Self {
        Self(v0: [gradeClamped(p.amount, 0, 1, 0), 1 / gradeClamped(p.size, 0.5, 8, 1),
                  gradeClamped(p.roughness, 0, 1, 0.5), 0],
             u0: [p.seed, p.monochrome ? 1 : 0, size.x, size.y])
    }

    static func blur(_ p: PreviewBlur, size: SIMD2<UInt32>, horizontal: Bool) -> Self {
        let (sigma, radius) = p.kernelParams
        let width = Float(max(1, size.x)), height = Float(max(1, size.y))
        let step = horizontal ? SIMD2<Float>(1 / width, 0) : SIMD2(0, 1 / height)
        let x = 0.5 / width, y = 0.5 / height
        return Self(v0: [step.x, step.y, 0.5 / (sigma * sigma), 0], v1: [x, y, 1 - x, 1 - y],
                    u0: [UInt32(radius), 0, 0, 0])
    }

    static func wipe(_ p: WipeComposite) -> Self {
        let (mode, angle): (UInt32, Float) = switch p.mode {
        case .vertical: (0, 0)
        case .horizontal: (1, 0)
        case .diagonal(let angle): (2, gradeFinite(angle, 0))
        case .blend: (3, 0)
        case .difference: (4, 0)
        }
        let color = p.dividerColor
        return Self(v0: [gradeClamped(p.position, 0, 1, 0.5), gradeClamped(p.feather, 0, 0.5, 0),
                         gradeClamped(p.dividerWidth, 0, 0.05, 0), gradeClamped(p.differenceGain, 0, 64, 1)],
                    v1: [cosf(angle), sinf(angle), 0, 0],
                    v2: [gradeFinite(color.x, 1), gradeFinite(color.y, 1), gradeFinite(color.z, 1),
                         gradeClamped(color.w, 0, 1, 0.85)],
                    u0: [mode, p.swapAB ? 1 : 0, 0, 0])
    }

    static func custom(_ pass: CustomPass) -> Self {
        Self(v0: pass.params[0], v1: pass.params[1], v2: pass.params[2], v3: pass.params[3])
    }

    static func ingest(_ image: ImportedSurface, space: GradingSpace) -> Self {
        let o = image.orient
        let width = Float(max(image.size.0, 1)), height = Float(max(image.size.1, 1))
        let crop = image.crop.pixelRect / SIMD4(width, height, width, height)
        let format: UInt32 = switch image.format {
        case .rgba, .bgra, .rgba16Float: 0
        case .nv12Video: 1
        case .nv12Full: 2
        case .p010Video: 3
        case .p010Full: 4
        }
        return Self(v0: [o.m00, o.m01, o.m10, o.m11], v1: crop, v2: [image.mirrored ? 1 : 0, 0, 0, 0],
                    u0: [format, image.color.flags, image.color.transfer.rawValue, space == .sourceEncoded ? 1 : 0])
    }
}

extension GradeUniforms {
    static func external(_ image: ImportedSurface, descriptor: ExternalTextureDescriptor) -> Self {
        let t = descriptor.sampleTransform, m = descriptor.gamutConversionMatrix
        let source = descriptor.srcTransferFunction
        let transfer: UInt32 = source == .linear ? 2 : source == .bt709 ? 1 : 0
        let format = ingest(image, space: .sourceEncoded).u0.x
        return Self(v0: [t[0], t[2], t[1], t[3]], v1: [m[0], m[1], m[2], t[4]],
                    v2: [m[3], m[4], m[5], t[5]], v3: [m[6], m[7], m[8], 0],
                    u0: [format, image.color.flags, transfer, descriptor.dstTransferFunction == .srgb ? 1 : 0])
    }
}
