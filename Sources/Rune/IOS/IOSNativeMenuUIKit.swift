#if canImport(UIKit) && os(iOS)
import UIKit

// crates/rune/src/native_menu/ios/{key_input,uikit}.rs
@MainActor
private extension IOSMenuKey {
    var keyInput: String? {
        switch input {
        case .literal(let value): return value
        case .special(let key):
            switch key {
            case .escape: return UIKeyCommand.inputEscape
            case .arrowUp: return UIKeyCommand.inputUpArrow
            case .arrowDown: return UIKeyCommand.inputDownArrow
            case .arrowLeft: return UIKeyCommand.inputLeftArrow
            case .arrowRight: return UIKeyCommand.inputRightArrow
            case .pageUp: return UIKeyCommand.inputPageUp
            case .pageDown: return UIKeyCommand.inputPageDown
            case .home: return UIKeyCommand.inputHome
            case .end: return UIKeyCommand.inputEnd
            case .delete: return UIKeyCommand.inputDelete
            case .f1: return UIKeyCommand.inputF1
            case .f2: return UIKeyCommand.inputF2
            case .f3: return UIKeyCommand.inputF3
            case .f4: return UIKeyCommand.inputF4
            case .f5: return UIKeyCommand.inputF5
            case .f6: return UIKeyCommand.inputF6
            case .f7: return UIKeyCommand.inputF7
            case .f8: return UIKeyCommand.inputF8
            case .f9: return UIKeyCommand.inputF9
            case .f10: return UIKeyCommand.inputF10
            case .f11: return UIKeyCommand.inputF11
            case .f12: return UIKeyCommand.inputF12
            default: return nil
            }
        }
    }
}

#endif

/// UIKit has a single main system menu. Only the front scene may replace it.
@MainActor
enum IOSNativeMenu {
    private(set) static var active = IOSMenuStore()
    private static var nextID: UInt64 = 0
    private static func rebuild() {
        #if canImport(UIKit) && os(iOS)
        UIMenuSystem.main.setNeedsRebuild()
        #endif
    }

    @MainActor
    final class Owner<State> {
        private let shared: AppShared<State>
        private let id: UInt64
        private var revision: UInt64?

        init(_ app: App<State>) {
            shared = app.sharedHandle.shared
            nextID &+= 1
            if nextID == 0 { nextID = 1 }
            id = nextID
            AppMenuBridge.attach(app.menuItems, to: shared, nativeSupported: true)
            update()
        }

        func update(claim: Bool = false) {
            let snapshot = AppMenuBridge.snapshot(for: shared)
            let released = claim && !snapshot.items.isEmpty && active.releaseForClaim(id)
            guard released || snapshot.revision != revision else { return }
            guard active.owner == 0 || active.owner == id else { return }
            let plan = snapshot.items.isEmpty ? nil : IOSMenuPlan(snapshot.items) {
                RuneLabels.shared.label(for: .menu($0))
            }
            let version = snapshot.revision
            let changed = active.sync(id, plan: plan) { [weak shared] key in
                guard let shared else { return }
                _ = AppMenuBridge.fireIfCurrent(id: key, revision: version, for: shared)
            }
            revision = version
            if changed || released { rebuild() }
        }

        isolated deinit {
            if active.clear(id) { rebuild() }
            AppMenuBridge.markRunning(shared, running: false)
        }
    }

}

#if canImport(UIKit) && os(iOS)
extension IOSNativeMenu {
    static let action = NSSelectorFromString("runeMenuCommand:")

    private static func token(_ sender: Any?) -> IOSMenuToken? {
        guard let command = sender as? UICommand, command.action == action,
              let raw = command.propertyList as? String else { return nil }
        return IOSMenuToken.decode(raw)
    }

    static func validate(_ command: UICommand) -> Bool {
        guard let key = token(command) else { return false }
        let flags = active.validate(key)
        command.attributes = .init(rawValue: flags.applying(to: command.attributes.rawValue))
        command.state = flags.checked ? .on : .off
        return true
    }

