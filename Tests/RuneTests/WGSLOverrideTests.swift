import Testing
@testable import Rune

@Suite("WGSL pipeline constants and folded composites")
struct WGSLOverrideTests {
    @Test func defaultAndSuppliedOverridesAcrossHelpersLoopsAndConstantComposites() throws {
        let source = """
        override scale: f32 = 2.0;
        override count: u32 = 4;
        override flip: bool = false;
        const BASE: vec2f = vec2f(0.25, 0.75);

        fn helper(p: vec2f, bias: f32) -> vec2f {
            let offset = vec2f(0.5, 1.5);
            let picked = select(offset.x, offset.y, flip);
            let m = mat2x2f(BASE, vec2f(scale, bias));
            return m * p + vec2f(offset.x + picked + offset.y, bias * scale);
        }

        @fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
            let weights = vec4f(0.1, 0.2, 0.3, 0.4);
            var acc = helper(pos.xy, weights.x + scale);
            for (var i: u32 = 0u; i < count; i++) {
                let step = vec2f(0.125);
                acc += vec2f(step.x + f32(i) * weights.y + step.y, weights.z * scale + step.x);
            }
            let final_v = helper(acc, weights.w);
            return vec4f(final_v, weights.x + weights.w, 1.0);
        }
        """
        let defaults = try WGSLToMSL.translate(source, entryPoint: "fs")
        #expect(defaults.source.contains("constant float scale = 2.0;"))
        #expect(defaults.source.contains("constant uint count = 4;"))
        #expect(defaults.source.contains("constant bool flip = false;"))
        let constants = ["scale": 3.5, "count": 2.0, "flip": 1.0]
        let result = try WGSLToMSL.translate(source, entryPoint: "fs", constants: constants)
        #expect(result.source.contains("constant float scale = 3.5f;"))
        #expect(result.source.contains("constant uint count = 2u;"))
        #expect(result.source.contains("constant bool flip = true;"))
        #expect(result.source.contains("helper(rune_env, acc, weights.w)"))
        #expect(result.source.contains("float2x2(BASE"))
        #expect(!result.source.contains("override"))
        #expect(result.entryArguments == ["in.pos"])
    }

    @Test func reducedComputeAndFragmentLetBoundVectorsRetainAllUses() throws {
        let compute = """
        override o: u32 = 0;
        @compute @workgroup_size(1) fn f() {
            var x = o;
            let v = vec2u(0);
            _ = v.x + x + v.x;
        }
        """
        let result = try WGSLToMSL.translate(compute, entryPoint: "f", constants: ["o": 7])
        #expect(result.source.contains("constant uint o = 7u;"))
        #expect(result.source.contains("v.x+x+v.x"))
        let fragment = """
        override linear_target: bool = false;
        @fragment fn fs(@builtin(position) pos: vec4f) -> @location(0) vec4f {
            let er = vec2f(0.148, 0.208);
            let top = -er.y + (1.0 - pos.z) * 1.65 * er.y;
            return vec4f(vec2f(top), select(0.0, 1.0, linear_target), 1.0);
        }
        """
        for value in [Double.zero, 1] {
            let text = try WGSLToMSL.resolvingOverrides(fragment, constants: ["linear_target": value])
            #expect(text.contains("const linear_target: bool = \(value != 0);"))
            let msl = try WGSLToMSL.translate(text, entryPoint: "fs")
            #expect(msl.source.contains("linear_target"))
            var gl = try WGSLToGLSL(text)
            let glsl = try gl.translate(entryPoint: "fs")
            #expect(glsl.contains("wg_linear_target"))
            #expect(glsl.contains(value == 0 ? "false" : "true"))
        }
    }

    @Test func storageIndexAndFoldedCompositeExpressionsSurviveSpecialization() throws {
        let cases = [
            "let a = array(vec2f(1.0), vec2f(2.0)); o[0] = vec4f(a[0], k, k);",
            "o[0] = vec4f(vec4f(1.0, k, 2.0, 3.0)[0]);",
            "let v = vec2f(3.0, 5.0); let a = v.x; let b = v.y; o[0] = vec4f(a + b + k);"
        ]
        for body in cases {
            let main = """
            @group(0) @binding(0) var<storage, read_write> o: array<vec4f>;
            @compute @workgroup_size(1) fn main() { \(body) }
            """
            let shader = "override k: f32 = 1.0;\n" + main
            let defaults = try WGSLToMSL.resolvingOverrides(shader)
            let custom = try WGSLToMSL.resolvingOverrides(shader, constants: ["k": 2.5])
            #expect(defaults == "const k: f32 = 1.0;\n" + main)
            #expect(custom == "const k: f32 = 2.5f;\n" + main)
            #expect(try WGSLToMSL.resolvingOverrides(custom, constants: ["k": 4]) == custom)
        }
    }

    @Test func numericIDsAndConversionsMatchPipelineConstantRules() throws {
        let shader = """
        // λ: override ignored: i32 = 9;
        alias Scale = f32;
        @id(0x1fu) override strength: Scale;
        override count: u32 = 2u;
        override negative: i32 = -3;
        override blend = true;
        override independent: f32 = strength * 0.5;
        /* not an override */ fn preserve() -> bool { return blend; }
        """
        let result = try WGSLToMSL.resolvingOverrides(shader, constants: [
            "strength": 42, "31": 1.5, "count": 5.8, "negative": -4.9, "blend": .nan
        ])
        #expect(result.contains("const strength: Scale = 1.5f;"))
        #expect(result.contains("const count: u32 = 5u;"))
        #expect(result.contains("const negative: i32 = -4i;"))
        #expect(result.contains("const blend = false;"))
        #expect(result.contains("const independent: f32 = strength * 0.5;"))
        #expect(result.hasPrefix("// λ: override ignored: i32 = 9;"))
        #expect(result.hasSuffix("/* not an override */ fn preserve() -> bool { return blend; }"))
        #expect(throws: ElementShaderSourceError.self) {
            try WGSLToMSL.resolvingOverrides(shader, constants: ["strength": 99])
        }
        for value in [-1, 4294967296, Double.nan, Double.infinity] {
            #expect(throws: ElementShaderSourceError.self) {
                try WGSLToMSL.resolvingOverrides("override count: u32;", constants: ["count": value])
            }
        }
        for bad in ["@id(65536) override x: f32 = 0.0;", "@id(2) override x: f32 = 0.0; @id(2) override y = 1u;",
                    "override x: vec2f = vec2f(1.0);", "override x: u32 = ;", "override", "override a: f32"] {
            #expect(throws: ElementShaderSourceError.self) { try WGSLToMSL.resolvingOverrides(bad) }
        }
    }

    @Test func f16RoundsDirectlyWithSubnormalsAndOverflowChecked() throws {
        func resolve(_ x: Double) throws -> String {
            try WGSLToMSL.resolvingOverrides("enable f16; override h: f16;", constants: ["h": x])
        }
        #expect(try resolve(0).hasSuffix("0.0h;"))
        #expect(try resolve(0x1p-25).hasSuffix("0.0h;"))
        #expect(try resolve(1.00048828125).hasSuffix("1.0h;"))
        #expect(try resolve(1.00048828125001).contains("1.0009766h;"))
        #expect(try resolve(65519).contains("65504.0h;"))
        #expect(throws: ElementShaderSourceError.self) { try resolve(65520) }
        #expect(throws: ElementShaderSourceError.self) { try resolve(.infinity) }
    }
}
