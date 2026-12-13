import Foundation

/// Browser input kinds. GPU resources remain on the JavaScript side.
/// For imported frames, the packet carries the exact transform, crop,
/// matrix and transfer metadata used by the native grade runner.
public enum WebGradeInput: Sendable {
    case texture2D
    case imported(ImportedSurface)
    case external

    fileprivate var plain: Bool {
        if case .texture2D = self { true } else { false }
    }

    fileprivate func ingest(_ space: GradingSpace) -> (BuiltInPass, GradeUniforms) {
        switch self {
        case .texture2D: (.blit, .init())
        case .imported(let image): (.ingest, .ingest(image, space: space))
        case .external: (.external, .init())
        }
    }
}

/// Wire format consumed by RuneWebGrade in rune-web-grade.mjs. The host
/// supplies live texture views and imports external frames in the same turn
/// as command submission. Packed 32-bit words preserve all Float bit patterns.
public struct WebGradePacket: Encodable, Sendable, Equatable {
    public struct Pass: Encodable, Sendable, Equatable {
        public let entry: String
        public let key: String
        public let uniforms: [UInt32]
        public let lut: String?
        public let wgsl: String?

        fileprivate init(_ shader: BuiltInPass, uniforms: GradeUniforms, lut: String? = nil) {
            let k = PipelineKey.forBuiltin(shader, format: .rgba16Float)
            self.init(entry: shader.entryPoint, key: k, uniforms: uniforms, lut: lut, wgsl: nil)
        }

        fileprivate init(entry: String, key: PipelineKey, uniforms: GradeUniforms, lut: String?, wgsl: String?) {
            self.entry = entry
            self.key = "\(String(key.shaderHash, radix: 16))/\(String(key.variantHash, radix: 16))"
            self.uniforms = withUnsafeBytes(of: uniforms) { Array($0.bindMemory(to: UInt32.self)) }
            self.lut = lut
            self.wgsl = wgsl
        }
    }

    public struct LUT: Encodable, Sendable, Equatable {
        public let size: UInt32
        public let format: String
        public let bytes: Data
    }

    public let version: UInt32
    public let width, height: UInt32
    public let bypassed, usesSecondary: Bool
    public let secondaryIngest: Pass?
    public let passes: [Pass]
    public let luts: [String: LUT]

    public init(chain: GradeChain, size: SIMD2<UInt32>, primary: WebGradeInput = .texture2D,
                secondary: WebGradeInput? = nil, lutFormat: GpuTextureFormat = .rgba16Float,
                residentLUTs: Set<UInt64> = []) throws {
        guard size.x > 0 && size.y > 0 else { throw GradeError.zeroDimensions }
        guard !chain.usesSecondary || secondary != nil else { throw GradeError.missingSecondaryInput }
        version = 1
        width = size.x
        height = size.y
        bypassed = chain.isIdentity
        usesSecondary = chain.usesSecondary
        if usesSecondary, let secondary, !secondary.plain {
            let (shader, u) = secondary.ingest(chain.space)
            secondaryIngest = Pass(shader, uniforms: u)
        } else { secondaryIngest = nil }
        var stages: [Pass] = []
        var tables: [String: LUT] = [:]
        for step in try chain.schedule(size: size, ingestPrimary: !primary.plain) {
            switch step {
            case .input:
                let (shader, u) = primary.ingest(chain.space)
                stages.append(Pass(shader, uniforms: u))
            case .builtin(let shader, let u):
                stages.append(Pass(shader, uniforms: u))
            case .custom(let custom):
                var u = GradeUniforms.custom(custom)
                let index = stages.count + (secondaryIngest == nil ? 0 : 1)
                u.u0 = [width, height, UInt32(clamping: index), 0]
                stages.append(Pass(entry: "fs_custom", key: .forCustom(custom, format: .rgba16Float),
                                   uniforms: u, lut: nil, wgsl: try custom.composeWGSL()))
            case .lut(let stage):
                let format: String
                switch lutFormat {
                case .rgba16Float: format = "rgba16float"
                case .rgba8Unorm: format = "rgba8unorm"
                default: throw GradeError.gpu("WebGPU LUTs require RGBA16F or RGBA8")
                }
                let lut = stage.lut
                let key = "\(String(lut.contentHash, radix: 16))/\(format)"
                if tables[key] == nil, !residentLUTs.contains(lut.contentHash) {
                    let bytes = lutFormat == .rgba16Float ? lut.packRGBA16F() : lut.packRGBA8Unorm()
                    tables[key] = LUT(size: lut.size, format: format, bytes: Data(bytes))
                }
                let op: BuiltInPass = stage.interpolation == .trilinear ? .lutTrilinear : .lutTetrahedral
                stages.append(Pass(op, uniforms: .lut(stage), lut: key))
            }
        }
        passes = stages
        luts = tables
    }

    public func json() throws -> Data { try JSONEncoder().encode(self) }
}
