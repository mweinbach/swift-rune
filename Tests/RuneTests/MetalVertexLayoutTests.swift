import Testing
@testable import Rune

@Suite("Metal vertex buffer layouts")
struct MetalVertexLayoutTests {
    typealias Layout = MetalVertexLayout

    @Test func everyMappedFormatProducesAConstantStrideAlignedToFourBytes() throws {
        var seen = 0
        for format in GpuVertexFormat.allCases {
            let attr = Layout.Attribute(format: format, offset: 4, location: 2)
            let buffer = Layout.Buffer(stride: 0, attributes: [attr])
            guard format.isSupported else {
                #expect(throws: GpuValidationError.self) { try Layout([buffer]) }
                continue
            }
            seen += 1
            let layout = try Layout([nil, buffer])
            let record = try #require(layout.slots.first)
            #expect(record.index == 29 && record.constant)
            #expect(record.stride.isMultiple(of: 4))
            #expect(record.stride >= format.byteSize + 4 && record.stride < format.byteSize + 8)
        }
        #expect(seen == 41)
        #expect(GpuVertexFormat.unorm10_10_10_2.byteSize == 4)
        #expect(GpuVertexFormat.float32x3.byteSize == 12)
        #expect(GpuVertexFormat.float16x4.byteSize == 8)
    }

    @Test func sparseLayoutsRejectUnsupportedFormatsOffsetsAndDuplicates() throws {
        let attribute = Layout.Attribute(format: .uint32, location: 0)
        let first = Layout.Buffer(stride: 16, attributes: [attribute])
        let second = Layout.Buffer(stride: 32, step: .instance, attributes: [
            .init(format: .float32x3, offset: 8, location: 4)
        ])
        let valid = try Layout([first, nil, second])
        #expect(valid.slots.map(\.index) == [30, 28])
        #expect(valid.slots.map(\.stride) == [16, 32])
        #expect(try Layout([nil, nil]).slots.isEmpty)
        #expect(throws: GpuValidationError.self) { try Layout([first, first]) }
        #expect(throws: GpuValidationError.self) { try Layout(Array(repeating: nil, count: 32)) }
        #expect(throws: GpuValidationError.self) {
            try Layout([.init(stride: 0, attributes: [.init(format: .float32, offset: .max, location: 0)])])
        }
        #expect(throws: GpuValidationError.self) {
            try Layout([.init(stride: 4, attributes: [.init(format: .float32, location: 31)])])
        }
        #expect(throws: GpuValidationError.self) { try Layout([.init(stride: .max, attributes: [attribute])]) }
        var limits = GpuDeviceLimits.defaults
        limits.maxVertexBuffers = 1
        #expect(throws: GpuValidationError.self) { try Layout([nil, first], limits: limits) }
    }

    @Test func pipelineReservesBufferLengthsBeforeAssigningVertexSlots() throws {
        let vertex: Layout.Buffer = .init(stride: 0, attributes: [.init(format: .float32, location: 0)])
        let layout = try MetalBindingLayout(groups: [[
            .init(binding: 7, visibility: .vertex, type: .buffer(type: .storage(readOnly: true)))
        ]], features: .metal, immediateSize: 16)
        #expect(layout.vertex.occupiedBufferCount == 3)
        #expect(layout.fragment.occupiedBufferCount == 1)
        let pass = GpuPassContext(colorFormats: [.rgba8Unorm, nil, .rgba8Uint])
        let sparse = try Layout(Array(repeating: nil, count: 27) + [vertex])
        try pass.validatePipeline(features: .metal, samples: .init(), blending: [0], layout: layout, vertices: sparse)
        let overlapping = try Layout(Array(repeating: nil, count: 28) + [vertex])
        #expect(throws: GpuValidationError.self) {
            try pass.validatePipeline(features: .metal, samples: .init(), layout: layout, vertices: overlapping)
        }
        for index in [-1, 1, 2, 3] {
            #expect(throws: GpuValidationError.self) {
                try pass.validatePipeline(features: .metal, samples: .init(), blending: [index], layout: layout)
            }
        }
    }
}
