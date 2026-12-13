// crates/rune/src/render/element_shader/prewarm_pending_tests.rs
import Testing
@testable import Rune

@MainActor
@Suite("Element shader prewarming")
struct ShaderPrewarmTests {
    private let a = ShaderSpec("first")
    private let b = ShaderSpec("second")
    private let c = ShaderSpec("third")

    private func app() -> App<Int> {
        App(title: "Main", size: Vec2(80, 80), state: 0) { _, _ in el().sizeFull() }
    }

    private func child(_ key: String) -> SharedWindowSpec<Int> {
        SharedWindowSpec(key, title: "Secondary", size: Vec2(60, 60)) { _, _ in el() }
    }

    @Test func mergeIsBoundedInContentOrderAndHonorsTheEntryPoint() {
        let variant = ShaderSpec("first", entryPoint: "another")
        let native = ShaderSpec("first", entryPoint: a.entryPoint, language: .msl)
        var batch = dedupPrewarmSpecs([a, b, a, variant, b, native])
        #expect(batch == [a, b, variant, native])
        #expect(!mergePrewarmSpecs(&batch, [a, b, variant]))
        var reads = 0
        let specs = (0..<(maxShaderPipelines * 2)).lazy.map { value in
            reads += 1
            return ShaderSpec("variant-\(value)")
        }
        #expect(mergePrewarmSpecs(&batch, specs))
        #expect(batch.count == maxShaderPipelines)
        #expect(reads == maxShaderPipelines - 4)
        #expect(!mergePrewarmSpecs(&batch, specs))
        #expect(reads == maxShaderPipelines - 4)
        #expect(batch.last == ShaderSpec("variant-\(reads - 1)"))
    }

    @Test func falsePollAndMergedTransactionsDeduplicateOnDrain() {
        let rt = app().poll { _, _, tx in
            tx.prewarmShader(a)
            tx.prewarmShaders([a, b])
            return false
        }.makeRuntime()
        _ = rt.frame(at: 0)
        #expect(rt.takePrewarmShaders() == [a, b])
        #expect(rt.takePrewarmShaders().isEmpty)
        var extra = Tx()
        extra.prewarmShaders([b, a, c])
        rt.update { _, tx in
            tx.prewarmShader(a)
            tx.merge(extra)
            tx.liveOnly()
        }
        rt.update { _, tx in tx.prewarmShader(b) }
        #expect(rt.takePrewarmShaders() == [a, b, c])
        #expect(rt.takePrewarmShaders().isEmpty)
    }

    @Test func windowsAndOverlaysRespectListAndExplicitEmptyOverrides() throws {
        var main = app()
        #expect(main.prewarmShaderSpecs.isEmpty)
        main.sharedWindow(child("before"))
        main.sharedWindow(child("own").prewarmShaders([b, b]))
        main.sharedWindow(child("empty").prewarmShaders([]))
        main = main.prewarmShaders([a, a, b])
        main.sharedWindow(child("after"))
        let primary = main.makeRuntime()
        primary.linkPrimarySharedState(owner: main.handle().shared, waker: primary.waker)
        let registered = main.childWindows.compactMap { ($0.nativeHostEntry as? TypedHostedWindowEntry<Int>)?.spec }
        #expect(registered.map(\.prewarmShaderSpecs) == [[a, b], [b], [], [a, b]])
        #expect(primary.sharedWindowSettings.prewarmShaders == [a, b])
        let secondary = AppWindowSpec.fromApp(main).prewarmShaders([b, b])
        #expect(secondary.windowApp().prewarmShaderSpecs == [b])
        #expect(SharedWindowSettings(secondary).prewarmShaders == [b])

        let panel = OverlaySpec(name: "overlay", size: Vec2(48, 48), makeState: { 1 }) { _, _ in el() }
        for defaults in [OverlayDefaults(from: primary), OverlayDefaults(from: main)] {
            var configs = [ConfiguredOverlay(spec: panel), ConfiguredOverlay(spec: panel.prewarmShaders([c, c])),
                           ConfiguredOverlay(spec: panel).prewarmShaders([])]
            for i in configs.indices { defaults.inherit(&configs[i]) }
            let overlays = configs.map { OverlayHandle(configured: $0, inCanvas: true) }
            #expect(overlays.map { $0.runtime.sharedWindowSettings.prewarmShaders } == [[a, b], [c], []])
            for overlay in overlays { overlay.close() }
        }
    }

    private final class Renderer: ShaderPrewarmHost {
        var batches: [[ShaderSpec]] = []
        var requests: [ShaderSpec] = []
        var prewarmShaders: [ShaderSpec] { batches.last ?? [] }
        func setPrewarmShaders(_ specs: some Sequence<ShaderSpec>) { batches.append(Array(specs)) }
        func prewarmShader(_ spec: ShaderSpec) { requests.append(spec) }
    }

    @Test func attachmentAndRecoveryRetainStaticAndDynamicPipelines() {
        let runtime = app().prewarmShaders([a]).makeRuntime()
        runtime.update { _, tx in tx.prewarmShader(b) }
        runtime.syncPrewarmShaders(nil as Renderer?)
        #expect(runtime.takePrewarmShaders().isEmpty)
        let first = Renderer()
        runtime.syncPrewarmShaders(first)
        runtime.syncPrewarmShaders(first)
        #expect(first.batches == [[a, b]])
        #expect(first.requests.isEmpty)
        runtime.update { _, tx in tx.prewarmShaders([b, b, c]) }
        runtime.syncPrewarmShaders(first)
        #expect(first.batches == [[a, b], [a, b, c]])
        #expect(first.requests == [b, c])
        let recovered = Renderer()
        runtime.syncPrewarmShaders(recovered)
        #expect(recovered.batches == [[a, b, c]])
    }

    @Test func webSendsEachBatchOnceAndReplaysTheRegistryOnContextRestoration() {
        let host = WebAppHost(app: app().prewarmShaders([a, a, b]))
        let session = WebBrowserSession(host)
        #expect(session.takePrewarmShaders(false) == [a, b])
        #expect(session.takePrewarmShaders(false).isEmpty)
        host.runtime.update { _, tx in tx.prewarmShaders([c, c]) }
        #expect(session.takePrewarmShaders(false) == [c])
        #expect(session.takePrewarmShaders(false).isEmpty)
        #expect(session.takePrewarmShaders(true) == [a, b, c])
    }

    @Test func transientRequestCanRunBeyondRetainedCapacity() {
        let full = (0..<maxShaderPipelines).map { ShaderSpec("slot-\($0)") }
        let runtime = app().prewarmShaders(full).makeRuntime()
        let renderer = Renderer()
        runtime.syncPrewarmShaders(renderer)
        runtime.update { _, tx in tx.prewarmShader(a) }
        runtime.syncPrewarmShaders(renderer)
        #expect(renderer.batches == [full])
        #expect(renderer.requests == [a])
    }
}
