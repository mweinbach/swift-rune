import Foundation
import Testing
@testable import Rune

private final class TrayEvents: @unchecked Sendable {
    private let lock = NSLock()
    private var log: [TrayEvent] = []
    func append(_ event: TrayEvent) { lock.withLock { log.append(event) } }
    var events: [TrayEvent] { lock.withLock { log } }
}

@Suite("Tray callback lifetime and file dispatch")
struct TrayCallbackTests {
    @Test func dropsRequireNonemptyResultsAndCallbackPanicsStayWithinOneEvent() {
        let model = TraySpec(id: "docs", title: "Documents")
        #expect(!model.acceptFileDrops)
        #expect(model.acceptFileDrops().acceptFileDrops)
        #expect(!model.acceptFileDrops().acceptFileDrops(false).acceptFileDrops)
        let log = TrayEvents()
        let tray = SystemTray(spec: model.acceptFileDrops()) { event in
            log.append(event)
            if case .filesDropped = event { runePanic("drop callback rejected the operation") }
        }
        let files = TrayFileDrop.files(["file:///tmp/document", "file:///tmp/second"])
        let outer = PanicSink()
        PanicScope.$current.withValue(outer) {
            tray.simulateEvent(.filesDropped([]))
            tray.simulateEvent(.filesDropped(files))
            tray.simulateEvent(.activate(token: nil))
        }
        #expect(!outer.hasPanic)
        #expect(log.events == [.filesDropped(files), .activate(token: nil)])
    }

    @Test func repeatedHostTransitionsAreCoalescedWithoutSuppressingNewMenuCallbacks() {
        let log = TrayEvents()
        let tray = SystemTray(spec: TraySpec(id: "test", title: "")) { event in
            log.append(event)
            if event == .menu("error") { runePanic("menu callback failed") }
        }
        for shown in [true, true, false, false, true] { tray.simulateEvent(.hostChanged(shown)) }
        tray.simulateEvent(.menu("error"))
        tray.simulateEvent(.menuOpened)
        tray.simulateEvent(.menu("ok"))
        #expect(log.events == [.hostChanged(true), .hostChanged(false), .hostChanged(true),
                               .menu("error"), .menuOpened, .menu("ok")])
    }
}

#if os(macOS)
import AppKit

@MainActor private final class TrayLifetime {
    var tray: SystemTray?
    var target: SystemTray.TrayTarget?
    var callbacks: [TrayEvent] = []
}

@MainActor
@Suite("AppKit tray button and menus", .serialized,
       .enabled(ProcessInfo.processInfo.environment["RUNE_TEST_NATIVE_WINDOWS"] == "1"))
struct AppKitTrayCallbackTests {
    private func buildMenu() throws -> [TrayItem] {
        let shortcut = try ParsedShortcut.parseOn("mod+shift+o", platform: .mac)
        let check = try ParsedShortcut.parseOn("ctrl+alt+p", platform: .mac)
        return [
            .submenu("Recent", [
                TrayItem.action(id: "doc", label: "Document").keyEquivalent(shortcut), .separator,
                .submenu("More", [TrayItem.check(id: "pin", label: "Pin", checked: true).keyEquivalent(check)])
            ]),
            TrayItem.submenu("Locked", [.action(id: "secret", label: "Secret")]).enabled(false),
            .action(id: "ordinary", label: "Plain")
        ]
    }

    @Test func nestedMenuItemsKeepShortcutsAndClearAllTargets() throws {
        _ = NSApplication.shared
        let log = TrayEvents()
        let tray = SystemTray(spec: TraySpec(id: "t", title: "")) { log.append($0) }
        let target = SystemTray.TrayTarget(owner: tray)
        let menu = NSMenu()
        tray.fillMacOSMenu(menu, items: try buildMenu(), target: target)
        let recent = try #require(menu.items.first?.submenu)
        #expect(recent.items[1].isSeparatorItem)
        let item = recent.items[0]
        #expect(item.keyEquivalent == "o")
        #expect(item.keyEquivalentModifierMask == [.command, .shift])
        let pin = try #require(recent.items[2].submenu?.items.first)
        #expect(pin.state == .on)
        #expect(pin.keyEquivalent == "p")
        #expect(pin.keyEquivalentModifierMask == [.control, .option])
        let disabled = try #require(menu.items[1].submenu?.items.first)
        #expect(!disabled.isEnabled)
        target.onMenuItem(item)
        target.onMenuItem(pin)
        target.onMenuItem(disabled)
        #expect(log.events == [.menu("doc"), .menu("pin")])
        SystemTray.TrayTarget.clearTargets(in: menu)
        for button in [pin, item, menu.items[2]] {
            #expect(button.target == nil)
            #expect(button.action == nil)
        }
        var deep = TrayItem.action(id: "end", label: "Leaf")
        for _ in 0..<80 { deep = .submenu("Branch", [deep]) }
        let bounded = NSMenu()
        tray.fillMacOSMenu(bounded, items: [deep], target: target)
        var cursor = bounded
        var count = 0
        while let next = cursor.items.first?.submenu { count += 1; cursor = next }
        #expect(count <= 17)
        #expect(cursor.items.isEmpty)
    }

