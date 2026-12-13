// crates/rune/src/window/handle/tabbing_tests.rs and platform/macos/tabbing_tests.rs
import Foundation
import Testing
@testable import Rune
#if os(macOS)
import AppKit
#endif

@Suite("Native window tabbing")
struct WindowTabbingTests {
    @Test func rawModesAndIndependentOptionsRoundTrip() throws {
        #expect(MacTabbingMode.allCases.map(\.rawValue) == [0, 1, 2])
        #expect(MacTabbingMode(rawValue: -1) == nil)
        #expect(MacTabbingMode(rawValue: 3) == nil)
        let original = MacWindowOptions()
        #expect(!original.hasTabbingConfig)
        let identifier = original.tabbingIdentifier("  com.example.editor \t\n")
        #expect(identifier.hasTabbingConfig && identifier.tabbingIdentifier == "com.example.editor")
        #expect(identifier.tabbingMode == nil)
        let preferred = identifier.tabbingMode(.preferred)
        #expect(preferred.tabbingMode == .preferred && preferred.tabbingIdentifier == identifier.tabbingIdentifier)
        #expect(preferred.tabbingIdentifier("  ").tabbingMode == .preferred)
        #expect(MacWindowOptions(tabbingIdentifier: "\n ").tabbingIdentifier == nil)
        #expect(!identifier.tabbingIdentifier("   ").hasTabbingConfig)
        let json = try JSONEncoder().encode(preferred)
        #expect(try JSONDecoder().decode(MacWindowOptions.self, from: json) == preferred)
        #expect(!original.hasTabbingConfig)
    }

    @Test func bothWindowsMustBeEligibleAndDistinct() {
        let host = TabbingEligibility(isPanel: false, isTitled: true, mode: .automatic)
        #expect(!host.canAdd(host, sameWindow: true))
        for panel in [false, true] {
            for titled in [false, true] {
                for mode: MacTabbingMode? in [nil, .automatic, .preferred, .disallowed] {
                    let tab = TabbingEligibility(isPanel: panel, isTitled: titled, mode: mode)
                    let expected = !panel && titled && mode != .disallowed
                    #expect(tab.allowsAction == expected)
                    #expect(host.canAdd(tab, sameWindow: false) == expected)
                    #expect(tab.canAdd(host, sameWindow: false) == expected)
                }
            }
        }
    }

    @Test func unboundAndPermanentlyClosedHandlesAreInert() {
        let a = WindowHandle(key: "a")
        let b = WindowHandle(key: "b")
        for _ in 0..<2 {
            #expect(a.tabbingIdentifier() == nil)
            #expect(a.tabbingMode() == nil)
            #expect(!a.addTabbedWindow(b))
            #expect(!a.addTabbedWindow(a))
            #expect(!a.mergeAllWindows())
            #expect(!a.toggleTabBar())
            #expect(!a.headlessPending && a.takeExtendedHeadless().isEmpty)
            a.markClosed()
            b.markClosed()
        }
    }

    #if os(macOS)
    @Test @MainActor func liveAppKitOptionsAndUnbinding() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 240, height: 120), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let handle = WindowHandle(key: "document")
        RuneMacWindowConfig.configureWindow(window, options: MacWindowOptions()
            .tabbingIdentifier(" docs ").tabbingMode(.preferred))
        RuneMacWindowConfig.bindExtended(handle: handle, to: window)
        #expect(handle.tabbingIdentifier() == "docs")
        #expect(handle.tabbingMode() == .preferred)
        #expect(!handle.addTabbedWindow(handle))
        window.tabbingMode = .disallowed
        #expect(handle.tabbingMode() == .disallowed)
        #expect(!handle.toggleTabBar() && !handle.mergeAllWindows())
        handle.unbindExtended()
        #expect(handle.tabbingIdentifier() == nil && handle.tabbingMode() == nil)
    }
    #endif
}
