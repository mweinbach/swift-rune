import Testing
@testable import Rune

@Suite("Metal shader reflection and derived layouts")
struct MetalDerivedLayoutTests {
    typealias Stage = MetalDerivedLayout.StageUse

    @Test func helpersContributeOnlyReachableGlobalsAndMergeStageVisibility() throws {
        let module = MetalShaderIR(label: "drawing", wgsl: """
        struct Transform { matrix: mat3x3f, alpha: f32 };
        @group(0) @binding(1) var<uniform> transform: Transform;
        @group(2) @binding(3) var source: texture_2d<f32>;
        @group(2) @binding(1) var linear: sampler;
        @group(7) @binding(8) var unused: texture_external;
        var<immediate> translation: vec2f;
        fn fetch(uv: vec2f) -> vec4f { return textureSample(source, linear, uv); }
        fn fade(x: vec4f) -> vec4f { return x * transform.alpha; }
        fn dormant() -> vec2u { return textureDimensions(unused); }
        @vertex fn vs() -> @builtin(position) vec4f {
            return vec4f(transform.matrix * vec3f(translation, 1), 1);
        }
        @fragment fn fs() -> @location(0) vec4f {
            let unused = vec2f(0.5);
            return fade(fetch(unused));
        }
        """)
        let vertex = Stage(module: module, entry: "vs", stage: .vertex)
        let fragment = Stage(module: module, entry: nil, stage: .fragment)
        let binding = try MetalDerivedLayout.bindingLayout(uses: [vertex, fragment], features: [.immediates])
        #expect(binding.groups.count == 3)
        #expect(binding.groups[1].isEmpty)
        #expect(binding.groups[0] == [
            .init(binding: 1, visibility: .vertexFragment, type: .buffer(type: .uniform))
        ])
        #expect(binding.groups[2] == [
            .init(binding: 1, visibility: .fragment, type: .sampler()),
            .init(binding: 3, visibility: .fragment, type: .texture())
        ])
        #expect(binding.immediateSize == 8)
        let scopes = GpuErrorScopeStack()
        let handle = try MetalPipelineFactory().createRenderPipeline(
            vertex: module, fragment: (module, "fs"), scopes: scopes
        ).get()
        #expect(handle.isValid && handle.layout.groupCount == 3)
        #expect(handle.layout.bindGroupLayout(2) == binding.groups[2])
        #expect(handle.layout.bindGroupLayout(3) == nil)
        #expect(handle.layout.bindGroupLayout(-1) == nil)
        let solo = try MetalDerivedLayout.bindingLayout(uses: [vertex], features: [.immediates])
        #expect(solo.groups.count == 1)
        #expect(solo.groups[0][0].visibility == .vertex)
    }

    @Test func scalarAliasesArraysVectorsMatricesAndMemberOffsetsSetImmediateSpan() throws {
        let source = """
        enable f16;
        alias Axis = vec3f;
        const N: u32 = 2u;
        struct Payload {
            a: f32, b: Axis, c: f32, matrix: mat2x3<f16>,
            @align(32) words: array<vec3<u32>, N>, @size(12) tail: u32,
        }
        var<immediate> p: Payload;
        @compute @workgroup_size(1) fn run() { _ = p.tail; }
        """
        let entry = try MetalShaderIR(label: "payload", wgsl: source, features: [.shaderF16])
            .resolveEntry(stage: .compute, named: nil).get()
        // a at 0, b at 16, c at 28, matrix at 32, words at 64,
        // tail at 96. The record is padded to the maximum 32-byte alignment.
        #expect(entry.immediateSize == 128)
        let missing = MetalShaderIR(label: "no half", wgsl: source, features: [])
        #expect(throws: MetalShaderError.self) { try missing.parsed.get() }
    }

    @Test func typedBindingsCoverStorageTexturesDepthCubeAndComparisonSamplers() throws {
        let shader = MetalShaderIR(label: "images", wgsl: """
        @group(1) @binding(0) var atlas: texture_cube_array<i32>;
        @group(1) @binding(1) var depth: texture_depth_multisampled_2d;
        @group(1) @binding(2) var compare: sampler_comparison;
        @group(1) @binding(3) var result: texture_storage_2d_array<rgba16float, read_write>;
        @group(1) @binding(4) var<storage, read> input: array<u32>;
        @group(1) @binding(5) var<storage, read_write> output: array<u32>;
        @group(1) @binding(6) var ext: texture_external;
        @group(1) @binding(7) var acceleration: acceleration_structure;
        @compute @workgroup_size(1) fn run() {
            _ = atlas; _ = depth; _ = compare; _ = result;
            output[0] = input[0]; _ = ext; _ = acceleration;
        }
        """)
        let use = Stage(module: shader, entry: "run", stage: .compute)
        var limits = GpuDeviceLimits.defaults
        limits.maxAccelerationStructuresPerShaderStage = 1
        let layout = try MetalDerivedLayout.bindingLayout(uses: [use], features: .metal, limits: limits)
        #expect(layout.groups[1].map(\.type) == [
            .texture(sampleType: .sint, viewDimension: .cubeArray),
            .texture(sampleType: .depth, multisampled: true),
            .sampler(.comparison),
            .storageTexture(access: .readWrite, format: .rgba16Float, viewDimension: .d2Array),
            .buffer(type: .storage(readOnly: true)),
            .buffer(type: .storage(readOnly: false)),
            .externalTexture,
            .accelerationStructure()
        ])
        for features: GpuRequiredFeatures in [[.externalTexture], [.experimentalRayQuery]] {
            #expect(throws: GpuValidationError.self) {
                try MetalDerivedLayout.bindingLayout(uses: [use], features: features, limits: limits)
            }
        }
        limits.maxAccelerationStructuresPerShaderStage = 0
        #expect(throws: GpuValidationError.self) {
            try MetalDerivedLayout.bindingLayout(uses: [use], features: .metal, limits: limits)
        }
    }

    @Test func arraysHonorFeatureAndLengthLimitsAndRequireFixedCountsForDerivation() throws {
        func module(_ suffix: String) -> MetalShaderIR {
            MetalShaderIR(label: "array", wgsl: """
            const size = 4u;
            override n: u32 = 3;
            @binding(9) @group(2) var tex: binding_array<texture_2d<f32>\(suffix)>;
            @fragment fn sample() -> @location(0) vec4f { return textureLoad(tex[0], vec2i(), 0); }
            """)
        }
        func derive(_ suffix: String, features: GpuRequiredFeatures, limit: UInt32) throws -> MetalBindingLayout {
            var limits = GpuDeviceLimits.defaults
            limits.maxBindingArrayElementsPerShaderStage = limit
            let use = Stage(module: module(suffix), entry: nil, stage: .fragment)
            return try MetalDerivedLayout.bindingLayout(uses: [use], features: features, limits: limits)
        }
        let groups = try derive(", size", features: .metal, limit: 4).groups
        #expect(groups[2][0].count == 4)
        #expect(throws: GpuValidationError.self) { try derive(", 4", features: [], limit: 4) }
        #expect(throws: GpuValidationError.self) { try derive(", 4", features: .metal, limit: 3) }
        for suffix in ["", ", n", ", 0"] {
            #expect(throws: MetalShaderError.self) { try derive(suffix, features: .metal, limit: 4) }
        }
    }

    @Test func conflictingResourcesAndGroupOverflowAreValidationErrors() throws {
        let vs = MetalShaderIR(label: "v", wgsl: """
        @group(0) @binding(6) var<uniform> x: vec4f;
        @vertex fn main() -> @builtin(position) vec4f { return x; }
        """)
        let fs = MetalShaderIR(label: "f", wgsl: """
        @group(0) @binding(6) var<storage> x: vec4f;
        @fragment fn main() -> @location(0) vec4f { return x; }
        """)
        let factory = MetalPipelineFactory()
        let scopes = GpuErrorScopeStack()
        let pair = try scopes.withErrorScopes {
            try factory.createRenderPipeline(vertex: vs, fragment: (fs, nil), scopes: scopes).get()
        }
        #expect(!pair.result.isValid)
        #expect(pair.errors.internal == nil)
        #expect(pair.errors.validation?.description.contains("conflicting types") == true)
        let compiler = try scopes.withErrorScopes {
            try factory.createRenderPipeline(vertex: vs, scopes: scopes, compileBackend: { _ in
                .failure(.init("MSL compiler", kind: .compiler))
            }).get()
        }
        #expect(!compiler.result.isValid)
        #expect(compiler.errors.internal != nil && compiler.errors.validation == nil)
        let bad = MetalShaderIR(label: "too far", entryPoints: [
            .init(name: "cs", stage: .compute, resources: [.init(group: 8, binding: 0, type: .sampler())])
        ])
        #expect(throws: MetalShaderError.self) {
            try factory.createComputePipeline(module: bad, scopes: scopes).get()
        }
    }
}