    @Test func callbackCanDropTheButtonOrMenuAndCannotEnterTheSameMenuTwice() {
        _ = NSApplication.shared
        for action in [TrayEvent.menu("clicked"), .activate(token: nil), .menuOpened] {
            let life = TrayLifetime()
            life.tray = SystemTray(spec: TraySpec(id: "lifetime", title: "")) { [weak life] event in
                MainActor.assumeIsolated {
                    guard let life else { return }
                    life.callbacks.append(event)
                    if event == .menuOpened && life.callbacks.count == 1 { life.target?.click(.showMenu) }
                    weak var retained = life.target
                    life.target = nil
                    life.tray = nil
                    #expect(retained != nil)
                }
            }
            life.target = life.tray.map { SystemTray.TrayTarget(owner: $0) }
            weak var released = life.target
            if action == .menuOpened { life.target?.click(.showMenu) }
            else if case .activate = action { life.target?.click(.activate) }
            else {
                let button = NSMenuItem(title: "click", action: nil, keyEquivalent: "")
                button.representedObject = "clicked"
                life.target?.onMenuItem(button)
            }
            #expect(life.callbacks == [action])
            #expect(released == nil)
        }
    }

    @Test func attachedMenuRefillsHighlightSurvivesAndDropsStayOptIn() throws {
        _ = NSApplication.shared
        let log = TrayEvents()
        var spec = TraySpec(id: "swift-rune-native-fixture", title: "Test", tooltip: "Tooltip",
                            menu: try buildMenu(), menuOnPrimaryClick: true)
        let tray = SystemTray(spec: spec) { log.append($0) }
        try tray.showNative().get()
        defer { tray.removeNative() }
        let target = try #require(tray.trayTarget)
        let status = try #require(tray.statusItem)
        #expect(status.button?.toolTip == "Tooltip")
        #expect(target.dropView == nil)
        let attached = try #require(target.attachedMenu)
        #expect(status.menu === attached)
        tray.setHighlighted(true)
        tray.setTitle("Updated")
        tray.setMenu([.action(id: "new", label: "New")])
        target.menuNeedsUpdate(attached)
        #expect(log.events == [.menuOpened])
        #expect(attached.items.count == 1 && attached.items.first?.title == "New")
        #expect(tray.isHighlighted)
        #expect(status.button?.title == "Updated")
        spec = tray.spec.acceptFileDrops()
        tray.update(spec)
        let layer = try #require(target.dropView)
        #expect(layer.superview === status.button)
        #expect(layer.hitTest(.zero) == nil)
        #expect(layer.registeredDraggedTypes.contains(.fileURL))
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        _ = board.setString("file:///tmp/first", forType: .fileURL)
        #expect(!layer.performDrop(board, mask: .move))
        #expect(layer.offer(board, mask: [.generic, .copy]).0 == .copy)
        #expect(layer.performDrop(board, mask: .copy))
        #expect(log.events.last == .filesDropped([URL(fileURLWithPath: "/tmp/first", isDirectory: false)]))
        board.clearContents()
        _ = board.setString("file://remote-host/a", forType: .fileURL)
        #expect(!layer.performDrop(board, mask: .copy))
        tray.update(spec.acceptFileDrops(false).menuOnPrimaryClick(false))
        #expect(layer.superview == nil)
        #expect(layer.registeredDraggedTypes.isEmpty)
        #expect(status.menu == nil && attached.delegate == nil)
        #expect(attached.items.first?.action == nil)
        target.click(.activate)
        #expect(log.events.last == .activate(token: nil))
        tray.removeNative()
        #expect(status.button?.target == nil)
    }

    @Test func statusImagePreservesAllPixelSizesAndTemplateMetadata() throws {
        let icon = TrayIcon.rgba(1, 1, [255, 120, 80, 128])
            .withRGBA(2, 2, Data(repeating: 255, count: 16)).pointSize(15, 12).template()
        let image = try #require(SystemTray.makeMacOSImage(from: icon, thickness: 22, description: "Open"))
        #expect(image.isTemplate)
        #expect(image.accessibilityDescription == "Open")
        #expect(image.size == NSSize(width: 15, height: 12))
        #expect(image.representations.map(\.pixelsWide).sorted() == [1, 2])
        let rep = try #require(image.representations.first(where: { $0.pixelsWide == 1 }) as? NSBitmapImageRep)
        let pixels = try #require(rep.bitmapData)
        #expect(Array(UnsafeBufferPointer(start: pixels, count: 4)) == [128, 60, 40, 128])
    }
}
#endif
