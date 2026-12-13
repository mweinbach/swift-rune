import Foundation
import Testing
@testable import Rune

@Suite("Linux titlebar placement")
struct LinuxButtonLayoutTests {
    typealias Layout = LinuxTitlebar.ButtonLayout

    @Test func deduplicatesAcrossSidesAndPreservesEdgeOrder() {
        #expect(Layout.fromSides(leading: ["minimize", "minimize", " close "],
                                 trailing: ["close", "maximize"]) ==
                Layout(buttons: [.close, .minimize], leading: true))
        #expect(Layout.parse("minimize:minimize,maximize,close") ==
                Layout(buttons: [.maximize, .close], leading: false))
        #expect(Layout.parse("close,maximize,minimize:") ==
                Layout(buttons: [.minimize, .maximize, .close], leading: true))
        #expect(Layout.parse("menu:minimize,maximize,close") == .default)
        #expect(Layout.parse("close:minimize:maximize") == Layout(buttons: [.close], leading: true))
        for value in [":", ":::", "   ", ",,,:,,,", "unknown,foo:bar,baz"] {
            #expect(Layout.parse(value) == Layout(buttons: [], leading: false))
        }
    }

    @Test func parsesKWinGTKAndSourceOrder() {
        let left = Layout.parse("close,minimize,maximize:")
        let right = Layout.parse(":close")
        #expect(LinuxTitlebar.parseKwinrcButtonLayout("[Another]\nButtonsOnLeft=X") == nil)
        #expect(LinuxTitlebar.parseKwinrcButtonLayout("\u{feff}[org.kde.kdecoration2]\nButtonsOnLeft=M") == .default)
        #expect(LinuxTitlebar.parseKwinrcButtonLayout("[org.kde.kdecoration2]\n ButtonsOnLeft = XIAX\nButtonsOnRight=H") == left)
        #expect(LinuxTitlebar.parseKwinrcButtonLayout("[org.kde.kdecoration2]\nButtonsOnRight=FX") == right)
        #expect(LinuxTitlebar.parseGTKSettingsIniButtonLayout("[theme]\ngtk-decoration-layout=:close") == nil)
        #expect(LinuxTitlebar.parseGTKSettingsIniButtonLayout("[SETTINGS]\nGTK-Decoration-Layout = ':close'") == right)
        #expect(LinuxTitlebar.resolveButtonLayoutFallback(isKde: true, kwinrc: { left },
                gsettings: { Issue.record("KDE must skip GNOME"); return nil }, gtkIni: { right }) == left)
        #expect(LinuxTitlebar.resolveButtonLayoutFallback(isKde: false, kwinrc: { left },
                gsettings: { nil }, gtkIni: { right }) == right)
    }

    @Test func promotionOfSourceAloneDoesNotScheduleAnotherFrame() {
        var slot = LinuxTitlebar.LayoutSlot()
        func record(_ layout: Layout, source: LinuxTitlebar.LayoutSource) -> Bool {
            slot.record(layout, source: source)
        }
        let left = Layout.parse("close:")
        #expect(!record(.default, source: .fallback))
        #expect(!slot.hasPortal)
        #expect(record(left, source: .portalGnome))
        #expect(!record(.default, source: .fallback))
        #expect(slot.hasPortal)
        #expect(!record(left, source: .portalPlacement))
        #expect(!record(.default, source: .portalGnome))
        #expect(slot.layout == left && slot.generation == 1)
        #expect(record(.default, source: .portalPlacement))
        #expect(slot.generation == 2)
    }
}
