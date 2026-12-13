#if os(macOS) && canImport(AppKit)
import AppKit
import CRuneAppKit

/// One application may host several Rune windows plus transient overlays.
/// The legacy NSAccessibility selectors are installed on its actual class
/// (beneath any KVO subclass). All callbacks are process-lifetime functions.
enum AppKitAccessibilityActivation {
    static let registry = ApplicationAXRegistry()

    @MainActor static var workspaceActive: Bool { rune_app_ax_workspace_active() != 0 }
    @MainActor private static var installed = false

    /// Check an existing application-level request without initializing the
    /// AX registry or installing NSApplication hooks on the first idle launch.
    @MainActor static var assistiveClientActive: Bool {
        workspaceActive || (installed && registry.isActive)
    }

    @MainActor private static let displayOptions = MacOSDisplayOptionsWatcher {
        registry.receive(.workspaceChanged(active: workspaceActive))
        registry.notifyPinnedWorkspaceChange()
    }

    @MainActor static func install(on application: AnyObject) {
        _ = displayOptions
        installed = true
        rune_app_ax_install(Unmanaged.passUnretained(application).toOpaque(), { raw in
            guard let attribute = ApplicationAXAttribute(rawValue: raw) else { return 0 }
            return AppKitAccessibilityActivation.registry.value(attribute) ? 1 : 0
        }, { raw, enabled, workspace in
            guard let attribute = ApplicationAXAttribute(rawValue: raw) else { return }
            AppKitAccessibilityActivation.registry.receiveFromSystem(
                .set(attribute, enabled: enabled != 0, workspaceActive: workspace != 0))
        })
    }
}
#endif
