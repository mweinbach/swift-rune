#if os(Linux)
import Foundation
import Testing
import CRuneLinux
@testable import Rune

@Suite("Desktop preference file fallback")
struct LinuxPreferenceFileTests {
    private final class Probe: @unchecked Sendable {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let notified = DispatchSemaphore(value: 0)
        private let lock = NSLock()
        private var count = 0
        var reads: Int { lock.withLock { count } }
        func load() -> Int {
            lock.withLock { count += 1 }
            entered.signal()
            _ = release.wait(timeout: .now() + 10)
            return 17
        }
    }

    @Test func lateReadUsesOneWorkerAndNotifiesWindowsOnce() {
        let cache = DesktopPreferenceRead(initial: 1)
        let probe = Probe()
        #expect(!cache.isStarted)
        #expect(cache.get(wait: 0, read: { probe.load() }, onLate: { probe.notified.signal() }) == 1)
        #expect(probe.entered.wait(timeout: .now() + 5) == .success)
        #expect(cache.get(wait: 5, read: { probe.load() }, onLate: { probe.notified.signal() }) == 1)
        #expect(!cache.lateChanged)
        probe.release.signal()
        #expect(probe.notified.wait(timeout: .now() + 5) == .success)
        #expect(probe.notified.wait(timeout: .now() + 5) == .success)
        #expect(cache.get(read: { probe.load() }, onLate: { probe.notified.signal() }) == 17)
        #expect(cache.current == 17 && cache.lateChanged && probe.reads == 1)
        #expect(probe.notified.wait(timeout: .now()) == .timedOut)
    }

    @Test func fastAnswerIsCachedAndNoIOWhenLeftToApp() {
        let cache = DesktopPreferenceRead(initial: 0)
        PreferencesLeftToApp.withOverride(true) {
            #expect(cache.get(read: { 1 }, onLate: {}) == 0)
            #expect(!cache.isStarted)
            #expect(LinuxPreferenceFiles.load(["XDG_CURRENT_DESKTOP": "KDE", "HOME": "/"]) == LinuxPreferenceFiles())
        }
        #expect(cache.get(wait: 5, read: { 3 }, onLate: { Issue.record("unexpected late callback") }) == 3)
        #expect(cache.get(read: { 4 }, onLate: {}) == 3)
        #expect(!cache.lateChanged)
        PreferencesLeftToApp.withOverride(true) {
            #expect(cache.get(read: { 5 }, onLate: {}) == 0)
        }
    }

    @Test func KDEParsersRespectSectionsAndSignalDisabledValues() {
        #expect(LinuxPreferenceFiles.reducedMotion("[KDE]\nAnimationDurationFactor=0") == true)
        #expect(LinuxPreferenceFiles.reducedMotion("AnimationDurationFactor=0.5") == false)
        #expect(LinuxPreferenceFiles.reducedMotion("AnimationDurationFactor=invalid") == nil)
        #expect(LinuxPreferenceFiles.doubleClick("\u{feff}[KDE]\n DoubleClickInterval = 10") == 50)
        #expect(LinuxPreferenceFiles.doubleClick("[KDE]\nDoubleClickInterval=500000") == 5000)
        #expect(LinuxPreferenceFiles.doubleClick("[KDE]\nDoubleClickInterval=0") == nil)
        #expect(LinuxPreferenceFiles.doubleClick("[Other]\nDoubleClickInterval=300") == nil)
        #expect(LinuxPreferenceFiles.reducedTransparency("[General]\nblurEnabled=false") == nil)
        #expect(LinuxPreferenceFiles.reducedTransparency("\u{feff}[Plugins]\nblurEnabled = FALSE") == true)
        #expect(LinuxPreferenceFiles.reducedTransparency("[Plugins]\n#blurEnabled=0\nblurEnabled=True") == false)
        #expect(LinuxPreferenceFiles.reducedTransparency("[Plugins]\nblurEnabled=maybe") == nil)
        #expect(LinuxPreferenceFiles.reducedTransparency("[Plugins]\nblurEnabled=0\n[Other]\nblurEnabled=true") == true)
    }

    @Test func readsPrivateConfigAndLetsPortalSupersedeFallback() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let gtk = base.appendingPathComponent("gtk-4.0")
        try FileManager.default.createDirectory(at: gtk, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try "[KDE]\nAnimationDurationFactor=0\nDoubleClickInterval=620\nCursorBlinkRate=750"
            .write(to: base.appendingPathComponent("kdeglobals"), atomically: true, encoding: .utf8)
        try "[Plugins]\nblurEnabled=false\n[org.kde.kdecoration2]\nButtonsOnLeft=XI\nButtonsOnRight=H"
            .write(to: base.appendingPathComponent("kwinrc"), atomically: true, encoding: .utf8)
        try "[Settings]\ngtk-decoration-layout=:close\ngtk-application-prefer-dark-theme=1"
            .write(to: gtk.appendingPathComponent("settings.ini"), atomically: true, encoding: .utf8)
        let files = LinuxPreferenceFiles.load([
            "XDG_CONFIG_HOME": base.path, "XDG_CURRENT_DESKTOP": "Session:kDe"
        ])
        #expect(files.kde && files.gtkDark == true && files.animationDisabled == true)
        var settings = RuneLinuxPreferences()
        settings.dark = 0
        settings.doubleClickTime = 300
        settings.cursorBlinkTime = 500
        settings.reducedMotion = 0
        settings.reducedTransparency = 0
        let display = SystemTextScale.LinuxDisplayState()
        let fallback = LinuxSystemSettings(settings, display: display, files: files)
        #expect(fallback.scheme == true && fallback.reducedMotion && fallback.reducedTransparency)
        #expect(fallback.doubleClickInterval == 0.62)
        #expect(fallback.buttonLayout == LinuxTitlebar.ButtonLayout.parse("close,minimize:"))
        #expect(fallback.cursorBlinkTime == 750)
        let overriding = LinuxSystemSettings(settings, display: display, files: files, portal: .max)
        #expect(overriding.scheme == false && !overriding.reducedMotion && !overriding.reducedTransparency)
        #expect(overriding.doubleClickInterval == 0.3 && overriding.cursorBlinkTime == 500)
    }
}
#endif
