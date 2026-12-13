// crates/rune/src/window/handle/tabbing.rs and platform/macos/tabbing.rs
import Foundation
#if os(macOS)
import AppKit
#endif

/// Policy for adding an ordinary macOS window to a native tab group.
public enum MacTabbingMode: Int, Sendable, Equatable, Codable, CaseIterable {
    case automatic = 0
    case preferred = 1
    case disallowed = 2
}

struct TabbingEligibility {
    let isPanel: Bool
    let isTitled: Bool
    let mode: MacTabbingMode?

    var allowsAction: Bool { !isPanel && isTitled && mode != .disallowed }

    func canAdd(_ other: TabbingEligibility, sameWindow: Bool) -> Bool {
        !sameWindow && allowsAction && other.allowsAction
    }
}

#if os(macOS)
@MainActor
enum MacWindowTabbing {
    static func apply(_ options: MacWindowOptions, to window: NSWindow) {
        guard !(window is NSPanel) else { return }
        if let identifier = options.tabbingIdentifier {
            window.tabbingIdentifier = .init(identifier)
        }
        if let mode = options.tabbingMode {
            switch mode {
            case .automatic: window.tabbingMode = .automatic
            case .preferred: window.tabbingMode = .preferred
            case .disallowed: window.tabbingMode = .disallowed
            }
        }
    }

    static func eligibility(_ window: NSWindow) -> TabbingEligibility {
        TabbingEligibility(isPanel: window is NSPanel, isTitled: window.styleMask.contains(.titled),
                           mode: MacTabbingMode(rawValue: Int(window.tabbingMode.rawValue)))
    }

    static func window(_ handle: WindowHandle) -> NSWindow? {
        WindowHandleExtensionStore.shared.tabbingWindow(for: handle)
    }
}
#endif

extension WindowHandle {
    /// Live native tab group. Queries are available on the AppKit thread only.
    public func tabbingIdentifier() -> String? {
        #if os(macOS)
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            guard let window = MacWindowTabbing.window(self), !(window is NSPanel) else { return nil }
            return window.value(forKey: #keyPath(NSWindow.tabbingIdentifier)) as? String
        }
        #else
        return nil
        #endif
    }

    public func tabbingMode() -> MacTabbingMode? {
        #if os(macOS)
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated {
            guard let window = MacWindowTabbing.window(self), !(window is NSPanel) else { return nil }
            return MacWindowTabbing.eligibility(window).mode
        }
        #else
        return nil
        #endif
    }

    /// Adds another live, titled window as a tab above this one.
    @discardableResult
    public func addTabbedWindow(_ other: WindowHandle) -> Bool {
        #if os(macOS)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            guard let host = MacWindowTabbing.window(self), let tab = MacWindowTabbing.window(other),
                  MacWindowTabbing.eligibility(host).canAdd(MacWindowTabbing.eligibility(tab), sameWindow: host === tab)
            else { return false }
            host.addTabbedWindow(tab, ordered: .above)
            return true
        }
        #else
        return false
        #endif
    }

    @discardableResult
    public func mergeAllWindows() -> Bool {
        #if os(macOS)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            guard let window = MacWindowTabbing.window(self),
                  MacWindowTabbing.eligibility(window).allowsAction else { return false }
            window.mergeAllWindows(nil)
            return true
        }
        #else
        return false
        #endif
    }

    @discardableResult
    public func toggleTabBar() -> Bool {
        #if os(macOS)
        guard Thread.isMainThread else { return false }
        return MainActor.assumeIsolated {
            guard let window = MacWindowTabbing.window(self),
                  MacWindowTabbing.eligibility(window).allowsAction else { return false }
            window.toggleTabBar(nil)
            return true
        }
        #else
        return false
        #endif
    }
}
