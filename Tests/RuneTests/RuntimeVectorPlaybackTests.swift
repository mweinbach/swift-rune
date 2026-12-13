// crates/rune/src/runtime/tests/vector_scene.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Vector scenes in mounted windows")
struct RuntimeVectorPlaybackTests {
    private func movingSquare() -> VectorScene {
        let movement = Track<VectorTransform2D>.at(0, VectorTransform2D().translated(.zero))
            .linear(1, VectorTransform2D().translated(Vec2(40, 0)))
        return VectorScene(100, 100).group(VectorGroup().transform(movement)
            .shape(.rect([0, 0, 20, 20]).fillColor(.white)))
    }

    @Test func staticAndFittedCanvasesSubmitTransformedGeometry() throws {
        let scene = movingSquare()
        let plain = Runtime(state: scene, viewport: Vec2(200, 200), pixelScale: 1) { scene, _ in
            canvasVector(scene, 0.5).size(200, 200)
        }
        let source = try #require(plain.renderFrame(at: 0).instances.first)
        // The default canvas maps the scene view box to the full 200-point side.
        #expect(abs(source.rect.x - 40) <= 1)
        #expect(abs(source.rect.z - 40) <= 1)
        let fitted = Runtime(state: scene, viewport: Vec2(400, 200), pixelScale: 1) { scene, _ in
            canvasVectorFit(scene, 0, .contain).size(400, 200)
        }
        let centered = try #require(fitted.renderFrame(at: 0).instances.first)
        #expect(abs(centered.rect.x - 100) <= 1)
        #expect(abs(centered.rect.z - 40) <= 1)
        // Keep vector storage out of each hot element, layout node and Tx.
        #expect(MemoryLayout<El<VectorScene>>.stride <= 608)
        #expect(MemoryLayout<Runtime<VectorScene>.FlatNode>.stride <= 512)
        #if os(Linux) && arch(x86_64)
        #expect(MemoryLayout<Tx>.stride <= 1048)
        #endif
    }

    @Test func syncingALiveCanvasAdvancesOnlyItsShape() throws {
        let live = LiveShape()
        var player = VectorPlayer(movingSquare()).withPlayback(.play().once())
        #expect(player.stepAndSync(0, live: live).changed)
        var builds = 0
        let runtime = Runtime(state: live, viewport: Vec2(100, 100), pixelScale: 1) { live, _ in
            builds += 1
            return canvasLive(live).sizeFull()
        }
        let first = try #require(runtime.renderFrame(at: 0).instances.first)
        let initialBuilds = builds
        #expect(player.stepAndSync(0.5, live: live).changed)
        #expect(runtime.livePending)
        let next = try #require(runtime.renderFrame(at: 0.5).instances.first)
        #expect(abs(next.rect.x - first.rect.x - 20) <= 1)
        #expect(builds == initialBuilds)
        #expect(!player.stepAndSync(0.5, live: live).changed)
        #expect(!runtime.livePending)
    }

    #if !os(WASI)
    @Test func cachedLottieShapesUpdateWhileTheRasterClockIsPaused() throws {
        let cache = LottieCache()
        let bytes = Data(LottieFixtures.movingBox.utf8)
        let first = cache.load(bytes), second = cache.load(bytes)
        #expect(first.id == second.id)
        let animation = try first.wait()
        #expect(try second.wait() === animation)
        let control = try #require(first.control())
        control.step(0)
        let runtime = Runtime(state: control, viewport: Vec2(200, 100), pixelScale: 1) { control, _ in
            lottieFit(control, .contain).key("box").sizeFull()
        }
        let initial = try #require(runtime.renderFrame(at: 0).instances.first)
        let commits = runtime.commitCount
        let element = try #require(runtime.elements().first { $0.key == "box" })
        #expect(element.role == .image && element.label == "Moving Box")
        runtime.setAnimatedImagesPaused(true)
        #expect(control.step(0.5).changed)
        #expect(runtime.livePending)
        let moved = try #require(runtime.renderFrame(at: 0.5).instances.first)
        #expect(moved.rect.x > initial.rect.x + 30)
        let reduced = control.step(0.75, reducedMotion: true)
        #expect(!reduced.advancing && reduced.nextWakeAt == nil)
        let rested = try #require(runtime.renderFrame(at: 0.75).instances.first)
        #expect(abs(rested.rect.x - initial.rect.x) < 1)
        #expect(runtime.commitCount == commits)
        #expect(runtime.nextWakeDeadline(after: 0.75) == nil)
    }
    #endif
}
