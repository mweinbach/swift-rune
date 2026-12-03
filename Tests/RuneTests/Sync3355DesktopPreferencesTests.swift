import Foundation
import Testing
@testable import Rune

/// Upstream a8272d8aa: `leave_preferences_to_app()` (`platform/preferences_tests.rs`,
/// `platform/portal_appearance_tests.rs`).
@Suite("Sync3355 Desktop: leave preferences to the app")
struct Sync3355DesktopPreferencesTests {
    @Test func leavePreferencesToAppIsAPublicFunction() {
        let call: () -> Void = leavePreferencesToApp
        _ = call
        PreferencesLeftToApp.withOverride(true) { #expect(PreferencesLeftToApp.isLeft) }
        PreferencesLeftToApp.withOverride(false) { #expect(!PreferencesLeftToApp.isLeft) }
    }

    /// `leave_preferences_to_app_skips_portal_start_until_desktop_setting`.
    @Test func leavePreferencesToAppSkipsPortalStartUntilDesktopSetting() {
        let watch = PortalWorkerOnce()
        var starts = 0
        PreferencesLeftToApp.withOverride(true) {
            // Event-loop begin and preference first reads must not start the portal worker.
            #expect(!watch.start(forDesktopSetting: false) { starts += 1 })
            #expect(!watch.start(forDesktopSetting: false) { starts += 1 })
            #expect(starts == 0)
            #expect(!watch.isStarted)

            // An explicit desktopSetting watch starts the worker lazily once.
            #expect(watch.start(forDesktopSetting: true) { starts += 1 })
            #expect(starts == 1)
            #expect(watch.isStarted)
            #expect(!watch.start(forDesktopSetting: true) { starts += 1 })
            #expect(starts == 1)
        }

        // Without leavePreferencesToApp(), normal preference startup starts the worker immediately.
        let normal = PortalWorkerOnce()
        var normalStarts = 0
        PreferencesLeftToApp.withOverride(false) {
            #expect(normal.start(forDesktopSetting: false) { normalStarts += 1 })
        }
        #expect(normalStarts == 1)
    }

    /// `portal_rune_keys_are_disabled_when_preferences_left_to_app`.
    @Test func portalRuneKeysAreDisabledWhenPreferencesLeftToApp() {
        typealias K = PortalSettingsKey
        let keys: [(String, String, K)] = [
            (K.appearanceNamespace, K.colorSchemeKey, .colorScheme),
            (K.appearanceNamespace, K.contrastKey, .contrast),
            (K.appearanceNamespace, K.reducedMotionKey, .reducedMotion),
            (K.gnomeInterfaceNamespace, K.enableAnimationsKey, .enableAnimations),
            (K.gnomeInterfaceNamespace, K.textScalingFactorKey, .textScalingFactor),
            (K.gnomeInterfaceNamespace, K.cursorBlinkKey, .cursorBlink),
            (K.gnomeInterfaceNamespace, K.cursorBlinkTimeKey, .cursorBlinkTime),
            (K.mouseNamespace, K.doubleClickKey, .doubleClick),
            (K.wmNamespace, K.buttonLayoutKey, .buttonLayout),
        ]
        for (namespace, key, expected) in keys {
            #expect(K.runeKey(namespace: namespace, key: key, leftToApp: false) == expected)
            #expect(K.runeKey(namespace: namespace, key: key, leftToApp: true) == nil)
        }
        #expect(K.runeKey(namespace: K.gnomeInterfaceNamespace, key: "font-name", leftToApp: false) == nil)
        #expect(K.runeKey(namespace: K.gnomeInterfaceNamespace, key: "font-name", leftToApp: true) == nil)
        // The namespace constants match the portal parser's.
        #expect(K.appearanceNamespace == PortalAppearance.appearanceNamespace)
        #expect(K.colorSchemeKey == PortalAppearance.colorSchemeKey)
    }

    #if os(Linux)
    /// `linux_preference_readers_return_defaults_without_io_when_left_to_app` (caret blink part;
    /// Swift's other Linux readers live in the CRuneLinux appearance observer, which is not opened).
    @Test func linuxPreferenceReadersReturnDefaultsWithoutIOWhenLeftToApp() {
        PreferencesLeftToApp.withOverride(true) {
            #expect(CaretBlink.current() == .default)
        }
    }
    #endif
}
