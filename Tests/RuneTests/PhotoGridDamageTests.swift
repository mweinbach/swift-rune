// crates/rune/src/window/surface/damage/scroll_tests.rs
import Testing
@testable import Rune

@Suite("Scrolling image grids during thumbnail uploads")
struct PhotoGridDamageTests {
    typealias F = SIMD4<Float>
    typealias R = SIMD4<UInt32>
    let viewport: (UInt32, UInt32) = (1080, 1920)
    let clip = F(0, 0, 1080, 1920)
    let clear = F(0.04, 0.05, 0.07, 1)

    private func tile(_ rect: F, page: Float = 0, uv: F = [0,0,64,64]) -> RenderInstance {
        .init(rect: rect, fill: F(repeating: 1), params: F(page, KIND_IMAGE, 0, 0), uv: uv, clip: clip)
    }

    enum Content { case photos, placeholders, mixed, crowded }

    private func grid(_ offset: Float, _ content: Content) -> [RenderInstance] {
        var list: [RenderInstance] = []
        if content == .crowded {
            // A bucket with more than 64 candidates must not drown out the
            // unique tiles whose shift can be established without guessing.
            for i in 0..<70 {
                list.append(tile(F(24, Float(120 + 24 * i) - offset, 16, 16)))
            }
            for i in 0..<12 {
                let y: Float = [48, 900, 1720][i / 4]
                let x = Float(24 + i % 4 * 260)
                let uv = F(Float(i % 4 * 128), Float(i / 4 * 128), 128, 128)
                list.append(tile(F(x, y - offset, 252, 120), page: 1, uv: uv))
            }
            return list
        }
        for row in 0..<12 {
            let y = Float(240 * row) - offset
            if y + 240 <= 0 || y >= 1920 { continue }
            for col in 0..<4 {
                let rect = F(Float(24 + col * 260), y + 4, 252, 232)
                let i = row * 4 + col
                if content == .photos {
                    let uv = F(Float(i % 4 * 256), Float(i / 4 % 4 * 256), 256, 256)
                    list.append(tile(rect, page: Float(i / 16), uv: uv))
                } else if content == .mixed && row < 3 {
                    let uv = F(Float((i + 1) % 8 * 64), Float((i + 1) / 8 * 64 + 64), 64, 64)
                    list.append(tile(rect, uv: uv))
                } else {
                    list.append(tile(rect))
                }
            }
        }
        return list
    }

    private func plan(_ content: Content, offset: Float = 48, dirty: [DirtyAtlasRect] = [],
                      inPlace: Bool = true, surfaces: [R] = []) -> FrameImageDamagePlan {
        var tracker = FrameDamage()
        let initial = tracker.plan(instances: grid(0, content), size: viewport, clear: clear,
                                   swap: 1, forceWholeFrames: false, allowScroll: true)
        if case .all = initial {} else { Issue.record("Initial frame did not seed the retained image") }
        return tracker.planWithImages(instances: grid(offset, content), size: viewport,
                                      clear: clear, swap: 1, inPlace: inPlace, forceWholeFrames: false,
                                      dirtyImages: dirty, dirtySurfaces: surfaces, allowScroll: true)
    }

    private func covers(_ draw: [R], _ rect: R) -> Bool {
        draw.contains { $0.x <= rect.x && $0.y <= rect.y && $0.x + $0.z >= rect.z && $0.y + $0.w >= rect.w }
    }

    @Test func imagesVoteWithoutGlyphsOrRectangles() {
        let instances = grid(0, .photos)
        #expect(instances.count >= 8 && instances.allSatisfy { $0.params.y == KIND_IMAGE })
        let proposal = plan(.photos)
        guard case let .scrollBlit(b, draw, present) = proposal.plan else {
            Issue.record("Expected an image-only copy, got \(proposal.plan)")
            return
        }
        #expect(b.isValidFor(viewport) && b.height >= 1600)
        #expect(b.delta() == (0, -48))
        let touched = draw.reduce(0) { $0 + Int($1.z) * Int($1.w) }
        #expect(touched * 100 < 15 * 1080 * 1920)
        #expect(!present.isEmpty)
    }

    @Test func scrollRepairsTheChangedThumbnailInsideTheCopy() {
        let slot: R = [256, 512, 256, 256]
        let photo = DirtyAtlasRect(page: 0, rect: slot, slot: slot)
        let proposal = plan(.photos, dirty: [photo])
        guard case let .scrollBlit(b, draw, _) = proposal.plan else {
            Issue.record("Single dirty thumbnail prevented a copy, got \(proposal.plan)")
            return
        }
        #expect(proposal.firstDirtyImage == 9)
        #expect(b.delta() == (0, -48))
        #expect(covers(draw, [284, 436, 536, 668]))
        let page: R = [0, 0, 1024, 1024]
        let unrelated = plan(.photos, dirty: [.init(page: 7, rect: page, slot: page)])
        #expect(unrelated.firstDirtyImage == nil)
        if case .scrollBlit = unrelated.plan {} else { Issue.record("An unrelated upload blocked a copy") }
    }

    @Test func wideDamageAndUnverifiedAtlasOrSurfaceChangesForceFullFrames() {
        let page: R = [0, 0, 1024, 1024]
        let uploads = [0, 1].map { DirtyAtlasRect(page: $0, rect: page, slot: page) }
        for result in [plan(.photos, dirty: uploads), plan(.photos, inPlace: false),
                       plan(.photos, surfaces: [[64, 32, 192, 128]])] {
            if case .all = result.plan {} else { Issue.record("Unsafe reuse \(result.plan)") }
        }
    }

    @Test func repeatedPlaceholdersDoNotInventAVisibleDisplacement() {
        for content in [Content.placeholders, .crowded] {
            let proposal = plan(content)
            guard case .scrollBlit(let b, _, _) = proposal.plan else {
                Issue.record("Expected a copy, got \(proposal.plan)")
                continue
            }
            #expect(b.delta() == (0, -48))
        }
        let mixed = plan(.mixed, offset: 140)
        switch mixed.plan {
        case .all: break
        case .scrollBlit(let b, let draw, _):
            if b.delta() != (0, -140) {
                // An alternate shift is only equivalent for the placeholders.
                for image in grid(140, .mixed).prefix(12) {
                    if let r = FrameDamage.instanceBounds(image, size: viewport) { #expect(covers(draw, r)) }
                }
            }
        case .part: Issue.record("A 140-pixel mixed scroll cannot be an ordinary small patch")
        }
    }
}
