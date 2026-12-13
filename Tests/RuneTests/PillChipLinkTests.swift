import Foundation
import Testing
@testable import Rune

@MainActor
@Suite("Full-chip link hit geometry")
struct PillChipLinkTests {
    struct Model {
        var hover: String?
        var rect: [Float]?
        var clicks = [String]()
    }

    @Test func hoverOnLeadingImageRestylesTheChipAndClickActivatesIt() throws {
        let logo = Pixels.fromRGBA(width: 1, height: 1, rgba: [255, 90, 50, 255])
        let bg = Color(r: 0.1, g: 0.2, b: 0.3, a: 1)
        let hover = Color(r: 0.3, g: 0.4, b: 0.5, a: 1)
        let style = PillStyle.default.bg(bg).ring(.white).padX(8).radius(99)
        let link = TextLink(5..<11, id: "plugin:gmail", hover: LinkPaint(background: hover))
        let rt = Runtime(state: Model(), viewport: Vec2(360, 120), pixelScale: 2) { _, _ in
            text("open @Gmail now").w(300).key("result").pillWithImage(5..<11, style, logo).link(link)
                .onLink { state, id, _ in state.clicks.append(id) }
                .onLinkHover { state, id, rect, _ in state.hover = id; state.rect = rect }
        }
        let first = rt.frameSnapshot(at: 0).snapshot
        let chip = try #require(first.fills("pill").first)
        let image = try #require(first.commands.compactMap { command -> PaintImage? in
            if case .image(let placed) = command { return placed }
            return nil
        }.first)
        let point = Vec2(image.rect.x + image.rect.z * 0.5, image.rect.y + image.rect.w * 0.5)
        #expect(abs(chip.shape.radii.x - chip.shape.rect.w * 0.5) < 0.5)
        #expect(chip.color == bg)
        rt.pointerMove(to: point, at: 0.01)
        let hovered = rt.frameSnapshot(at: 0.02).snapshot
        #expect(rt.state.hover == "plugin:gmail")
        let rect = try #require(rt.state.rect)
        #expect(rect[0] <= image.rect.x + 0.5)
        #expect(rect[0] + rect[2] >= chip.shape.rect.x + chip.shape.rect.z - 0.5)
        #expect(hovered.fills("pill").first?.color == hover)
        #expect(hovered.fills("highlight").isEmpty)
        rt.pointerDown(at: point, at: 0.03)
        rt.pointerUp(at: point, at: 0.04)
        #expect(rt.state.clicks == ["plugin:gmail"])
        rt.pointerMove(to: Vec2(340, 110), at: 0.05)
        #expect(rt.frameSnapshot(at: 0.06).snapshot.fills("pill").first?.color == bg)
    }
}