    static func canPerform(sender: Any?) -> Bool {
        if let command = sender as? UICommand {
            guard let key = token(command) else { return false }
            return active.canPerform(key)
        }
        return active.canPerform(nil)
    }

    static func perform(sender: Any?) {
        guard let key = token(sender), let (send, id) = active.dispatch(key) else { return }
        send(id)
    }

    static func build(_ builder: any UIMenuBuilder) {
        guard builder.system === UIMenuSystem.main, active.owner != 0, !active.plan.isEmpty else { return }
        let snapshot = active.plan
        let version = active.generation

        func entry(_ item: IOSMenuPlan.Entry) -> UIMenuElement? {
            switch item {
            case let .submenu(title, body):
                return UIMenu(title: title, children: sections(body))
            case .command(let index):
                guard let info = snapshot[index] else { return nil }
                let token = IOSMenuToken(generation: version, command: index).encoded
                let command: UICommand
                if let key = info.key, let input = key.keyInput {
                    let shortcut = UIKeyCommand(title: info.title, image: nil, action: action, input: input,
                        modifierFlags: UIKeyModifierFlags(rawValue: key.modifiers), propertyList: token)
                    shortcut.wantsPriorityOverSystemBehavior = info.priority
                    command = shortcut
                } else {
                    command = UICommand(title: info.title, image: nil, action: action, propertyList: token)
                }
                if !info.validation.enabled { command.attributes.insert(.disabled) }
                command.state = info.validation.checked ? .on : .off
                return command
            }
        }
        func sections(_ groups: [[IOSMenuPlan.Entry]]) -> [UIMenuElement] {
            if groups.count <= 1 { return groups.first?.compactMap(entry) ?? [] }
            return groups.map { UIMenu(title: "", options: .displayInline, children: $0.compactMap(entry)) }
        }

        if let about = snapshot.about, let item = entry(about) {
            let replacement = UIMenu(title: "", identifier: .about, options: .displayInline, children: [item])
            if builder.menu(for: .about) != nil { builder.replace(menu: .about, with: replacement) }
            else if builder.menu(for: .application) != nil { builder.insertChild(replacement, atStartOfMenu: .application) }
        }
        if !snapshot.application.isEmpty {
            let menu = UIMenu(title: "", identifier: UIMenu.Identifier("com.rune.menu.application"),
                              options: .displayInline, children: sections(snapshot.application))
            if builder.menu(for: .about) != nil { builder.insertSibling(menu, afterMenu: .about) }
            else if builder.menu(for: .application) != nil { builder.insertChild(menu, atStartOfMenu: .application) }
            else if builder.menu(for: .root) != nil { builder.insertChild(menu, atStartOfMenu: .root) }
        }
        for (i, top) in snapshot.top.enumerated() {
            let id = UIMenu.Identifier(top.systemID ?? "com.rune.menu.top.\(i)")
            if top.systemID != nil, builder.menu(for: id) != nil {
                for (j, group) in top.sections.enumerated() {
                    let sectionID = UIMenu.Identifier("com.rune.menu.inline.\(i).\(j)")
                    let menu = UIMenu(title: "", identifier: sectionID, options: .displayInline,
                                      children: group.compactMap(entry))
                    builder.insertChild(menu, atEndOfMenu: id)
                }
                continue
            }
            let menu = UIMenu(title: top.title, identifier: id, children: sections(top.sections))
            if id == .file {
                if builder.menu(for: .application) != nil { builder.insertSibling(menu, afterMenu: .application) }
                else if builder.menu(for: .edit) != nil { builder.insertSibling(menu, beforeMenu: .edit) }
                else if builder.menu(for: .root) != nil { builder.insertChild(menu, atEndOfMenu: .root) }
            } else if builder.menu(for: .window) != nil {
                builder.insertSibling(menu, beforeMenu: .window)
            } else if builder.menu(for: .help) != nil {
                builder.insertSibling(menu, beforeMenu: .help)
            } else if builder.menu(for: .root) != nil {
                builder.insertChild(menu, atEndOfMenu: .root)
            }
        }
    }
}
#endif
