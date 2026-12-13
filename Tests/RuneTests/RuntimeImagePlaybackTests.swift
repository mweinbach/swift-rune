// crates/rune/src/runtime/tests/animated_image_pause.rs
import Foundation
import Testing
import RuneMotion
@testable import Rune

@Suite("Window-level raster playback")
struct RuntimeImagePlaybackTests {
    #if !os(WASI)
    private let red: [UInt8] = [255, 0, 0, 255]
    private let green: [UInt8] = [0, 255, 0, 255]
    private let blue: [UInt8] = [0, 0, 255, 255]

    /// A 1 × 1 looping GIF, red, green and blue for 100 ms each.
    private func loadGIF() throws -> CachedImage {
        let data = try #require(Data(base64Encoded:
            "R0lGODlhAQABAJEAAP8AAAD/AAAA/wAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAAAQ" +
            "ABAAACAkQBACH5BAAKAAAALAAAAAABAAEAAAICTAEAIfkEAAoAAAAsAAAAAAEAAQAAAgJUAQA7"))
        let image = ImageCache().load(data)
        let (width, height) = try image.wait().get()
        #expect(width == 1 && height == 1)
        #expect(image.frameCount == 3)
        return image
    }

    private func colors(_ frame: RenderFrame) -> [[UInt8]] {
        frame.instances.filter { $0.params.y == KIND_IMAGE }.map { image in
            let page = Int(image.params.x)
            let atlas = frame.imagePages.indices.contains(page) ? frame.imagePages[page] : frame.images
            let offset = 4 * (Int(image.uv.y) * atlas.width + Int(image.uv.x))
            return Array(atlas.texels[offset..<(offset + 4)])
        }
    }

    private func expectNext<S>(_ runtime: Runtime<S>, _ expected: Double, at source: SourceLocation = #_sourceLocation) throws {
        let next = try #require(runtime.nextWakeDeadline(after: runtime.currentTime), sourceLocation: source)
        #expect(abs(next - expected) < 1e-6, sourceLocation: source)
    }

    @Test func pauseHoldsAtlasAndRebasesMultipleMountsWithoutRebuilding() throws {
        let gif = try loadGIF()
        let runtime = Runtime(state: Optional<Pixels>.none, viewport: Vec2(160, 120), pixelScale: 1) { extra, _ in
            var root: El<Pixels?> = col().sizeFull().child(el().key("a").size(16, 16).pixels(gif.pixels))
            if let extra { root = root.child(el().key("b").size(16, 16).pixels(extra)) }
            return root
        }
        #expect(!runtime.animatedImagesPaused)
        #expect(colors(runtime.renderFrame(at: 0)) == [red])
        try expectNext(runtime, 0.1)
        let greenFrame = runtime.renderFrame(at: 0.12)
        #expect(colors(greenFrame) == [green])
        try expectNext(runtime, 0.2)
        let commits = runtime.commitCount
        runtime.setAnimatedImagesPaused(true)
        runtime.setAnimatedImagesPaused(true)
        #expect(runtime.animatedImagesPaused)
        #expect(runtime.nextWakeDeadline(after: 0.12) == nil)
        var now = 0.12
        for dt in [0.05, 0.2, 5, 60] {
            now += dt
            let held = runtime.renderFrame(at: now)
            #expect(colors(held) == [green])
            #expect(held.imageRevision == greenFrame.imageRevision)
            #expect(held.imagePageRevisions == greenFrame.imagePageRevisions)
            #expect(runtime.nextWakeDeadline(after: now) == nil)
        }
        #expect(runtime.commitCount == commits)
        let other = try loadGIF()
        runtime.update { extra, tx in extra = other.pixels; tx.instant() }
        for dt in [1.0, 3.0] {
            now += dt
            #expect(colors(runtime.renderFrame(at: now)) == [green, red])
            #expect(runtime.nextWakeDeadline(after: now) == nil)
        }
        let beforeResume = runtime.commitCount
        runtime.setAnimatedImagesPaused(false)
        #expect(runtime.isStale)
        #expect(!runtime.hasPendingCommit)
        now += 20
        #expect(colors(runtime.renderFrame(at: now)) == [green, red])
        #expect(!runtime.isStale)
        #expect(runtime.commitCount == beforeResume)
        try expectNext(runtime, now + 0.08)
        #expect(colors(runtime.renderFrame(at: now + 0.07)) == [green, red])
        #expect(colors(runtime.renderFrame(at: now + 0.085)) == [blue, red])
        #expect(colors(runtime.renderFrame(at: now + 0.105)) == [blue, green])
    }

    @Test func focusAndVisibilityPreserveIndependentPollAndLoopWakes() throws {
        struct State { var focused = true, visible = true }
        let gif = try loadGIF()
        let runtime = App(title: "Pause on blur", state: State()) { _, _ in
            col().sizeFull().child(el().key("gif").size(16, 16).pixels(gif.pixels))
        }.onFocus { state, focused, tx in
            state.focused = focused
            tx.setAnimatedImagesPaused(!state.focused || !state.visible)
        }.onVisibility { state, visible, tx in
            state.visible = visible
            tx.setAnimatedImagesPaused(!state.focused || !state.visible)
        }.headlessRuntime(size: Vec2(160, 120))
        runtime.windowFocus(true, at: 0)
        #expect(colors(runtime.renderFrame(at: 0)) == [red])
        runtime.updateIf { _, tx in tx.wakeAfter(0.5); return false }
        _ = runtime.renderFrame(at: 0)
        try expectNext(runtime, 0.1)
        runtime.windowFocus(false, at: 0)
        #expect(runtime.animatedImagesPaused)
        try expectNext(runtime, 0.5)
        #expect(colors(runtime.renderFrame(at: 0.5)) == [red])
        #expect(runtime.nextWakeDeadline(after: 0.5) == nil)
        runtime.setLiveVisible(false)
        runtime.windowFocus(true)
        #expect(runtime.animatedImagesPaused)
        runtime.setLiveVisible(true)
        #expect(!runtime.animatedImagesPaused)
        #expect(colors(runtime.renderFrame(at: 10.5)) == [red])
        try expectNext(runtime, 10.6)
        runtime.activePaintedLoopWake = 10.9
        try expectNext(runtime, 10.6)
        runtime.setAnimatedImagesPaused(true)
        try expectNext(runtime, 10.9)
    }

    @Test func inlineAndExplicitControlsShareWindowPauseButKeepTheirOwnTransport() throws {
        let gif = try loadGIF()
        let playing = AnimationControl(), paused = AnimationControl()
        paused.pause()
        paused.seekFrame(2)
        let first = gif.controlled(playing), second = gif.controlled(paused)
        let icon = InlineIcon.image(gif.pixels).size(12).label("Status")
        #expect(icon == InlineIcon.image(gif.pixels).size(12).label("Status"))
        #expect(icon != InlineIcon.image(first).size(12).label("Status"))
        let runtime = Runtime(state: (), viewport: Vec2(240, 120), pixelScale: 1) { _, _ in
            col().sizeFull()
                .child(text("hi go").key("line").font(TextStyle(size: 14)).inlineIcon(at: 3, icon))
                .child(el().key("playing").size(16, 16).pixels(first))
                .child(el().key("paused").size(16, 16).pixels(second))
        }
        let initial = runtime.renderFrame(at: 0)
        #expect(colors(initial) == [red, red, blue])
        let inline = try #require(initial.instances.first { $0.params.y == KIND_IMAGE })
        #expect(inline.rect.z == 12 && inline.rect.w == 12)
        #expect(colors(runtime.renderFrame(at: 0.1)) == [green, green, blue])
        func pause(_ value: Bool) -> Bool {
            runtime.updateIf { _, tx in tx.setAnimatedImagesPaused(value); return false }
        }
        #expect(pause(true))
        #expect(!pause(true))
        #expect(runtime.nextWakeDeadline(after: 0.1) == nil)
        _ = runtime.renderFrame(at: 5.1)
        #expect(colors(runtime.renderFrame(at: 10.1)) == [green, green, blue])
        #expect(runtime.nextWakeDeadline(after: 10.1) == nil)
        #expect(pause(false))
        #expect(colors(runtime.renderFrame(at: 20.1)) == [green, green, blue])
        try expectNext(runtime, 20.2)
        let blueTime = try #require(runtime.nextWakeDeadline(after: 20.1))
        #expect(colors(runtime.renderFrame(at: blueTime)) == [blue, blue, blue])
        try expectNext(runtime, 20.3)
        let wrapTime = try #require(runtime.nextWakeDeadline(after: blueTime))
        #expect(colors(runtime.renderFrame(at: wrapTime)) == [red, red, blue])
        #expect(!paused.isPlaying)
    }
    #endif

    @Test func hiddenInlineHandleReleasesItsPixelsButKeepsTheAccessibleName() throws {
        weak var held: Pixels?
        let runtime = Runtime(state: (), viewport: Vec2(160, 80)) { _, _ in
            let sample = Pixels.fromRGBA(width: 1, height: 1, rgba: [72, 12, 254, 255])
            held = sample
            return text("hi go").key("line").inlineIcon(at: 3, .image(sample).size(12).label("Status"))
        }
        _ = runtime.frame(at: 0)
        #expect(held != nil)
        let line = try #require(runtime.element(byKey: "line"))
        let index = try #require(runtime.nodeByPath[line.path])
        runtime.frozenSelectionTexts[line.path] = FrozenSelectionText(runtime.flatNodes[index].el)
        runtime.releaseHidden()
        #expect(held == nil)
        let icons = try #require(runtime.frozenSelectionTexts[line.path]?.extra["inlineIcons"] as? [InlineIcon])
        #expect(icons.first?.pixels == nil)
        #expect(icons.first?.label == "Status")
        #expect(runtime.flatNodes[index].el.pillChips.first?.pillPixels == nil)
    }

    @Test func transactionOverridesAndOneShotResumeWithoutMountedImages() {
        var first = Tx(), second = Tx()
        first.setAnimatedImagesPaused(true)
        second.setAnimatedImagesPaused(false)
        first.merge(second)
        #expect(first.animatedImagesPausedRequest == false)
        let runtime = Runtime(state: (), viewport: Vec2(32, 32)) { _, _ in el().sizeFull() }
        _ = runtime.frame(at: 0)
        runtime.setAnimatedImagesPaused(true)
        runtime.setAnimatedImagesPaused(false)
        #expect(runtime.isStale && !runtime.hasPendingCommit)
        _ = runtime.frame(at: 1)
        #expect(!runtime.isStale)
        #expect(runtime.nextWakeDeadline(after: 1) == nil)
        // Swift's existing storage budgets include inline layout and transaction state.
        #expect(MemoryLayout<El<Void>>.stride <= 608)
        #if os(Linux) && arch(x86_64)
        #expect(MemoryLayout<Tx>.stride <= 1048)
        #endif
    }
}
