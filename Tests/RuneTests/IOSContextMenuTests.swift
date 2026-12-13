import Testing
@testable import Rune

@Suite("iOS context menus")
struct IOSContextMenuTests {
    private var menu: PopupMenu {
        PopupMenu().separator().separator()
            .item(.init(id: "delete", title: "Delete", checked: true, symbolName: " trash \n").destructive())
            .separator().separator()
            .submenu("No actions", PopupMenu().separator())
            .submenu("More", PopupMenu()
                .item("first", "First", symbolName: "  ")
                .submenu("Nested", PopupMenu().item("second", "Second")), enabled: false)
            .separator()
    }

    @Test func trimSectionsSymbolsAndCascadeDisabledSubmenus() throws {
        let plan = try #require(IOSContextMenu(path: "/row", menu: menu, rect: [0, 0, 80, 30], radius: 6))
        #expect(plan.sections == [
            [.action(0)],
            [.submenu(title: "More", enabled: false, sections: [
                [.action(1), .submenu(title: "Nested", enabled: false, sections: [[.action(2)]])]
            ])]
        ])
        #expect(plan.actions.map(\.enabled) == [true, false, false])
        #expect(plan.actions.map(\.symbol) == ["trash", nil, nil])
        #expect(plan.actions[0].destructive && plan.actions[0].checked)
        #expect(IOSContextMenu(path: "/", menu: .init().separator(), rect: [1, 1, 1, 1], radius: 0) == nil)
    }

    @Test func previewClipsToTheAttachedViewAndRejectsInvalidCoordinates() throws {
        typealias Preview = IOSContextMenu.Preview
        let preview = try #require(Preview([-3, 4, 20, 30], radius: 25))
        #expect(preview.radius == 10)
        #expect(preview.clipped(to: Vec2(12, 14)) == Preview([0, 4, 12, 10], radius: 5))
        #expect(preview.clipped(to: Vec2(30, 3)) == nil)
        #expect(preview.clipped(to: Vec2(.infinity, 100)) == nil)
        #expect(Preview([0, .nan, 10, 10], radius: 1) == nil)
        #expect(Preview([0, 10, 0, 10], radius: 1) == nil)
        #expect(Preview([0, 0, 4, 4], radius: .nan)?.radius == 0)
    }

    @Test func rejectStaleDisabledAndRepeatedActionsButKeepPreviewThroughDismissal() throws {
        var registry = IOSContextMenu.Registry()
        let plan = try #require(IOSContextMenu(path: "/key", menu: menu, rect: [0, 0, 20, 20], radius: 0))
        let token = registry.begin(plan)
        let first = registry.generation
        #expect(registry.preview(for: token) == plan.preview)
        let replacement = registry.begin(plan)
        let generation = registry.generation
        for invalid in ["", "rune-ctx:", "rune-ctx:0", "rune-ctx:-1", "x:1", token] {
            #expect(registry.preview(for: invalid) == nil)
        }
        for (step, command) in [(first, 0), (generation, 1), (generation, 2), (generation, -1), (generation, 3)] {
            let event = registry.resolve(command, generation: step)
            #expect(event == nil)
        }
        let action = registry.resolve(0, generation: generation)
        #expect(action?.path == "/key" && action?.action == "delete")
        let duplicate = registry.resolve(0, generation: generation)
        #expect(duplicate == nil)
        #expect(registry.preview(for: replacement) == plan.preview)
        registry.clear()
        #expect(registry.preview(for: replacement) == nil)
    }

    @Test func runtimeDispatchUsesTheTargetPathOnce() throws {
        let runtime = Runtime(state: [String](), viewport: Vec2(200, 120)) { _, _ in
            el().key("row").size(100, 60).systemContextMenu({ _ in
                PopupMenu().item("remove", "Remove", destructive: true)
            }, onAction: { state, key, _ in state.append(key) })
        }
        _ = runtime.frame(at: 0)
        let target = try #require(runtime.systemContextMenuAtWindow(5, 5))
        let plan = try #require(IOSContextMenu(path: target.path, menu: target.menu, rect: target.rect, radius: target.cornerRadius))
        #expect(target.key == "row" && plan.actions[0].destructive)
        var registry = IOSContextMenu.Registry()
        _ = registry.begin(plan)
        let entry = registry.resolve(0, generation: registry.generation)
        let resolved = try #require(entry)
        let invoked = runtime.invokeSystemContextMenuAction(resolved.path, actionID: resolved.action)
        #expect(invoked)
        _ = runtime.frame(at: 0.1)
        #expect(runtime.state == ["remove"])
    }
}
