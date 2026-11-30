import Foundation
import Testing
#if canImport(CoreFoundation)
import CoreFoundation
#endif
@testable import Rune

@Suite("Text display policy & display introspection")
struct TextDisplayPolicyTests {

    // MARK: - Subpixel Layout Rotation & ABI Codes

    @Test("DisplaySubpixelLayout rotation covers all 4 orientations and 4 stripe layouts")
    func subpixelRotationComposition() {
        // ABI codes match GPU shader contract (`radii.x`).
        #expect(DisplaySubpixelLayout.unknown.abiCode == 0)
        #expect(DisplaySubpixelLayout.none.abiCode == 0)
        #expect(DisplaySubpixelLayout.rgb.abiCode == 1)
        #expect(DisplaySubpixelLayout.bgr.abiCode == 2)
        #expect(DisplaySubpixelLayout.vrgb.abiCode == 3)
        #expect(DisplaySubpixelLayout.vbgr.abiCode == 4)

        // 0° identity
        for layout in DisplaySubpixelLayout.allCases {
            #expect(layout.rotated(by: 0) == layout)
            #expect(layout.rotated(by: 360) == layout)
        }

        // 90° clockwise
        #expect(DisplaySubpixelLayout.rgb.rotated(by: 90) == .vrgb)
        #expect(DisplaySubpixelLayout.bgr.rotated(by: 90) == .vbgr)
        #expect(DisplaySubpixelLayout.vrgb.rotated(by: 90) == .bgr)
        #expect(DisplaySubpixelLayout.vbgr.rotated(by: 90) == .rgb)

        // 180°
        #expect(DisplaySubpixelLayout.rgb.rotated(by: 180) == .bgr)
        #expect(DisplaySubpixelLayout.bgr.rotated(by: 180) == .rgb)
        #expect(DisplaySubpixelLayout.vrgb.rotated(by: 180) == .vbgr)
        #expect(DisplaySubpixelLayout.vbgr.rotated(by: 180) == .vrgb)

        // 270° clockwise
        #expect(DisplaySubpixelLayout.rgb.rotated(by: 270) == .vbgr)
        #expect(DisplaySubpixelLayout.bgr.rotated(by: 270) == .vrgb)
        #expect(DisplaySubpixelLayout.vrgb.rotated(by: 270) == .rgb)
        #expect(DisplaySubpixelLayout.vbgr.rotated(by: 270) == .bgr)

        // Cyclic group composition: 90° applied k times equals (90*k)°.
        let stripes: [DisplaySubpixelLayout] = [.rgb, .bgr, .vrgb, .vbgr]
        for layout in stripes {
            let r90 = layout.rotated(by: 90)
            let r180 = r90.rotated(by: 90)
            let r270 = r180.rotated(by: 90)
            let r360 = r270.rotated(by: 90)
            #expect(r180 == layout.rotated(by: 180))
            #expect(r270 == layout.rotated(by: 270))
            #expect(r360 == layout)
        }

        // Non-stripe layouts stay unchanged; non-cardinal stripe rotation yields `.unknown`.
        #expect(DisplaySubpixelLayout.none.rotated(by: 90) == .none)
        #expect(DisplaySubpixelLayout.unknown.rotated(by: 180) == .unknown)
        #expect(DisplaySubpixelLayout.none.rotated(by: 45) == .none)
        #expect(DisplaySubpixelLayout.rgb.rotated(by: 45) == .unknown)
    }

    // MARK: - LCD Filter Kernels

    @Test("LcdFilterMode weights sum to 1.0 and report exact padding and ABI codes")
    func lcdFilterKernels() {
        for mode in LcdFilterMode.allCases {
            let w = mode.weights
            let sum = w.0 + w.1 + w.2 + w.3 + w.4
            #expect(abs(sum - 1.0) < 1e-6)
        }
        #expect(LcdFilterMode.box3.extraPadPx == 0)
        #expect(LcdFilterMode.fir5.extraPadPx == 1)
        #expect(LcdFilterMode.light5.extraPadPx == 1)

        #expect(LcdFilterMode.box3.abiCode == 0)
        #expect(LcdFilterMode.fir5.abiCode == 1)
        #expect(LcdFilterMode.light5.abiCode == 2)

        let fir = LcdFilterMode.fir5.weights
        #expect(abs(fir.0 - 8.0 / 256.0) < 1e-6)
        #expect(abs(fir.1 - 77.0 / 256.0) < 1e-6)
        #expect(abs(fir.2 - 86.0 / 256.0) < 1e-6)
        #expect(abs(fir.3 - 77.0 / 256.0) < 1e-6)
        #expect(abs(fir.4 - 8.0 / 256.0) < 1e-6)

        let light = LcdFilterMode.light5.weights
        #expect(abs(light.0 - 1.0 / 9.0) < 1e-6)
        #expect(abs(light.1 - 2.0 / 9.0) < 1e-6)
        #expect(abs(light.2 - 3.0 / 9.0) < 1e-6)
    }

