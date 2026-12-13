import Testing
import Rune
@testable import RuneKit

@Suite("Kit control sizing, motion and direction")
struct KitControlSyncTests {
    @Test func loaderPacesRotation() {
        #expect(Loader<Void>.loopSpec.kind == .rotationPaced(fps: 30))
    }

    @Test func selectSizesToLabels() throws {
        func width(_ label: String) throws -> Float {
            let rt = Runtime(state: (), viewport: Vec2(650, 320), reducedMotion: true) { _, cx in
                var layer: [El<Void>] = []
                let trigger = Select<Void>("choice", options: ["One", label])
                    .current("One").width(120).open(true)
                    .build(kit: .neutral(dark: true), layer: &layer, cx: cx)
                return RuneKit.root(col().sizeFull().child(trigger), layer)
            }
            rt.frame(at: 0)
            rt.frame(at: 0.2)
            return try #require(rt.element(byKey: "choice-content")).rect[2]
        }
        let short = try width("Two")
        let long = try width("A significantly longer label")
        #expect(short == 160)
        #expect(long > short)
        #expect(long <= 368)
    }

    @Test func normalizedSidebarCommands() {
        // A logical command already carries the primary key. Some hosts also
        // set Command, Control, or both in the physical modifier flags.
        for mods in [Mods(shift: true), Mods(shift: true, cmd: true), Mods(shift: true, ctrl: true),
                     Mods(shift: true, ctrl: true, cmd: true)] {
            #expect(isSidebarToggle(.command("b"), mods: mods, macOS: false))
        }
        #expect(!isSidebarToggle(.command("b"), mods: Mods(shift: true, ctrl: true), macOS: true))
        #expect(!isSidebarToggle(.command("b"), mods: Mods(shift: true, cmd: true, logo: true), macOS: false))
        #expect(!isSidebarToggle(.command("b"), mods: Mods(shift: true, alt: true), macOS: false))
        #expect(!isSidebarToggle(.text("B"), mods: Mods(shift: true), macOS: false))
        #expect(!isSidebarToggle(.text("B"), mods: Mods(shift: true, cmd: true), macOS: false))
        #expect(isSidebarToggle(.command("s"), mods: Mods(ctrl: true), macOS: true))
        #expect(!isSidebarToggle(.command("s"), mods: Mods(ctrl: true), macOS: false))
    }

    @Test func rtlGripFollowsPointer() throws {
        struct Pane { var sidebar = PaneState(width: 220).range(140, 360) }
        let rt = Runtime(state: Pane(), viewport: Vec2(800, 400)) { state, _ in
            SplitView<Pane>(key: "sv") { _ in col().sizeFull() }
                .sidebar(\.sidebar, current: state.sidebar) { _ in col().sizeFull() }
                .paneMotion(.instant).build(state, kit: .neutral(dark: false)).dir(.rtl)
        }
        rt.frame(at: 0)
        let grip = try #require(rt.element(byKey: "sv-sidebar-grip")).rect
        let start = Vec2(grip[0] + grip[2] / 2, grip[1] + grip[3] / 2)
        let end = Vec2(start.x - 60, start.y)
        rt.pointerDown(at: start, at: 0.05)
        rt.pointerMove(to: end, at: 0.06)
        rt.pointerUp(at: end, at: 0.07)
        #expect(rt.state.sidebar.width == 280)
    }
}
