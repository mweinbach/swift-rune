import Foundation
import Testing
@testable import Rune

@Suite("Portable and native window attributes")
struct WindowOptionSettersTests {
    private var app: App<Int> {
        App("panel", size: Vec2(320, 200), init: { 0 }) { _, _ in text("panel") }
    }

    @Test func nativeAndPortableBuilderOrderDoesNotMatter() {
        let base = WindowOptions(resizeAnchor: .center)
        let first = base.transparent(true).borderless(true).clickThrough(true)
            .alwaysOnTop(true).visible(false).resizable(false)
            .position((-12, 42)).physicalSize((2048, 1080))
            .minSize((350, 200)).maxSize(Vec2(640, 480))
            .inspectDenyInput()
            .macos { $0.shadow(false).showTitle(true) }
            .windows { $0.toolWindow() }
            .resizeEdges(.never).modal(true).transientFor(.x11Window(42))
        let second = base.windows(.default.toolWindow()).resizeEdges(.never)
            .alwaysOnTop(true).visible(false)
            .transientFor(.x11Window(42))
            .macos(MacWindowOptions().shadow(false))
            .minSize(Vec2(350, 200)).maxSize((640, 480))
            .transparent(true).borderless(true).clickThrough(true)
            .inspectDenyInput().resizable(false).modal(true)
            .physicalSize((2048, 1080)).position((-12, 42))
            .macos { $0.showTitle(true) }
        #expect(first == second)
        #expect(first.options.resizeAnchor == .center)
        #expect(first.options.minSize == Vec2(350, 200))
        #expect(first.options.position?.0 == -12)
        #expect(first.options.physicalSize?.1 == 1080)
        #expect(first.isInspectInputDenied())
        #expect(!second.inspectDenyInput(false).isInspectInputDenied())
        #expect(!base.isInspectInputDenied())
        #expect(base.visible && base.resizable && !base.transparent && !base.clickThrough)
    }

    @Test func promotionAndLaterOverridesNeverReapplyStaleNativeSettings() {
        let launch = WindowOptions.launcherPanel()
            .windows { $0.toolWindow() }.resizeEdges(.never)
            .transientFor(.waylandXdgForeign("token")).modal(true)
            .macos { $0.acceptsFirstMouse(false) }
        let panel = app.windowOptions(launch)
        #expect(panel.macosWindowValue.launcher)
        #expect(panel.resizeEdgesValue == .never)
        let spec = AppWindowSpec(app: panel)
            .macosWindow(MacWindowOptions().shadow(false))
            .resizeEdges(.always).modal(false)
        #expect(!spec.macosWindow.launcher)
        #expect(spec.macosWindow.shadow == false)
        #expect(spec.windowsWindow.toolWindow)
        #expect(spec.resizeEdgesValue == .always)
        #expect(!spec.transient.isModal)
        #expect(spec.transient.parent == .waylandXdgForeign("token"))
        let literal = AppWindowSpec(app: app).options(launch)
        #expect(literal.macosWindow.launcher)
        #expect(!literal.macosWindow.effectiveAcceptsFirstMouse)
        #expect(literal.windowsWindow.toolWindow && literal.transient.isModal)
        #expect(!launch.macos { $0.nonactivatingPanel(false) }.native.launcher)
    }

    @Test func fullSizeTitleAndClickPolicySurviveDocumentChanges() throws {
        let ordinary = MacWindowOptions()
        #expect(ordinary.effectiveAcceptsFirstMouse)
        #expect(!ordinary.hidesNativeTitle(fullSizeContent: false))
        #expect(ordinary.hidesNativeTitle(fullSizeContent: true))
        #expect(MacWindowOptions(hidesTitle: true).hidesNativeTitle(fullSizeContent: false))
        let configured = MacWindowOptions(hidesTitle: true).showTitle(true)
            .representedFile("/a").titleFromFile(true)
            .acceptsFirstMouse(false).tabbingIdentifier(" Group ")
        let promoted = AppWindowSpec(app: app.windowOptions(WindowOptions().macos(configured)))
        let amended = promoted.macosWindow.withRuntimeDocument(
            representedFile: .some("/b"), documentEdited: true)
        #expect(amended.showTitle && !amended.hidesNativeTitle(fullSizeContent: true))
        #expect(amended.titleFromFile == true && amended.documentEdited == true)
        #expect(amended.representedFile == "/b" && amended.tabbingIdentifier == "Group")
        #expect(!amended.effectiveAcceptsFirstMouse)
        #expect(amended.representedFile("").representedFile == nil)
        #expect(MacWindowOptions(representedFile: "").representedFile == nil)
        let data = try JSONEncoder().encode(amended)
        #expect(try JSONDecoder().decode(MacWindowOptions.self, from: data) == amended)
        let legacy = try JSONEncoder().encode(ordinary)
        #expect(!String(decoding: legacy, as: UTF8.self).contains("showsFullSizeContentTitle"))
        #expect(try JSONDecoder().decode(MacWindowOptions.self, from: legacy) == ordinary)
    }

    @Test func collectionBehaviorUsesOneSpacePolicyAndRejoinsOffscreenPanels() {
        typealias Behavior = MacCollectionBehavior
        let panel = WindowOptions.launcherPanel().native
        #expect(panel.panelCollectionBehavior == Behavior.launcherPanel)
        #expect(MacWindowOptions().nonactivatingPanel(true).panelCollectionBehavior == Behavior.overlayPanel)
        let both = Behavior.canJoinAllSpaces | Behavior.moveToActiveSpace | Behavior.stationary
        let amended = panel.collectionBehavior(both)
        #expect(amended.windowCollectionBehavior == Behavior.moveToActiveSpace | Behavior.stationary)
        #expect(amended.panelCollectionBehavior == amended.windowCollectionBehavior)
        #expect(Behavior.rejoinSpacesAction(behavior: both, visible: true, onActiveSpace: false) == .orderOut)
        #expect(Behavior.rejoinSpacesAction(behavior: Behavior.overlayPanel, visible: false, onActiveSpace: true) == .resetAllSpaces(orderOut: false))
        #expect(Behavior.rejoinSpacesAction(behavior: Behavior.overlayPanel, visible: true, onActiveSpace: false) == .resetAllSpaces(orderOut: true))
        #expect(Behavior.rejoinSpacesAction(behavior: Behavior.overlayPanel, visible: true, onActiveSpace: true) == .none)
    }
}
