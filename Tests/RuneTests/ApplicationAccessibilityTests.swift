import Testing
@testable import Rune

@Suite("macOS application accessibility demand")
struct ApplicationAccessibilityTests {
    @Test func attributesHaveIndependentValuesAndOnlyActivationEdgesFanOut() {
        for first in ApplicationAXAttribute.allCases {
            let second: ApplicationAXAttribute = first == .manual ? .enhanced : .manual
            var mode = ApplicationAXMode.lazy
            #expect(mode.apply(.workspaceChanged(active: true)) == nil)
            #expect(mode.apply(.set(first, enabled: false, workspaceActive: true)) == nil)
            #expect(!mode.isActive)
            #expect(mode.apply(.set(first, enabled: true, workspaceActive: false)) == true)
            #expect(mode.value(first) && !mode.value(second))
            #expect(mode.apply(.set(second, enabled: true, workspaceActive: false)) == nil)
            #expect(mode.value(first) && mode.value(second))
            #expect(mode.apply(.set(first, enabled: false, workspaceActive: false)) == nil)
            #expect(!mode.value(first) && mode.value(second))
            #expect(mode.apply(.workspaceChanged(active: false)) == nil)
            #expect(mode.apply(.set(second, enabled: false, workspaceActive: true)) == nil)
            #expect(mode == .heldByWorkspace)
            #expect(!mode.value(first) && !mode.value(second))
            #expect(mode.apply(.workspaceChanged(active: true)) == nil)
            #expect(mode.apply(.set(first, enabled: true, workspaceActive: false)) == nil)
            #expect(mode.value(first))
            #expect(mode.apply(.set(first, enabled: false, workspaceActive: true)) == nil)
            #expect(mode.apply(.workspaceChanged(active: false)) == false)
            #expect(mode == .lazy)
        }
    }

    @MainActor @Test func existingNewPinnedAndReleasedWindowsHaveIndependentLifetimes() {
        let app = ApplicationAXRegistry()
        var events: [String] = []
        let first = ApplicationAXRegistry.Window { events.append("one \($0)") }
        var second: ApplicationAXRegistry.Window? = .init { events.append("two \($0)") }
        weak let weakSecond = second
        let pinned = ApplicationAXRegistry.Window { events.append("direct \($0)") }
        pinned.pin()
        app.register(first)
        app.register(first)
        app.register(pinned)
        #expect(events.isEmpty)
        app.receive(.set(.manual, enabled: true, workspaceActive: false))
        app.register(second!)
        let overlay = ApplicationAXRegistry.Window { events.append("overlay \($0)") }
        app.register(overlay)
        #expect(events == ["one true", "two true", "overlay true"])
        first.pin()
        second = nil
        #expect(weakSecond == nil)
        app.receive(.set(.manual, enabled: false, workspaceActive: true))
        #expect(app.isActive && !app.value(.manual))
        app.receive(.workspaceChanged(active: false))
        #expect(events == ["one true", "two true", "overlay true", "overlay false"])
        app.receive(.set(.enhanced, enabled: true, workspaceActive: false))
        app.receive(.set(.enhanced, enabled: false, workspaceActive: false))
        #expect(events.suffix(2) == ["overlay true", "overlay false"])
    }

    @MainActor @Test func callbacksMayOpenAnOverlayAndWithdrawDemandDuringDelivery() {
        let app = ApplicationAXRegistry()
        var events: [String] = []
        let overlay = ApplicationAXRegistry.Window { events.append("overlay \($0)") }
        let first = ApplicationAXRegistry.Window { active in
            events.append("one \(active)")
            if active {
                app.register(overlay)
                app.receive(.set(.enhanced, enabled: false, workspaceActive: false))
            }
        }
        let last = ApplicationAXRegistry.Window { events.append("last \($0)") }
        app.register(first)
        app.register(last)
        app.receive(.set(.enhanced, enabled: true, workspaceActive: false))
        #expect(events == ["one true", "overlay true", "one false", "overlay false"])
        #expect(!app.isActive)
    }
}

#if os(macOS) && canImport(CRuneAppKit)
import Foundation
import ObjectiveC
import CRuneAppKit

// Exercise the native selector bridge without modifying NSApplication or the
// registry used by application windows opened by other test suites.
private let fixtureApplicationAX = ApplicationAXRegistry()

private class ApplicationAXProbe: NSObject {
    @objc dynamic var observed = 0
    var writes = [String]()
}

