#if canImport(Metal)
@preconcurrency import Metal
#endif

public extension GpuVertexFormat {
    var components: Int {
        switch self {
        case .unorm8, .snorm8, .uint8, .sint8, .unorm16, .snorm16, .uint16, .sint16, .float16,
             .uint32, .sint32, .float32, .float64: 1
        case .unorm8x2, .snorm8x2, .uint8x2, .sint8x2, .unorm16x2, .snorm16x2, .uint16x2, .sint16x2,
             .float16x2, .uint32x2, .sint32x2, .float32x2, .float64x2: 2
        case .uint32x3, .sint32x3, .float32x3, .float64x3: 3
        default: 4
        }
    }

    var byteSize: UInt64 {
        switch self {
        case .unorm8, .snorm8, .uint8, .sint8, .unorm8x2, .snorm8x2, .uint8x2, .sint8x2,
             .unorm8x4, .snorm8x4, .uint8x4, .sint8x4, .unorm8x4Bgra, .unorm10_10_10_2:
            UInt64(components)
        case .unorm16, .snorm16, .uint16, .sint16, .float16,
             .unorm16x2, .snorm16x2, .uint16x2, .sint16x2, .float16x2,
             .unorm16x4, .snorm16x4, .uint16x4, .sint16x4, .float16x4:
            UInt64(components * 2)
        case .float64, .float64x2, .float64x3, .float64x4: UInt64(components * 8)
        default: UInt64(components * 4)
        }
    }
}

public struct MetalVertexLayout: Sendable, Equatable {
    public struct Attribute: Sendable, Equatable {
        public let format: GpuVertexFormat
        public let offset: UInt64
        public let location: UInt32

        public init(format: GpuVertexFormat, offset: UInt64 = 0, location: UInt32) {
            self.format = format
            self.offset = offset
            self.location = location
        }
    }

    public enum StepMode: Sendable, Equatable { case vertex, instance }

    public struct Buffer: Sendable, Equatable {
        public let stride: UInt64
        public let step: StepMode
        public let attributes: [Attribute]

        public init(stride: UInt64, step: StepMode = .vertex, attributes: [Attribute]) {
            self.stride = stride
            self.step = step
            self.attributes = attributes
        }
    }

    public struct Slot: Sendable, Equatable {
        public let index: Int
        public let buffer: Buffer
        public let stride: Int
        public var constant: Bool { buffer.stride == 0 }
    }

    public let slots: [Slot]

    /// Metal takes vertex data from the high end of its per-stage buffer
    /// table. Sparse layouts reserve their positions. A zero stride means a
    /// constant attribute and still needs a four-byte aligned physical stride.
    public init(_ buffers: [Buffer?], limits: GpuDeviceLimits? = nil) throws {
        let maxBuffers = UInt32(MetalVertexBindings.bufferCount)
        guard buffers.count <= min(limits?.maxVertexBuffers ?? maxBuffers, maxBuffers) else {
            throw GpuValidationError("Vertex buffer count exceeds the Metal device limit")
        }
        let maxLocation = min(limits?.maxVertexAttributes ?? maxBuffers, maxBuffers)
        let maxStride = UInt64(limits?.maxVertexBufferArrayStride ?? 2048)
        var result: [Slot] = []
        var assigned: UInt32 = 0
        for (index, buffer) in buffers.enumerated() {
            guard let buffer, let slot = MetalVertexBindings.slot(for: index) else { continue }
            var end: UInt64 = 0
            for attribute in buffer.attributes {
                guard attribute.location < maxLocation, attribute.format.isSupported else {
                    throw GpuValidationError("Unsupported vertex format or attribute location \(attribute.location)")
                }
                let mask: UInt32 = 1 << attribute.location
                guard assigned & mask == 0 else {
                    throw GpuValidationError("Duplicate vertex shader location \(attribute.location)")
                }
                assigned |= mask
                let (length, overflow) = attribute.offset.addingReportingOverflow(attribute.format.byteSize)
                guard !overflow, length <= maxStride else {
                    throw GpuValidationError("Vertex attribute exceeds the maximum stride")
                }
                end = max(end, length)
            }
            let stride = buffer.stride > 0 ? buffer.stride : (end + 3) & ~3
            guard stride <= maxStride, let stride = Int(exactly: stride) else {
                throw GpuValidationError("Vertex array stride exceeds the Metal device limit")
            }
            result.append(.init(index: slot, buffer: buffer, stride: stride))
        }
        slots = result
    }

    #if canImport(Metal)
    public func makeDescriptor() throws -> MTLVertexDescriptor? {
        guard !slots.isEmpty else { return nil }
        let descriptor = MTLVertexDescriptor()
        for slot in slots {
            let layout = descriptor.layouts[slot.index]!
            layout.stride = slot.stride
            layout.stepFunction = slot.constant ? .constant : (slot.buffer.step == .vertex ? .perVertex : .perInstance)
            layout.stepRate = slot.constant ? 0 : 1
            for entry in slot.buffer.attributes {
                guard let format = entry.format.metalVertexFormat else {
                    throw GpuValidationError("No Metal vertex representation for \(entry.format)")
                }
                let attribute = descriptor.attributes[Int(entry.location)]!
                attribute.format = format
                attribute.offset = Int(entry.offset)
                attribute.bufferIndex = slot.index
            }
        }
        return descriptor
    }
    #endif
}
