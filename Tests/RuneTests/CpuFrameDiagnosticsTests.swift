import Foundation
import Testing
@testable import Rune

@Suite("CPU fallback launch diagnostics")
struct CpuFrameDiagnosticsTests {
    @Test func diagnosticNamesAndEnvironmentGates() {
        let names: [(NeedsGpu, String)] = [
            (.linearBlend, "LinearBlend"), (.nativeSurfaces, "NativeSurface"),
            (.slugText, "SlugText"), (.filteredLayer, "LayerBlur"),
            (.elementShader, "ElementShader"), (.rotatedLayer, "TurnedLayer"),
            (.backdropInLayer, "BackdropBlur"), (.effect, "Effect"),
            (.outlineGlyph, "OutlineGlyph"), (.unknownKind(23), "UnknownKind"),
            (.target, "Target")
        ]
        for (reason, name) in names { #expect(reason.name == name) }
        for gpu: String? in [nil, "", "0", "1", "true"] {
            for perf: String? in [nil, "", "0", "1"] {
                #expect(CpuFirst.needsGpuLogEnabled(gpuLog: gpu, perfWarn: perf)
                    == (gpu == "1" || gpu == "true" || perf == "1"))
            }
        }
    }

    @Test func logDistinguishesFirstPaintHandoverAndPermanentCPUWindows() {
        #expect(CpuFirst.formatNeedsGpuLog(.elementShader, element: "logout/head", firstFrame: true, waitsForGpu: true)
            == #"rune: the first frame needs the GPU (ElementShader, element "logout/head"); it waits for the GPU instead of showing a CPU frame"#)
        #expect(CpuFirst.formatNeedsGpuLog(.filteredLayer, element: "", firstFrame: true, waitsForGpu: true)
            == "rune: the first frame needs the GPU (LayerBlur); it waits for the GPU instead of showing a CPU frame")
        #expect(CpuFirst.formatNeedsGpuLog(.filteredLayer, element: "modal/sheet", firstFrame: false, waitsForGpu: true)
            == #"rune: a frame needs the GPU (LayerBlur, element "modal/sheet"); starting GPU handover"#)
        #expect(CpuFirst.formatNeedsGpuLog(.slugText, element: nil, firstFrame: true, waitsForGpu: false)
            == "rune: the first frame needs the GPU (SlugText); no GPU handover is available on this CPU-only window")
        #expect(CpuFirst.formatNeedsGpuLog(.outlineGlyph, element: "badge/glyph", firstFrame: false, waitsForGpu: false)
            == #"rune: a frame needs the GPU (OutlineGlyph, element "badge/glyph"); holding the previous CPU frame (no GPU handover)"#)
    }

    @Test func notesPreserveTheFirstOwnerAndAreSafeForLineConsumers() {
        let scope = LaunchMarks.testScope()
        defer { scope.end() }
        CpuFirst.recordNeedsGpuMarks(.backdropInLayer, element: "row\"a\\b\nc\t\u{01}☀")
        CpuFirst.recordNeedsGpuMarks(.slugText, element: "row/two")
        let notes = Dictionary(uniqueKeysWithValues: LaunchMarks.notes().map { ($0.name, $0.value) })
        #expect(notes["cpu_first.needs_gpu"] == "BackdropBlur")
        #expect(notes["cpu_first.needs_gpu.element"] == "row'a/b c ☀")
        #expect(LaunchMarks.marks().count { $0.name == "cpu_first.needs_gpu" } == 1)
    }

    @Test func absentFirstElementDoesNotPickALaterUnrelatedLabel() {
        let scope = LaunchMarks.testScope()
        defer { scope.end() }
        CpuFirst.recordNeedsGpuMarks(.slugText, element: nil)
        CpuFirst.recordNeedsGpuMarks(.filteredLayer, element: "later")
        #expect(!LaunchMarks.noted("cpu_first.needs_gpu.element"))
    }

    @Test func realCPUScenesAttributeTheExactLayerOrClosestKeyedAncestor() throws {
        let scope = LaunchMarks.testScope()
        defer { scope.end() }
        let shader = ElementShader("""
        @fragment
        fn fs_main(in: RuneShaderIn) -> @location(0) vec4<f32> {
            return rune_sample_srgb(in.uv);
        }
        """)
        func runtime(_ index: Int) -> Runtime<Int> {
            let rt = Runtime<Int>(state: index, viewport: Vec2(120, 120), pixelScale: 1) { state, _ in
                let body: El<Int>
                switch state {
                case 0:
                    body = el().key("logout").size(96, 96)
                        .child(el().key("head").size(32, 32).bg(.white).shader(shader))
                case 1:
                    body = el().key("card").size(96, 96)
                        .child(el().key("halo").size(32, 32).bg(.white).blur(6))
                case 2:
                    body = el().key("panel").size(96, 96).opacity(0.5)
                        .child(el().size(16, 16).bg(.white))
                        .child(el().key("glass").size(32, 32).backdropBlur(8))
                case 3:
                    body = el().key("toolbar").size(96, 96)
                        .child(el().size(32, 32).bg(.white).blur(6))
                default:
                    body = el().size(32, 32).bg(.white).blur(6)
                }
                return el().sizeFull().child(body)
            }
            rt.setRendererKind(.cpu)
            return rt
        }
        let cases: [(NeedsGpu, String?)] = [
            (.elementShader, "logout/head"), (.filteredLayer, "card/halo"),
            (.backdropInLayer, "panel/glass"), (.filteredLayer, "toolbar"), (.filteredLayer, nil)
        ]
        for (index, expected) in cases.enumerated() {
            let rt = runtime(index)
            let scene = CpuBootScene(frame: rt.renderFrame(at: 0))
            let cause = try #require(scene.needsGpuCause())
            #expect(cause.reason == expected.0)
            #expect(rt.needsGpuElementLabel(cause.reason, instance: cause.instance) == expected.1)
            #expect(rt.needsGpuElementLabel(.linearBlend, instance: nil) == nil)
            #expect(rt.needsGpuElementLabel(.target, instance: Int.max) == nil)
            rt.reportNeedsGpu(cause.reason, scene: scene, firstFrame: true, waitsForGpu: true)
            #expect(rt.cpuPaintOwners?.reported == true)
        }
        #expect(LaunchMarks.notes().contains { $0.name == "cpu_first.needs_gpu.element" && $0.value == "logout/head" })
    }

    @Test func foldedSlotShiftsAndElidedSubtreesCannotClaimALaterOwner() {
        let scope = LaunchMarks.testScope()
        defer { scope.end() }
        let owners = CpuFrameOwners()
        owners.record(NodeId(13), slot: 0, from: 0, to: 1, surface: false)
        owners.record(NodeId(14), slot: 1, from: 1, to: 2, surface: true)
        owners.layerFolded(at: 0)
        #expect(owners.source(.outlineGlyph, instance: 0)?.slot == 1)
        #expect(owners.source(.nativeSurfaces, instance: nil)?.slot == 1)
        owners.truncate(at: 0)
        #expect(owners.source(.outlineGlyph, instance: 0) == nil)
        owners.painted()
        owners.didPresent()
        #expect(owners.presented)
        #expect(LaunchMarks.marks().contains { $0.name == "frame.first.cpu" })
    }
}
