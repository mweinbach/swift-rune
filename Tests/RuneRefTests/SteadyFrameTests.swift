import RuneRef
import Testing

@Suite("Reference instruction benchmark scene")
struct SteadyFrameTests {
    @Test func repeatedFrameMatchesTheRustReferenceBytes() {
        let scene = OracleGenerator.seeded(seed: 24, count: 5)
        var frame = OracleFrame(width: scene.width, height: scene.height, provenance: false)
        frame.render(scene)
        frame.render(scene)
        // crates/rune-ref/benches/instructions.rs at 984b42e, after warmup.
        #expect(frame.hash() == "2c88912cae8f936bb8a1be382bb5e8536d24ea9d9a048e940e27e538cb07665b")
    }
}
