// SPDX-License-Identifier: MIT
import Testing
@testable import Rune

@MainActor @Suite struct OverlayConfigurationTests {
    private func panel() -> OverlaySpec<Int> {
        OverlaySpec(name: "configuration", size: Vec2(80, 34), makeState: { 0 }) { _, _ in
            el().sizeFull()
        }
    }

    private func app() -> App<Int> {
        App(title: "Parent", size: Vec2(400, 300), state: 0) { _, _ in el().sizeFull() }
            .inWindowPopupMenus()
            .fontSmoothing(.off)
            .wheelCurve(.fastStart)
            .wheelLine(56)
            .wheelGlide(false)
            .trackpadMomentum(false)
            .prewarmEffects([.layers, .backdrop])
            .poll { n, _, _ in n += 1; return false }
    }

    @Test func inheritedResourcesIncludeScriptFallbacksAndOnlyTypeMatchingPoll() {
        FontFamiliesRegistry.withFamilies(sans: "Root sans", mono: "Root mono") {
            let owner = app().families(["Child sans", "Child mono"])
                .emojiFamily("Child emoji")
                .scriptFallback("Grek", "LocalGreek, OtherGreek")
            let defaults = OverlayDefaults(from: owner)
            var config = ConfiguredOverlay(spec: panel())
            defaults.inherit(&config)
            let child = OverlayHandle(configured: config, inCanvas: true)
            #expect(config.poll != nil)
            #expect(child.runtime.fontFamilies.sans == "Child sans")
            #expect(child.runtime.fontFamilies.mono == "Child mono")
            #expect(child.runtime.emojiFamily == "Child emoji")
            #expect(child.runtime.textSystem.scriptFallback("Grek") == ["LocalGreek", "OtherGreek"])
            #expect(child.runtime.sharedWindowSettings.prewarm == [.layers, .backdrop])
            #expect(child.runtime.inWindowPopupMenus())
            #expect(child.runtime.fontSmoothing == .off)
            #expect(child.runtime.wheelCurve == .fastStart)
            #expect(child.runtime.wheelLine == 56)
            #expect(!child.runtime.wheelGlideEnabled)
            #expect(!child.runtime.trackpadMomentum)
            child.show()
            _ = child.present(at: 1)
            #expect(child.runtime.state > 0)

            var otherType = ConfiguredOverlay(spec: OverlaySpec(
                name: "other", size: Vec2(80, 25), makeState: { "text" }
            ) { _, _ in el().sizeFull() })
            defaults.inherit(&otherType)
            #expect(otherType.poll == nil)
        }
    }

    @Test func anExplicitFalseAndAChildPollOverrideTheParentIncludingDeferredBuilders() {
        let parent = app().makeRuntime()
        let defaults = OverlayDefaults(from: parent)
        var configured = panel().inWindowPopupMenus(false)
            .poll { value, _, _ in value = 42; return false }
            .fontSmoothing(.on).wheelLine(40).trackpadMomentum(true)
            .keymap(Keymap().bind("ctrl+k", "debug"))
        defaults.inherit(&configured)
        let child = OverlayHandle(configured: configured, inCanvas: true)
        #expect(!child.runtime.inWindowPopupMenus())
        #expect(child.runtime.fontSmoothing == .on)
        #expect(child.runtime.wheelLine == 40)
        #expect(child.runtime.trackpadMomentum)
        #expect(child.runtime.keymap() != nil)
        child.show()
        _ = child.present(at: 1)
        #expect(child.runtime.state == 42)
    }

    @Test func settingsComposeBeforeAndAfterCreationHooks() {
        let spec = panel().edge(.bottom).margin(7).align(.start).inset(8).interactive()
        let configured = spec.onCreated { _ in }.edge(.right).inset(13).interactive(false)
            .options(OverlayOptions()).windowBackdrop(.blur)
            .outsideAllOutputs().outsideHoleFrame(.overlay)
            .mediaKeys().frameLatency(10).maxNativeMaterials(400)
        #expect(spec.edge == .bottom)
        #expect(spec.options.interactive)
        #expect(configured.spec.edge == .right)
        #expect(configured.spec.margin == 7)
        #expect(configured.spec.align == .start)
        #expect(configured.spec.inset == 13)
        #expect(!configured.options.interactive)
        #expect(configured.options.windowBackdrop == .blur)
        #expect(configured.options.outsideAllOutputs)
        #expect(configured.options.outsideHoleFrame == .overlay)
        #expect(configured.options.mediaKeys)
        #expect(configured.options.frameLatency == 2)
        #expect(configured.options.maxNativeMaterials == 64)
    }
}

extension OverlayConfigurationTests {
    @Test func settingsReachTheRuntimeOnceAndKeepTheSurfaceTransparent() {
        let handle = OverlayHandle(configured: panel().windowBackdrop(.blur), inCanvas: true)
        let bars = SystemScrollBars(bars: .always, scrollerOverlay: false, jumpToClick: true)
        let accent = SystemAccent(lightAccent: .srgb(1, 0, 0), darkAccent: .srgb(0, 1, 0))
        let dark = !handle.runtime.systemDark
        let appearance = OverlayAppearance(dark: dark, bars: bars, accent: accent, highContrast: true)
        #expect(handle.applySystemAppearance(appearance))
        #expect(!handle.applySystemAppearance(appearance))
        #expect(handle.systemDark == dark && handle.runtime.systemDark == dark)
        #expect(handle.systemScrollBars == bars && handle.runtime.systemScrollBars() == .always)
        #expect(!handle.runtime.systemScrollerOverlay() && handle.runtime.systemScrollerJumps())
        #expect(handle.runtime.systemIncreasedContrast())
        #expect(handle.runtime.systemAccent() == accent)
        #expect(handle.runtime.transparent())
        handle.close()
        #expect(!handle.applySystemAppearance(.init(dark: !dark)))
    }

    @Test func lastRequestSurvivesHostRecreationAndNeverClaimsAnUnsupportedMaterial() {
        let handle = OverlayHandle(configured: panel().windowBackdrop(.blur), inCanvas: true)
        #expect(handle.requestedOverlayBackdrop() == .blur)
        handle.updateTx { _, tx in tx.setWindowBackdrop(.acrylic) }
        #expect(handle.requestedOverlayBackdrop() == .acrylic)
        #expect(handle.requestedOverlayBackdrop() == .acrylic)
        handle.updateTx { _, tx in tx.setWindowBackdrop(.mica) }
        handle.setWindowBackdrop(.none)
        #expect(handle.requestedOverlayBackdrop() == .none)
        handle.setWindowBackdrop(.blur)
        #expect(handle.requestedOverlayBackdrop() == .blur)
        #expect(handle.runtime.windowBackdrop() == .none)
        #expect(!handle.runtime.windowBackdropSupported(.blur))
    }
}
