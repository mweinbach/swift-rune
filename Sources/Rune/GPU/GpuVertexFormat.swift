#if canImport(Metal)
@preconcurrency import Metal
#endif

/// Vertex element encodings accepted in portable pipeline descriptions.
public enum GpuVertexFormat: String, Sendable, Hashable, CaseIterable, Codable {
    case unorm8, snorm8, uint8, sint8
    case unorm8x2, snorm8x2, uint8x2, sint8x2
    case unorm8x4, snorm8x4, uint8x4, sint8x4
    case unorm16, snorm16, uint16, sint16, float16
    case unorm16x2, snorm16x2, uint16x2, sint16x2, float16x2
    case unorm16x4, snorm16x4, uint16x4, sint16x4, float16x4
    case uint32, sint32, float32, uint32x2, sint32x2, float32x2
    case uint32x3, sint32x3, float32x3, uint32x4, sint32x4, float32x4
    case unorm10_10_10_2, unorm8x4Bgra
    case float64, float64x2, float64x3, float64x4

    /// MTLVertexFormat ABI shared by host-side checks and the descriptor encoder.
    public var metalVertexFormatValue: UInt? {
        switch self {
        case .unorm8: 47
        case .snorm8: 48
        case .uint8: 45
        case .sint8: 46
        case .unorm8x2: 7
        case .snorm8x2: 10
        case .uint8x2: 1
        case .sint8x2: 4
        case .unorm8x4: 9
        case .snorm8x4: 12
        case .uint8x4: 3
        case .sint8x4: 6
        case .unorm16: 51
        case .snorm16: 52
        case .uint16: 49
        case .sint16: 50
        case .float16: 53
        case .unorm16x2: 19
        case .snorm16x2: 22
        case .uint16x2: 13
        case .sint16x2: 16
        case .float16x2: 25
        case .unorm16x4: 21
        case .snorm16x4: 24
        case .uint16x4: 15
        case .sint16x4: 18
        case .float16x4: 27
        case .uint32: 36
        case .sint32: 32
        case .float32: 28
        case .uint32x2: 37
        case .sint32x2: 33
        case .float32x2: 29
        case .uint32x3: 38
        case .sint32x3: 34
        case .float32x3: 30
        case .uint32x4: 39
        case .sint32x4: 35
        case .float32x4: 31
        case .unorm10_10_10_2: 41
        case .unorm8x4Bgra: 42
        case .float64, .float64x2, .float64x3, .float64x4: nil
        }
    }

    public var isSupported: Bool { metalVertexFormatValue != nil }

    #if canImport(Metal)
    public var metalVertexFormat: MTLVertexFormat? {
        metalVertexFormatValue.flatMap { MTLVertexFormat(rawValue: $0) }
    }
    #endif
}
