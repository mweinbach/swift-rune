import Testing
@testable import Rune
@testable import RuneKit

@MainActor
@Suite("Bidirectional tab labels")
struct TabStripDirectionTests {
    struct App {
        var active: String
        var rtl: Bool
    }

    private func mount(_ active: String, rtl: Bool) -> Runtime<App> {
        Runtime(state: App(active: active, rtl: rtl), viewport: Vec2(420, 120), pixelScale: 1) { app, _ in
            let kit = Kit.neutral(dark: true)
            func badge() -> El<App> {
                el().size(16, 16).rounded(3).bg(kit.c.bgAccent).center()
                    .child(text("L").font(kit.ty.smallMedium).color(kit.c.textBase))
            }
            let items: [StripTabItem<App>] = [
                StripTabItem(id: "latin", title: "README-long-latin-title-that-reaches-the-fade.md").avatar(badge()),
                StripTabItem(id: "arabic", title: "مرحبا بالعالم في شريط التبويبات الطويل جدا").avatar(badge()),
                StripTabItem(id: "myanmar", title: "ကျွန်တော်မြန်မာဘာသာစကား ព្រះរាជាណាចក្រកម្ពុជា (Myanmar)").avatar(badge())
            ]
            let strip = TabStrip<App>(key: "tabs", orientation: .horizontal)
                .tabs(items).viewportWidth(420).active(app.active)
                .onClose { _, _, _ in }.build(app, kit: kit)
            return col().w(420).h(40).dir(app.rtl ? .rtl : .ltr).child(strip)
        }
    }

    private func frame(_ runtime: Runtime<App>, at now: Double = 0) -> RenderFrame {
        runtime.frame(at: now)
        runtime.settleAll()
        return runtime.renderFrame(at: now + 1 / 60)
    }

    private func info(_ runtime: Runtime<App>, _ key: String) throws -> ElementInfo {
        try #require(runtime.elements().first { $0.key == key && !$0.exiting }, "Missing \(key)")
    }

    private func glyphs(in info: ElementInfo, frame: RenderFrame) -> [RenderInstance] {
        let r = info.rect
        return frame.instances.filter { instance in
            guard instance.params.y == KIND_GLYPH else { return false }
            let cx = instance.rect.x + instance.rect.z / 2
            let cy = instance.rect.y + instance.rect.w / 2
            return cx >= r[0] - 1 && cx <= r[0] + r[2] + 1 && cy >= r[1] - 1 && cy <= r[1] + r[3] + 1
        }.sorted { $0.rect.x < $1.rect.x }
    }

    private func checkVerticalClip(_ mark: RenderInstance, _ target: ElementInfo) {
        let clip = mark.clip
        let r = target.rect
        #expect(clip.y < r[1] - 2 && clip.w > r[1] + r[3] + 2, "clip \(clip), title \(r)")
    }

    @Test(arguments: [false, true], ["latin", "arabic", "myanmar"])
    func activeTitleInheritsTrailingSideAndDoesNotHideDiacritics(rtl: Bool, active: String) throws {
        let runtime = mount(active, rtl: rtl)
        let rendered = frame(runtime)
        let avatar = try info(runtime, "tabs-avatar-\(active)")
        let title = try info(runtime, "tabs-title-wrap-\(active)")
        let badge = try #require(glyphs(in: avatar, frame: rendered).first)
        #expect(unpackFade(badge.fade).width == .zero)
        let marks = glyphs(in: title, frame: rendered)
        let first = try #require(marks.first)
        let fade = unpackFade(first.fade).width
        if rtl {
            #expect(avatar.rect[0] >= title.rect[0] + title.rect[2] - 1)
            #expect(fade.x < -1 && fade.z == 0, "RTL fade \(fade)")
        } else {
            #expect(avatar.rect[0] + avatar.rect[2] <= title.rect[0] + 1)
            #expect(fade.x == 0 && fade.z < -1, "LTR fade \(fade)")
        }
        for mark in marks { checkVerticalClip(mark, title) }
    }

    @Test func restingAndHoveredLatinInRtlStayClearOfBadge() throws {
        let runtime = mount("arabic", rtl: true)
        let resting = frame(runtime)
        let title = try info(runtime, "tabs-title-rest-latin")
        let first = try #require(glyphs(in: title, frame: resting).first)
        let restFade = unpackFade(first.fade).width
        #expect(restFade.x > 1 && restFade.z == 0, "RTL rest \(restFade)")
        let tab = try info(runtime, "tabs-tab-latin").rect
        let center = Vec2(tab[0] + tab[2] * 0.5, tab[1] + tab[3] * 0.5)
        runtime.pointerMove(to: center, at: 0.1)
        let hovered = frame(runtime, at: 0.2)
        let overlay = try info(runtime, "tabs-title-hovered-latin")
        let mark = try #require(glyphs(in: overlay, frame: hovered).last)
        let fade = unpackFade(mark.fade).width
        #expect(fade.x < -1 && fade.z == 0, "RTL hover \(fade)")
        checkVerticalClip(mark, overlay)
    }
}