    // MARK: - OLED & Panel Heuristics

    @Test("DisplayPanelTechnology.infer distinguishes QD-OLED, WOLED, OLED, and conservative LCD/Mini-LED/XDR")
    func oledAndLcdHeuristics() {
        // Explicit OLED subtypes
        let qd = DisplayPanelTechnology.infer(friendlyName: "Alienware AW3423DWF QD-OLED")
        #expect(qd == .qdOled && qd.isOLED)
        #expect(DisplayPanelTechnology.infer(friendlyName: "MSI MPG 321URX QDOLED") == .qdOled)

        let woled = DisplayPanelTechnology.infer(friendlyName: "LG UltraGear 27GS95QE WOLED")
        #expect(woled == .woled && woled.isOLED)
        #expect(DisplayPanelTechnology.infer(friendlyName: "ASUS ROG Swift W-OLED") == .woled)

        let oled = DisplayPanelTechnology.infer(friendlyName: "Samsung Odyssey OLED G8")
        #expect(oled == .oled && oled.isOLED)
        #expect(DisplayPanelTechnology.infer(friendlyName: "ASUS Zenbook AMOLED") == .oled)

        // Conservative LCD / Mini-LED / XDR classification even with low min luminance & high EDR
        #expect(DisplayPanelTechnology.infer(
            friendlyName: "Built-in Liquid Retina XDR Display",
            minLuminanceNits: 0.001,
            isBuiltIn: true,
            edrHeadroom: 16.0
        ) == .lcd)
        #expect(DisplayPanelTechnology.infer(
            friendlyName: "Pro Display XDR",
            minLuminanceNits: 0.001,
            isBuiltIn: false,
            edrHeadroom: 16.0
        ) == .lcd)
        #expect(DisplayPanelTechnology.infer(
            friendlyName: "ASUS ROG Swift PG32UQX Mini-LED",
            minLuminanceNits: 0.0005,
            isBuiltIn: false
        ) == .lcd)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Dell UltraSharp U2723QE IPS") == .lcd)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Color LCD") == .lcd)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Studio Display") == .lcd)
        #expect(!DisplayPanelTechnology.lcd.isOLED)
        #expect(!DisplayPanelTechnology.unknown.isOLED)

        // External display with OLED-grade minLuminanceNits (<= 0.005)
        #expect(DisplayPanelTechnology.infer(
            friendlyName: "Generic PnP Monitor",
            minLuminanceNits: 0.0005,
            isBuiltIn: false
        ) == .oled)

        // Built-in panel with high EDR headroom and no OLED name stays conservative (`.unknown`, not `.oled`)
        #expect(DisplayPanelTechnology.infer(
            friendlyName: nil,
            minLuminanceNits: 0.001,
            isBuiltIn: true,
            edrHeadroom: 16.0
        ) == .unknown)

        // Standard Windows SDR fallback luminance (0.5 nits) must NOT misclassify as `.lcd` or `.oled`
        #expect(DisplayPanelTechnology.infer(
            friendlyName: "Generic PnP Monitor",
            minLuminanceNits: 0.5,
            isBuiltIn: false
        ) == .unknown)
    }

    // MARK: - Resolution Precedence & Gating

    @Test("Precedence follows explicit policy > environment > display > safe headless fallback")
    func resolutionPrecedence() {
        let lcdDisplay = DisplayRenderingInfo(
            scale: 1.0,
            subpixelLayout: .rgb,
            panelTechnology: .lcd,
            osClearTypeEnabled: true,
            osTextGamma: 1.8,
            osEnhancedContrast: 0.5
        )
        let env: [String: String] = [
            "RUNE_TEXT_SUBPIXEL": "bgr",
            "RUNE_TEXT_PANEL": "woled",
            "RUNE_TEXT_LCD_FILTER": "light5",
        ]

        // 1. Explicit policy beats env and display.
        let fromPolicy = TextDisplayPolicy.resolve(
            display: lcdDisplay,
            policy: TextDisplayPolicy(
                subpixelLayout: .vrgb,
                panel: .lcd,
                lcdFilter: .box3,
                gammaOverride: 2.2,
                contrastOverride: 0.75
            ),
            environment: env,
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(fromPolicy.effectiveSubpixel == .vrgb)
        #expect(fromPolicy.effectivePanel == .lcd)
        #expect(fromPolicy.lcdFilter == .box3)
        #expect(!fromPolicy.oledMode)
        #expect(fromPolicy.osTextGamma == 2.2)
        #expect(fromPolicy.osEnhancedContrast == 0.75)

        // 2. Environment beats display when policy is `.auto` / `nil`.
        let fromEnv = TextDisplayPolicy.resolve(
            display: lcdDisplay,
            policy: .default,
            environment: env,
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(fromEnv.effectiveSubpixel == .bgr)
        #expect(fromEnv.effectivePanel == .woled)
        #expect(fromEnv.oledMode)
        #expect(fromEnv.lcdFilter == .light5)
        #expect(fromEnv.osTextGamma == 1.8)
        #expect(fromEnv.osEnhancedContrast == 0.5)

        // 3. Display OS detection used when policy is `.auto` and env is empty; real display LCD defaults to `.fir5`.
        let fromDisplay = TextDisplayPolicy.resolve(
            display: lcdDisplay,
            policy: .default,
            environment: [:],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(fromDisplay.effectiveSubpixel == .rgb)
        #expect(fromDisplay.effectivePanel == .lcd)
        #expect(fromDisplay.lcdFilter == .fir5)
        #expect(!fromDisplay.oledMode)
        #expect(!fromDisplay.stemDarkeningEnabled)
        #expect(!fromDisplay.halationCompensationEnabled)

        // Explicit policy `.none` beats env `RUNE_TEXT_SUBPIXEL=bgr` and RGB display.
        let explicitNoneBeatsEnv = TextDisplayPolicy.resolve(
            display: lcdDisplay,
            policy: TextDisplayPolicy(subpixelLayout: .none),
            environment: ["RUNE_TEXT_SUBPIXEL": "rgb"],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(explicitNoneBeatsEnv.effectiveSubpixel == .none)

        // Env `RUNE_TEXT_SUBPIXEL=off` beats RGB display in auto mode.
        let envOffBeatsDisplay = TextDisplayPolicy.resolve(
            display: lcdDisplay,
            policy: .default,
            environment: ["RUNE_TEXT_SUBPIXEL": "off"],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(envOffBeatsDisplay.effectiveSubpixel == .none)

        // 4. Deterministic headless fallback when `display == nil`.
        let headless = TextDisplayPolicy.resolve(
            display: nil,
            policy: .default,
            environment: [:],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(headless.effectiveSubpixel == .none)
        #expect(headless.effectivePanel == .unknown)
        #expect(headless.lcdFilter == .box3)
        #expect(!headless.oledMode)
        #expect(!headless.disableHardYSnapping)
        #expect(!headless.stemDarkeningEnabled)
        #expect(!headless.halationCompensationEnabled)
    }

    @Test("Auto mode forces grayscale on Retina >= 2x, OLED panels, ClearType-off, non-opaque, or no dual-source")
    func subpixelAutoGatingAndOledBehavior() {
        let rgbDisplay1x = DisplayRenderingInfo(
            scale: 1.0,
            subpixelLayout: .rgb,
            panelTechnology: .lcd,
            osClearTypeEnabled: true
        )

        // Retina >= 2.0 forces grayscale in auto mode.
        let retina = TextDisplayPolicy.resolve(
            display: rgbDisplay1x,
            policy: .default,
            environment: [:],
            scale: 2.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(retina.effectiveSubpixel == .none)

        // ClearType disabled by OS forces grayscale in auto mode.
        var noClearType = rgbDisplay1x
        noClearType.osClearTypeEnabled = false
        let ctOff = TextDisplayPolicy.resolve(
            display: noClearType,
            policy: .default,
            environment: [:],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(ctOff.effectiveSubpixel == .none)

        // QD-OLED at 1x forces grayscale AND disables hard Y snapping to prevent green/magenta fringing.
        let qdOled1x = DisplayRenderingInfo(
            scale: 1.0,
            subpixelLayout: .rgb,
            panelTechnology: .qdOled,
            osClearTypeEnabled: true
        )
        let qdResolved1x = TextDisplayPolicy.resolve(
            display: qdOled1x,
            policy: .default,
            environment: [:],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(qdResolved1x.effectiveSubpixel == .none)
        #expect(qdResolved1x.effectivePanel == .qdOled)
        #expect(qdResolved1x.oledMode)
        #expect(qdResolved1x.disableHardYSnapping)
        #expect(qdResolved1x.stemDarkeningEnabled)
        #expect(qdResolved1x.halationCompensationEnabled)

        // QD-OLED at Retina 2x keeps OLED mode but does not need hard-Y-snapping override.
        let qdResolved2x = TextDisplayPolicy.resolve(
            display: qdOled1x,
            policy: .default,
            environment: [:],
            scale: 2.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(qdResolved2x.oledMode)
        #expect(!qdResolved2x.disableHardYSnapping)

        // WOLED forces grayscale with OLED mode enabled, hard Y snapping unaffected.
        let woledResolved = TextDisplayPolicy.resolve(
            display: rgbDisplay1x,
            policy: .woled.stemDarkening(false).oledHalationCompensation(false),
            environment: [:],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: true
        )
        #expect(woledResolved.effectiveSubpixel == .none)
        #expect(woledResolved.oledMode)
        #expect(!woledResolved.disableHardYSnapping)
        #expect(!woledResolved.stemDarkeningEnabled)
        #expect(!woledResolved.halationCompensationEnabled)

        // Non-opaque target or no dual-source support forces `.none` even when policy explicitly requests `.rgb`.
        let nonOpaque = TextDisplayPolicy.resolve(
            display: rgbDisplay1x,
            policy: .lcdRGB,
            environment: [:],
            scale: 1.0,
            opaqueTarget: false,
            dualSourceSupported: true
        )
        #expect(nonOpaque.effectiveSubpixel == .none)

        let noDualSource = TextDisplayPolicy.resolve(
            display: rgbDisplay1x,
            policy: .lcdBGR,
            environment: [:],
            scale: 1.0,
            opaqueTarget: true,
            dualSourceSupported: false
        )
        #expect(noDualSource.effectiveSubpixel == .none)
    }

    // MARK: - Windows Raw Display Conversion

    @Test("DisplayRenderingInfo.fromWindowsRaw composes ClearType geometry with rotation and OLED luminance")
    func windowsRawConversion() {
        let portraitRGB = DisplayRenderingInfo.fromWindowsRaw(
            scale: 1.0,
            pixelGeometryCode: 2, // DWRITE_PIXEL_GEOMETRY_RGB
            rotationDegrees: 90,
            refreshHz: 144,
            ppi: 109,
            isBuiltIn: false,
            supportsWideColor: false,
            hdrEnabled: false,
            clearTypeEnabled: true,
            textGamma: 1.8,
            enhancedContrast: 0.5,
            minLuminanceNits: 0.5,
            friendlyName: "Dell U2723QE IPS"
        )
        #expect(portraitRGB.subpixelLayout == .vrgb)
        #expect(portraitRGB.panelTechnology == .lcd)
        #expect(portraitRGB.rotationDegrees == 90)
        #expect(portraitRGB.osClearTypeEnabled == true)
        #expect(portraitRGB.osTextGamma == 1.8)
        #expect(portraitRGB.osEnhancedContrast == 0.5)

        let invertedBGR = DisplayRenderingInfo.fromWindowsRaw(
            scale: 1.25,
            pixelGeometryCode: 3, // DWRITE_PIXEL_GEOMETRY_BGR
            rotationDegrees: 180,
            clearTypeEnabled: true,
            friendlyName: "Generic Monitor"
        )
        #expect(invertedBGR.subpixelLayout == .rgb)

        let oledByLuminance = DisplayRenderingInfo.fromWindowsRaw(
            scale: 1.0,
            pixelGeometryCode: 2,
            rotationDegrees: 0,
            isBuiltIn: false,
            supportsWideColor: true,
            hdrEnabled: true,
            clearTypeEnabled: true,
            minLuminanceNits: 0.0005,
            friendlyName: "Monitor HDR"
        )
        #expect(oledByLuminance.panelTechnology == .oled)
        let resolvedOled = TextDisplayPolicy.resolve(
            display: oledByLuminance,
            policy: .default,
            environment: [:],
            scale: 1.0
        )
        #expect(resolvedOled.effectiveSubpixel == .none)
        #expect(resolvedOled.oledMode)
    }

    // MARK: - AppleFontSmoothingPreference Level Parsing

    @Test("AppleFontSmoothingPreference.parseLevel clamps 0...3 and defaults missing/non-integer values to 2")
    func appleFontSmoothingParseLevel() {
        #expect(AppleFontSmoothingPreference.defaultLevel == 2)
        #expect(AppleFontSmoothingPreference.parseLevel(nil) == 2)
        #expect(AppleFontSmoothingPreference.parseLevel(NSNumber(value: 0)) == 0)
        #expect(AppleFontSmoothingPreference.parseLevel(NSNumber(value: 1)) == 1)
        #expect(AppleFontSmoothingPreference.parseLevel(NSNumber(value: 2)) == 2)
        #expect(AppleFontSmoothingPreference.parseLevel(NSNumber(value: 3)) == 3)
        #expect(AppleFontSmoothingPreference.parseLevel(NSNumber(value: 7)) == 3)
        #expect(AppleFontSmoothingPreference.parseLevel(NSNumber(value: -2)) == 0)
        #expect(AppleFontSmoothingPreference.parseLevel("0") == 0)
        #expect(AppleFontSmoothingPreference.parseLevel(" 3 ") == 3)
        #expect(AppleFontSmoothingPreference.parseLevel("invalid") == 2)
        #expect(AppleFontSmoothingPreference.parseLevel(NSNumber(value: 0.5)) == 2)
        #if canImport(CoreFoundation)
        #expect(AppleFontSmoothingPreference.parseLevel(kCFBooleanFalse) == 2)
        #endif
        let live = AppleFontSmoothingPreference.currentLevel()
        #expect((0...3).contains(live))
    }

    // MARK: - CLI Flag Parsing & App/Runtime/Tx Plumbing

    @Test("CLI flags parse --subpixel-layout, --display-panel, and --lcd-filter and validate errors")
    func cliFlagParsingAndMetadata() throws {
        #expect(try parseSubpixelLayout("auto") == .auto)
        #expect(try parseSubpixelLayout("none") == .none)
        #expect(try parseSubpixelLayout("RGB") == .rgb)
        #expect(try parseSubpixelLayout("bgr") == .bgr)
        #expect(try parseSubpixelLayout("vrgb") == .vrgb)
        #expect(try parseSubpixelLayout("vbgr") == .vbgr)
        #expect(throws: ToolingError.self) { _ = try parseSubpixelLayout("pentile") }

        #expect(try parseDisplayPanel("auto") == .auto)
        #expect(try parseDisplayPanel("lcd") == .lcd)
        #expect(try parseDisplayPanel("oled") == .oled)
        #expect(try parseDisplayPanel("qd-oled") == .qdOled)
        #expect(try parseDisplayPanel("qdoled") == .qdOled)
        #expect(try parseDisplayPanel("woled") == .woled)
        #expect(throws: ToolingError.self) { _ = try parseDisplayPanel("crt") }

        #expect(try parseLcdFilter("box3") == .box3)
        #expect(try parseLcdFilter("fir5") == .fir5)
        #expect(try parseLcdFilter("light5") == .light5)
        #expect(throws: ToolingError.self) { _ = try parseLcdFilter("lanczos") }

        let parsed = try ToolingArgs.parseChecked([
            "--subpixel-layout", "bgr",
            "--display-panel", "qd-oled",
            "--lcd-filter", "light5",
        ])
        #expect(parsed.subpixelLayout == .bgr)
        #expect(parsed.displayPanel == .qdOled)
        #expect(parsed.lcdFilter == .light5)

        let combined = parsed.applyingTextDisplayOverrides(to: .default)
        #expect(combined.subpixelLayout == .bgr)
        #expect(combined.panel == .qdOled)
        #expect(combined.lcdFilter == .light5)

        #expect(throws: ToolingError.self) {
            _ = try ToolingArgs.parseChecked(["--subpixel-layout", "bogus"])
        }
        #expect(throws: ToolingError.self) {
            _ = try ToolingArgs.parseChecked(["--display-panel", "bogus"])
        }
        #expect(throws: ToolingError.self) {
            _ = try ToolingArgs.parseChecked(["--lcd-filter", "bogus"])
        }

        let flagNames = Set(ToolingArgs.flags().map(\.name))
        #expect(flagNames.contains("--subpixel-layout"))
        #expect(flagNames.contains("--display-panel"))
        #expect(flagNames.contains("--lcd-filter"))
    }

    @Test("App, Runtime, and Tx propagate TextDisplayPolicy and DisplayRenderingInfo cleanly")
    func appRuntimeTxPlumbing() {
        let fakeDisplay = DisplayRenderingInfo(
            scale: 1.0,
            subpixelLayout: .bgr,
            panelTechnology: .lcd,
            osClearTypeEnabled: true
        )
        let app = App(state: 0) { _, _ in el() }
            .textDisplayPolicy(.lcdRGB.lcdFilter(.light5))
            .displayRenderingInfo(fakeDisplay)

        let rt = app.makeRuntime(pixelScale: 1.0)
        #expect(rt.textDisplayPolicy == .lcdRGB.lcdFilter(.light5))
        #expect(rt.displayRenderingInfo == fakeDisplay)

        let initialProfile = rt.resolvedTextDisplayProfile(environment: [:])
        #expect(initialProfile.effectiveSubpixel == .rgb)
        #expect(initialProfile.lcdFilter == .light5)

        // Duplicate display info is a no-op; changed display info returns true.
        #expect(!rt.setDisplayRenderingInfo(fakeDisplay))
        let qdDisplay = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .none, panelTechnology: .qdOled)
        #expect(rt.setDisplayRenderingInfo(qdDisplay))
        #expect(rt.displayRenderingInfo == qdDisplay)

        // Dynamic switch via Tx.setTextDisplayPolicy
        rt.update(at: 0.1) { _, tx in
            tx.setTextDisplayPolicy(.default)
        }
        #expect(rt.textDisplayPolicy == .default)
        let afterTx = rt.resolvedTextDisplayProfile(environment: [:])
        #expect(afterTx.effectivePanel == .qdOled)
        #expect(afterTx.oledMode)
        #expect(afterTx.disableHardYSnapping)
    }

    // MARK: - cacheKeyBits Bijection / Uniqueness

    @Test("ResolvedTextDisplayProfile.cacheKeyBits uniquely encodes every valid combination without collisions")
    func cacheKeyBitsUniqueness() {
        var seen: Set<UInt16> = []
        var total = 0
        for subpixel in DisplaySubpixelLayout.allCases {
            for panel in DisplayPanelTechnology.allCases {
                for filter in LcdFilterMode.allCases {
                    for oled in [false, true] {
                        for noSnapY in [false, true] {
                            for stem in [false, true] {
                                for halation in [false, true] {
                                    let profile = ResolvedTextDisplayProfile(
                                        effectiveSubpixel: subpixel,
                                        effectivePanel: panel,
                                        lcdFilter: filter,
                                        oledMode: oled,
                                        disableHardYSnapping: noSnapY,
                                        stemDarkeningEnabled: stem,
                                        halationCompensationEnabled: halation
                                    )
                                    seen.insert(profile.cacheKeyBits)
                                    total += 1
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(total == 6 * 5 * 3 * 2 * 2 * 2 * 2)
        #expect(seen.count == total)
    }

    // MARK: - macOS Introspection Helpers

    #if os(macOS)
    @Test("macOS DesktopDisplays rotation normalization and live renderingInfo smoke test")
    @MainActor func macOSDisplayIntrospectionSmoke() {
        #expect(DesktopDisplays.normalizedRotationDegrees(0) == 0)
        #expect(DesktopDisplays.normalizedRotationDegrees(90) == 90)
        #expect(DesktopDisplays.normalizedRotationDegrees(180) == 180)
        #expect(DesktopDisplays.normalizedRotationDegrees(270) == 270)
        #expect(DesktopDisplays.normalizedRotationDegrees(360) == 0)
        #expect(DesktopDisplays.normalizedRotationDegrees(-90) == 270)
        #expect(DesktopDisplays.normalizedRotationDegrees(.nan) == 0)

        let connected = (try? DesktopDisplays.connected()) ?? []
        for display in connected {
            let info = display.renderingInfo()
            #expect(info.scale > 0)
            #expect((0...3).contains(info.appleFontSmoothingLevel ?? -1))
            if info.scale >= 2.0 {
                #expect(info.subpixelLayout == .none)
            }
        }
    }
    #endif
}
