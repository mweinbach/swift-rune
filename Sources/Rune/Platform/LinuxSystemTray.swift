#if os(Linux)
import CRuneDesktopServices
import Foundation

final class LinuxSystemTray {
    private let handle: OpaquePointer
    private var currentSpec: TraySpec
    private var menu: DbusMenuModel

    private final class Observer {
        let send: @Sendable (TrayEvent) -> Void
        init(_ send: @escaping @Sendable (TrayEvent) -> Void) { self.send = send }
    }

    init(_ spec: TraySpec, onEvent: @escaping @Sendable (TrayEvent) -> Void) throws {
        menu = DbusMenuModel(items: spec.menu)
        let model = try Self.model(spec, menu: menu)
        let observer = Unmanaged.passRetained(Observer(onEvent)).toOpaque()
        var message = [CChar](repeating: 0, count: 512)
        guard let handle = rune_linux_tray_open(model, observer, { context, item, token in
            guard let context else { return }
            let event: TrayEvent = item.map { .menu(String(cString: $0)) }
                ?? .activate(token: token.map { String(cString: $0) })
            Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue().send(event)
        }, { context in
            if let context { Unmanaged<Observer>.fromOpaque(context).release() }
        }, &message, message.count) else {
            let reason = message.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            throw TrayError.backend(reason)
        }
        self.handle = handle
        self.currentSpec = spec
    }

    deinit { rune_linux_tray_close(handle) }

    func update(_ spec: TraySpec) throws {
        if spec.tooltip != currentSpec.tooltip {
            var previous = currentSpec
            previous.tooltip = spec.tooltip
            if spec == previous {
                guard !spec.tooltip.utf8.contains(0) else {
                    throw TrayError.backend("A tray string contains a NUL character")
                }
                rune_linux_tray_set_tooltip(handle, spec.tooltip)
                currentSpec = spec
                return
            }
        }
        let keepPixels = currentSpec.icon == spec.icon
        var replacement = menu
        replacement.update(spec.menu)
        let model = try Self.model(spec, menu: replacement, keepPixels: keepPixels)
        rune_linux_tray_update(handle, model, keepPixels ? 1 : 0)
        menu = replacement
        currentSpec = spec
    }

    private static func model(_ spec: TraySpec, menu: DbusMenuModel, keepPixels: Bool = false) throws -> OpaquePointer {
        let icon = try spec.icon?.validated()
        // NUL cannot occur in a D-Bus STRING. Reject it before crossing the C string boundary.
        func valid(_ text: String?) -> Bool { text?.utf8.contains(0) != true }
        guard valid(spec.id), valid(spec.title), valid(spec.tooltip), valid(spec.iconName),
              menu.ids.allSatisfy({ id in
                  guard let node = menu.node(id) else { return false }
                  return valid(node.action) && valid(node.label) && valid(node.shortcut?.keyName)
              }) else { throw TrayError.backend("A tray string contains a NUL character") }

        guard let model = rune_linux_tray_spec(spec.id, spec.title, spec.tooltip, spec.iconName, nil, 0, 0)
        else { throw TrayError.backend("Could not create the StatusNotifierItem") }
        rune_linux_tray_options(model, spec.menuOnPrimaryClick ? 1 : 0) { context, status in
            guard let context else { return }
            let observer = Unmanaged<Observer>.fromOpaque(context).takeUnretainedValue()
            observer.send(status == 2 ? .menuOpened : .hostChanged(status == 1))
        }
        if let icon, !keepPixels {
            for strike in icon.bitmaps {
                strike.rgba.withUnsafeBytes {
                    rune_linux_tray_pixmap(model, $0.bindMemory(to: UInt8.self).baseAddress, strike.width, strike.height)
                }
            }
        }
        func appendChildren(of parent: Int32) {
            for serial in menu.children(of: parent) {
                guard let node = menu.node(serial) else { continue }
                let sym = node.shortcut.flatMap { TrayLabelFormatting.dbusMenuShortcut($0).first?.last }
                rune_linux_tray_node(model, serial, parent, node.action,
                                     node.label.map(TrayLabelFormatting.dbusMenuLabel), node.enabled ? 1 : 0,
                                     node.checked.map { $0 ? 1 : 0 } ?? -1, node.shortcut?.mods ?? 0, sym)
                if node.submenu { appendChildren(of: serial) }
            }
        }
        appendChildren(of: 0)
        return model
    }
}
#endif
