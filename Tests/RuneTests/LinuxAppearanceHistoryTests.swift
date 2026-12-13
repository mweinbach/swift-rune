#if os(Linux)
import CRuneLinux
import Foundation
import Testing
@testable import Rune

struct LinuxAppearanceHistoryTests {
    private final class History: @unchecked Sendable {
        private let lock = NSLock()
        private let changed = DispatchSemaphore(value: 0)
        private var values: [Appearance] = []

        func append(_ value: Appearance) {
            lock.withLock { values.append(value) }
            changed.signal()
        }

        func check(_ expected: [Appearance]) throws {
            for _ in expected {
                try #require(changed.wait(timeout: .now() + 3) == .success)
            }
            #expect(lock.withLock { values } == expected)
        }
    }

    @Test func savedPreferencesSurviveUntilEachAnswerArrives() throws {
        try PreferencesLeftToApp.withOverride(false) {
            let cache = LinuxSystemSettings.Cache()
            let history = History()
            let saved = Appearance(dark: true, reducedMotion: true)
            cache.install(saved) { [weak cache] answer in
                // An app can safely read preferences inside its persistence hook.
                _ = cache?.current
                history.append(answer)
            }
            var desktop = LinuxSystemSettings()
            desktop.scheme = false
            desktop.textScale = 1.25
            let pending = cache.receive(desktop, portal: 0, ready: false)
            #expect(pending.scheme == true)
            #expect(pending.reducedMotion)
            #expect(pending.textScale == 1.25)

            let motion = UInt32(RUNE_SETTING_MOTION)
            let partial = cache.receive(desktop, portal: motion, ready: false)
            #expect(partial.scheme == true)
            #expect(!partial.reducedMotion)
            _ = cache.receive(desktop, portal: motion, ready: false)
            _ = cache.receive(desktop, portal: 0, ready: true)
            _ = cache.receive(desktop, portal: 0, ready: true)
            desktop.reducedMotion = true
            _ = cache.receive(desktop, portal: motion, ready: true)
            try history.check([Appearance(dark: true), Appearance(dark: false),
                               Appearance(dark: false, reducedMotion: true)])
        }
    }

    @Test func laterWindowsAndSeedsCannotRewindAnsweredSettings() throws {
        try PreferencesLeftToApp.withOverride(false) {
            let cache = LinuxSystemSettings.Cache()
            let history = History()
            var desktop = LinuxSystemSettings()
            desktop.scheme = true
            desktop.reducedMotion = true
            let saved = Appearance(dark: true, reducedMotion: true)
            cache.install(saved, keep: history.append)
            _ = cache.receive(desktop, portal: 0, ready: true)
            let pending = cache.receive(LinuxSystemSettings(), portal: 0, ready: false)
            #expect(pending.scheme == true)
            #expect(pending.reducedMotion)
            desktop.scheme = nil
            _ = cache.receive(desktop, portal: 0, ready: true)
            try history.check([Appearance(dark: nil, reducedMotion: true)])
            cache.install(Appearance(dark: false), keep: history.append)
            #expect(cache.current.scheme == nil)
            #expect(cache.current.reducedMotion)
        }
    }

    @Test func firstRunReportsResolvedFallbackAndRespectsAppOwnership() throws {
        let cache = LinuxSystemSettings.Cache()
        let history = History()
        var desktop = LinuxSystemSettings()
        desktop.scheme = true
        PreferencesLeftToApp.withOverride(true) {
            cache.install(Appearance(dark: true), keep: history.append)
            #expect(cache.current.scheme == nil)
            #expect(cache.receive(desktop, portal: 0, ready: true) == LinuxSystemSettings())
        }
        try PreferencesLeftToApp.withOverride(false) {
            cache.install(nil, keep: history.append)
            _ = cache.receive(desktop, portal: 0, ready: false)
            desktop.scheme = nil
            _ = cache.receive(desktop, portal: 0, ready: true)
            desktop.scheme = false
            _ = cache.receive(desktop, portal: UInt32(RUNE_SETTING_SCHEME), ready: true)
            try history.check([Appearance(), Appearance(dark: false)])
        }
    }
}
#endif