extension ApplicationAccessibilityTests {
    @MainActor @Test func nativeSelectorsSeedForwardAndSurviveKVO() throws {
        let manual = "AXManualAccessibility"
        let enhanced = "AXEnhancedUserInterface"
        let names = NSSelectorFromString("accessibilityAttributeNames")
        let value = NSSelectorFromString("accessibilityAttributeValue:")
        let settable = NSSelectorFromString("accessibilityIsAttributeSettable:")
        let set = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        let baseNames: @convention(block) (AnyObject) -> NSArray = { _ in
            ["AXRole", "AXEnhancedUserInterface"] as NSArray
        }
        let baseGet: @convention(block) (AnyObject, NSString) -> AnyObject = { _, name in
            if name == "AXRole" { return "AXApplication" as NSString }
            return NSNumber(value: name == "AXEnhancedUserInterface")
        }
        let baseWritable: @convention(block) (AnyObject, NSString) -> Bool = { _, name in
            name == "AXEnhancedUserInterface" || name == "AXFrontmost"
        }
        let baseSet: @convention(block) (AnyObject, AnyObject?, NSString) -> Void = { target, _, name in
            (target as? ApplicationAXProbe)?.writes.append(name as String)
        }
        let cls = ApplicationAXProbe.self
        class_addMethod(cls, names, imp_implementationWithBlock(baseNames), "@@:")
        class_addMethod(cls, value, imp_implementationWithBlock(baseGet), "@@:@")
        #if arch(x86_64)
        class_addMethod(cls, settable, imp_implementationWithBlock(baseWritable), "c@:@")
        #else
        class_addMethod(cls, settable, imp_implementationWithBlock(baseWritable), "B@:@")
        #endif
        class_addMethod(cls, set, imp_implementationWithBlock(baseSet), "v@:@@")

        let probe = ApplicationAXProbe()
        let observation = probe.observe(\.observed) { _, _ in }
        defer { observation.invalidate() }
        let observedClass = try #require(object_getClass(probe))
        for _ in 0..<2 {
            rune_app_ax_install(Unmanaged.passUnretained(probe).toOpaque(), { raw in
                guard let attr = ApplicationAXAttribute(rawValue: raw) else { return 0 }
                return fixtureApplicationAX.value(attr) ? 1 : 0
            }, { raw, value, _ in
                guard let attr = ApplicationAXAttribute(rawValue: raw) else { return }
                fixtureApplicationAX.receiveFromSystem(.set(attr, enabled: value != 0, workspaceActive: false))
            })
        }
        #expect(object_getClass(probe) === observedClass)
        let available = probe.perform(names)?.takeUnretainedValue() as? [String]
        #expect(available == ["AXRole", enhanced, manual])
        // An unobserved instance has the same installed methods on its actual class.
        let other = ApplicationAXProbe()
        let otherNames = other.perform(names)?.takeUnretainedValue() as? [String]
        #expect(otherNames == available)
        typealias CanSet = @convention(c) (AnyObject, Selector, NSString) -> Bool
        typealias SetValue = @convention(c) (AnyObject, Selector, AnyObject?, NSString) -> Void
        let canSet = unsafeBitCast(probe.method(for: settable), to: CanSet.self)
        let setValue = unsafeBitCast(probe.method(for: set), to: SetValue.self)
        func read(_ name: String) -> AnyObject? {
            probe.perform(value, with: name as NSString)?.takeUnretainedValue()
        }
        #expect(read("AXRole") as? String == "AXApplication")
        #expect(canSet(probe, settable, manual as NSString))
        #expect(canSet(probe, settable, enhanced as NSString))
        #expect(!canSet(probe, settable, "AXRole"))
        #expect(fixtureApplicationAX.isActive)
        #expect((read(enhanced) as? NSNumber)?.boolValue == true)
        setValue(probe, set, NSObject(), enhanced as NSString)
        #expect(fixtureApplicationAX.value(.enhanced))
        setValue(probe, set, nil, enhanced as NSString)
        #expect(!fixtureApplicationAX.isActive)
        setValue(probe, set, NSNumber(value: true), manual as NSString)
        #expect(fixtureApplicationAX.value(.manual))
        setValue(probe, set, NSNumber(value: false), manual as NSString)
        setValue(probe, set, NSNumber(value: true), "AXFrontmost")
        #expect(!fixtureApplicationAX.isActive)
        #expect(probe.writes == [enhanced, enhanced, "AXFrontmost"])
    }
}
#endif
