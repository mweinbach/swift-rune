import Foundation

/// The subset of AppKit navigation equivalents whose initial key event must also repeat.
internal struct MenuRepeat: Sendable {
    private(set) var trackingDepth = 0

    mutating func track(_ began: Bool) {
        if began {
            if trackingDepth < Int.max { trackingDepth += 1 }
        } else if trackingDepth > 0 {
            trackingDepth -= 1
        }
    }

    private static let flags = MenuKeyEquivalent.shiftMask | MenuKeyEquivalent.controlMask
        | MenuKeyEquivalent.optionMask | MenuKeyEquivalent.commandMask

    func candidate(_ chars: String?, modifiers: UInt, repeated: Bool, modal: Bool) -> MenuKeyEquivalent? {
        guard repeated, trackingDepth == 0, !modal, var key = chars else { return nil }
        if key == "\u{19}" { key = "\t" }
        switch key {
        case "\t", "\u{f700}", "\u{f701}", "\u{f702}", "\u{f703}", "\u{f729}", "\u{f72b}", "\u{f72c}", "\u{f72d}":
            return MenuKeyEquivalent(key: key, modifierMask: modifiers & Self.flags)
        default: return nil
        }
    }

    static func matches(_ candidate: MenuKeyEquivalent, key: String, modifiers: UInt, userOverride: String?) -> Bool {
        (userOverride ?? "").isEmpty && candidate.key == key && candidate.modifierMask == modifiers & flags
    }
}

#if os(macOS)
import AppKit

/// NSMenu normally dispatches only the first navigation equivalent. Repeats take the same
/// keys-first route before AppKit, except during menu tracking or a modal session.
@MainActor
internal final class MenuRepeatMonitor {
    private var token: Any?
    private var observers: [NSObjectProtocol] = []
    private var state = MenuRepeat()
    private var items: [NSMenuItem] = []

    init?(roots: [NSMenuItem]) {
        for item in roots { collect(item) }
        guard !items.isEmpty else { return nil }
        token = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            nonisolated(unsafe) let local = event
            let forwarded = MainActor.assumeIsolated { self?.forward(local) == true }
            return forwarded ? nil : event
        }
        guard token != nil else { return nil }
        for (name, begin) in [(NSMenu.didBeginTrackingNotification, true), (NSMenu.didEndTrackingNotification, false)] {
            let observer = NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                guard Thread.isMainThread else { return }
                MainActor.assumeIsolated { self?.state.track(begin) }
            }
            observers.append(observer)
        }
    }

    isolated deinit {
        if let token { NSEvent.removeMonitor(token) }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
    }

    private func collect(_ item: NSMenuItem) {
        guard available(item) else { return }
        if let submenu = item.submenu {
            for child in submenu.items { collect(child) }
        } else if let target = item.target as? RuneNativeMenuTarget, target.keysFirst && target.isEnabledFlag {
            items.append(item)
        }
    }

    private func available(_ item: NSMenuItem) -> Bool {
        guard item.isEnabled, !item.isHidden else { return false }
        var level = item.menu
        while let menu = level, let parent = menu.supermenu {
            guard let owner = parent.items.first(where: { $0.submenu === menu }),
                  owner.isEnabled, !owner.isHidden else { return false }
            level = parent
        }
        return true
    }

    private func forward(_ event: NSEvent) -> Bool {
        guard let key = state.candidate(event.charactersIgnoringModifiers, modifiers: event.modifierFlags.rawValue,
                                        repeated: event.isARepeat, modal: NSApp.modalWindow != nil) else { return false }
        for item in items {
            guard MenuRepeat.matches(key, key: item.keyEquivalent, modifiers: item.keyEquivalentModifierMask.rawValue,
                                     userOverride: item.userKeyEquivalent),
                  available(item), let target = item.target as? RuneNativeMenuTarget else { continue }
            return target.forwardRepeat(event)
        }
        return false
    }
}
#endif
