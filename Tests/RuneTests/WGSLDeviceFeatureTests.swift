import Testing
@testable import Rune

@Suite("WGSL feature validation")
struct WGSLDeviceFeatureTests {
    @Test func halfPrecisionRequiresBothDirectiveAndAdapter() throws {
        let source = """
        enable f16;
        @fragment fn main_fs() -> @location(0) vec4f {
            let v = vec4h(0.25h, 0.5h, 0.75h, 1h);
            return vec4f(v);
        }
        """
        let msl = try WGSLToMSL.translate(source, entryPoint: "main_fs", features: [.shaderF16])
        #expect(msl.source.contains("half4"))
        #expect(throws: ElementShaderSourceError.self) {
            _ = try WGSLToMSL.translate(source, entryPoint: "main_fs", features: [])
        }
        for partial in ["let a = 0.5h;", "alias F = f16;", "alias V = vec3h;", "alias M = mat3x2h;"] {
            #expect(throws: ElementShaderSourceError.self) {
                try WGSLToMSL.validateFeatures(partial, features: .shaderF16)
            }
        }
        try WGSLToMSL.validateFeatures("// enable f16;\n/* f16 */ const eighth = 0.125;", features: [])
        try WGSLToMSL.validateFeatures("enable f16; alias H = vec2<f16>;", features: .shaderF16)
    }

    @Test func gradeFunctionsUseTheSameGate() throws {
        let library = "enable f16; fn grade_custom() -> f16 { return 1h; }"
        let source = try WGSLToMSL.translateLibrary(library, requiring: "grade_custom", features: .shaderF16)
        #expect(source.contains("half grade_custom"))
        #expect(throws: ElementShaderSourceError.self) {
            _ = try WGSLToMSL.translateLibrary(library, requiring: "grade_custom", features: [])
        }
    }
}
