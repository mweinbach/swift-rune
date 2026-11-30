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
        let amoled = DisplayPanelTechnology.infer(friendlyName: "ASUS Zenbook AMOLED")
        #expect(amoled == .pentileOled && amoled.isOLED)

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
        #expect(try parseSubpixelLayout("pentile") == .pentileDiamond)
        #expect(try parseSubpixelLayout("qd-oled") == .qdOledTriangular)
        #expect(try parseSubpixelLayout("s-stripe") == .sStripeRgb)
        #expect(try parseSubpixelLayout("s-stripe-grb") == .sStripeGrb)
        #expect(try parseSubpixelLayout("large-blue") == .largeBlueRgb)
        #expect(try parseSubpixelLayout("woled-rwbg") == .woledRwbg)
        #expect(try parseSubpixelLayout("woled-rgwb") == .woledRgwb)
        #expect(try parseSubpixelLayout("custom") == .custom)
        #expect(throws: ToolingError.self) { _ = try parseSubpixelLayout("hexagonal") }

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
        #expect(flagNames.contains("--oled-subpixel"))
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
        #expect(total == 14 * 9 * 3 * 2 * 2 * 2 * 2)
        #expect(seen.count == total)
    }

    // MARK: - 2D Subpixel Channel & Geometry Descriptors

    @Test("SubpixelChannelGeometry clamping, normalization, and 0/90/180/270 rotation with swapped filter radii")
    func channelGeometryClampingAndRotation() {
        let clamped = SubpixelChannelGeometry(offsetX: 1.5, offsetY: -2.0, filterRadiusX: 0.0, filterRadiusY: -1.0)
        #expect(clamped.offsetX == 0.5)
        #expect(clamped.offsetY == -0.5)
        #expect(clamped.filterRadiusX == 0.05)
        #expect(clamped.filterRadiusY == 0.05)

        let nonFinite = SubpixelChannelGeometry(offsetX: .nan, offsetY: .infinity, filterRadiusX: .nan, filterRadiusY: -.infinity)
        #expect(nonFinite == .centered)

        let ch = SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.375, filterRadiusX: 0.70, filterRadiusY: 0.52)
        let r0 = ch.rotated(by: 0)
        #expect(r0 == ch)
        #expect(ch.rotated(by: 360) == ch)

        let r90 = ch.rotated(by: 90)
        #expect(r90.offsetX == -0.375)
        #expect(r90.offsetY == -0.25)
        #expect(r90.filterRadiusX == 0.52)
        #expect(r90.filterRadiusY == 0.70)

        let r180 = ch.rotated(by: 180)
        #expect(r180.offsetX == 0.25)
        #expect(r180.offsetY == -0.375)
        #expect(r180.filterRadiusX == 0.70)
        #expect(r180.filterRadiusY == 0.52)

        let r270 = ch.rotated(by: 270)
        #expect(r270.offsetX == 0.375)
        #expect(r270.offsetY == 0.25)
        #expect(r270.filterRadiusX == 0.52)
        #expect(r270.filterRadiusY == 0.70)

        // Cyclic group composition: four 90° clockwise rotations return the original channel.
        #expect(ch.rotated(by: 90).rotated(by: 90) == r180)
        #expect(r180.rotated(by: 90) == r270)
        #expect(r270.rotated(by: 90) == ch)

        // Zero sign canonicalization (no -0.0 bitPattern drift after 180°).
        let zeroX = SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.25, filterRadiusX: 0.52, filterRadiusY: 0.58)
        let zeroX180 = zeroX.rotated(by: 180)
        #expect(zeroX180.offsetX.bitPattern == Float(0.0).bitPattern)
        #expect(zeroX180.offsetY == 0.25)
    }

    @Test("SubpixelGeometryDescriptor presets, packedUniforms, rotation, and stableHash32 uniqueness")
    func subpixelGeometryPresetsUniformsAndHashes() throws {
        // Exact physical presets match specification.
        let pentile = SubpixelGeometryDescriptor.pentileDiamond
        #expect(pentile.green == SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.0, filterRadiusX: 0.50, filterRadiusY: 0.50))
        #expect(pentile.red == SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.0, filterRadiusX: 0.70, filterRadiusY: 0.65))
        #expect(pentile.blue == SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.70, filterRadiusY: 0.65))
        #expect(pentile.checkerboardParityFlip == true)
        #expect(pentile.subpixelStrength == 0.75)

        let (p0, p1, p2, p3) = pentile.packedUniforms
        #expect(p0 == SIMD4<Float>(-0.25, 0.0, 0.70, 0.65))
        #expect(p1 == SIMD4<Float>(0.0, 0.0, 0.50, 0.50))
        #expect(p2 == SIMD4<Float>(0.25, 0.0, 0.70, 0.65))
        #expect(p3 == SIMD4<Float>(0.75, 1.0, 0.0, 0.0))

        let qd = SubpixelGeometryDescriptor.qdOledTriangular
        #expect(qd.green == SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.25, filterRadiusX: 0.52, filterRadiusY: 0.58))
        #expect(qd.red == SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        #expect(qd.blue == SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        #expect(qd.checkerboardParityFlip == false)
        #expect(qd.subpixelStrength == 0.85)
        #expect(qd.packedUniforms.3 == SIMD4<Float>(0.85, 0.0, 0.0, 0.0))

        let sRgb = SubpixelGeometryDescriptor.sStripeRgb
        #expect(sRgb.red == SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        #expect(sRgb.green == SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        #expect(sRgb.blue == SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.55, filterRadiusY: 0.52))
        #expect(sRgb.subpixelStrength == 0.85)

        let sGrb = SubpixelGeometryDescriptor.sStripeGrb
        #expect(sGrb.green == SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        #expect(sGrb.red == SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        #expect(sGrb.blue == SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.55, filterRadiusY: 0.52))
        #expect(sGrb.subpixelStrength == 0.85)

        let largeBlue = SubpixelGeometryDescriptor.largeBlueRgb
        #expect(largeBlue.red == SubpixelChannelGeometry(offsetX: -0.375, offsetY: 0.0, filterRadiusX: 0.54, filterRadiusY: 0.50))
        #expect(largeBlue.green == SubpixelChannelGeometry(offsetX: -0.125, offsetY: 0.0, filterRadiusX: 0.52, filterRadiusY: 0.50))
        #expect(largeBlue.blue == SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.62, filterRadiusY: 0.50))
        #expect(largeBlue.subpixelStrength == 0.90)

        let rwbg = SubpixelGeometryDescriptor.woledRwbg
        #expect(rwbg.red == SubpixelChannelGeometry(offsetX: -0.375, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50))
        #expect(rwbg.blue == SubpixelChannelGeometry(offsetX: 0.125, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50))
        #expect(rwbg.green == SubpixelChannelGeometry(offsetX: 0.375, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50))
        #expect(rwbg.subpixelStrength == 0.65)

        let rgwb = SubpixelGeometryDescriptor.woledRgwb
        #expect(rgwb.red == SubpixelChannelGeometry(offsetX: -0.375, offsetY: 0.0, filterRadiusX: 0.56, filterRadiusY: 0.50))
        #expect(rgwb.green == SubpixelChannelGeometry(offsetX: -0.125, offsetY: 0.0, filterRadiusX: 0.56, filterRadiusY: 0.50))
        #expect(rgwb.blue == SubpixelChannelGeometry(offsetX: 0.375, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.50))
        #expect(rgwb.subpixelStrength == 0.70)

        // Stripe descriptor rotations match VRGB / BGR / VBGR exactly.
        #expect(SubpixelGeometryDescriptor.rgb.rotated(by: 90) == .vrgb)
        #expect(SubpixelGeometryDescriptor.rgb.rotated(by: 180) == .bgr)
        #expect(SubpixelGeometryDescriptor.rgb.rotated(by: 270) == .vbgr)

        // QD-OLED triangular 90°/180°/270° rotation moves Green top -> right -> bottom -> left and swaps radii.
        let qd90 = qd.rotated(by: 90)
        #expect(qd90.green == SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.52))
        #expect(qd90.red == SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.25, filterRadiusX: 0.58, filterRadiusY: 0.55))
        #expect(qd90.blue == SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.25, filterRadiusX: 0.58, filterRadiusY: 0.55))
        let qd180 = qd.rotated(by: 180)
        #expect(qd180.green == SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.25, filterRadiusX: 0.52, filterRadiusY: 0.58))
        #expect(qd180.red == SubpixelChannelGeometry(offsetX: 0.25, offsetY: -0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        #expect(qd180.blue == SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.25, filterRadiusX: 0.55, filterRadiusY: 0.58))
        let qd270 = qd.rotated(by: 270)
        #expect(qd270.green == SubpixelChannelGeometry(offsetX: -0.25, offsetY: 0.0, filterRadiusX: 0.58, filterRadiusY: 0.52))
        #expect(qd270.red == SubpixelChannelGeometry(offsetX: 0.25, offsetY: 0.25, filterRadiusX: 0.58, filterRadiusY: 0.55))
        #expect(qd270.blue == SubpixelChannelGeometry(offsetX: 0.25, offsetY: -0.25, filterRadiusX: 0.58, filterRadiusY: 0.55))

        // S-Stripe RGB 90°/270° rotation swaps Blue's (0.55, 0.52) radii and rotates centroid (+0.25, 0) -> (0, +0.25) / (0, -0.25).
        let sRgb90 = sRgb.rotated(by: 90)
        #expect(sRgb90.blue == SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.25, filterRadiusX: 0.52, filterRadiusY: 0.55))
        #expect(sRgb90.red == SubpixelChannelGeometry(offsetX: 0.25, offsetY: -0.25, filterRadiusX: 0.58, filterRadiusY: 0.55))
        #expect(sRgb90.green == SubpixelChannelGeometry(offsetX: -0.25, offsetY: -0.25, filterRadiusX: 0.58, filterRadiusY: 0.55))
        let sRgb270 = sRgb.rotated(by: 270)
        #expect(sRgb270.blue == SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.25, filterRadiusX: 0.52, filterRadiusY: 0.55))

        // PenTile 90°/270° rotation swaps R/B (0.70, 0.65) -> (0.65, 0.70) and toggles parityFlipVertical!
        #expect(pentile.parityFlipVertical == false)
        let pentile90 = pentile.rotated(by: 90)
        #expect(pentile90.red == SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.25, filterRadiusX: 0.65, filterRadiusY: 0.70))
        #expect(pentile90.blue == SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.25, filterRadiusX: 0.65, filterRadiusY: 0.70))
        #expect(pentile90.checkerboardParityFlip == true)
        #expect(pentile90.parityFlipVertical == true)
        #expect(pentile90.packedUniforms.3 == SIMD4<Float>(0.75, 1.0, 1.0, 0.0))

        let pentile180 = pentile.rotated(by: 180)
        #expect(pentile180.parityFlipVertical == false)
        #expect(pentile180.packedUniforms.3 == SIMD4<Float>(0.75, 1.0, 0.0, 0.0))
        #expect(pentile90.rotated(by: 90) == pentile180)

        let pentile270 = pentile.rotated(by: 270)
        #expect(pentile270.red == SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.25, filterRadiusX: 0.65, filterRadiusY: 0.70))
        #expect(pentile270.blue == SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.25, filterRadiusX: 0.65, filterRadiusY: 0.70))
        #expect(pentile270.parityFlipVertical == true)
        #expect(pentile270.packedUniforms.3 == SIMD4<Float>(0.75, 1.0, 1.0, 0.0))
        #expect(pentile270.rotated(by: 90) == pentile)

        // Non-parity presets always keep parityFlipVertical == false across rotations.
        #expect(qd90.parityFlipVertical == false && qd270.parityFlipVertical == false)
        #expect(sRgb90.parityFlipVertical == false && sRgb270.parityFlipVertical == false)

        // Flipping parityFlipVertical changes stableHash32 even with identical channel descriptors.
        let horizParitySame = SubpixelGeometryDescriptor(
            red: pentile90.red, green: pentile90.green, blue: pentile90.blue,
            checkerboardParityFlip: true, parityFlipVertical: false, subpixelStrength: pentile90.subpixelStrength
        )
        #expect(horizParitySame.stableHash32 != pentile90.stableHash32)

        // All 11 named presets have unique, deterministic, non-zero stableHash32 values.
        let presetLayouts: [DisplaySubpixelLayout] = [
            .rgb, .bgr, .vrgb, .vbgr,
            .pentileDiamond, .qdOledTriangular, .sStripeRgb, .sStripeGrb,
            .largeBlueRgb, .woledRwbg, .woledRgwb,
        ]
        var hashes: Set<UInt32> = []
        for layout in presetLayouts {
            let desc = try #require(SubpixelGeometryDescriptor.preset(for: layout))
            #expect(desc.stableHash32 != 0)
            #expect(desc.stableHash32 == desc.stableHash32)
            hashes.insert(desc.stableHash32)
        }
        #expect(hashes.count == presetLayouts.count)
        #expect(SubpixelGeometryDescriptor.preset(for: .unknown) == nil)
        #expect(SubpixelGeometryDescriptor.preset(for: .none) == nil)
        #expect(SubpixelGeometryDescriptor.preset(for: .custom) == nil)

        // All 4 orientations of QD-OLED triangular and S-Stripe RGB hash distinctly.
        let qdRotHashes = Set([UInt16(0), 90, 180, 270].map { qd.rotated(by: $0).stableHash32 })
        #expect(qdRotHashes.count == 4)
        let sStripeRotHashes = Set([UInt16(0), 90, 180, 270].map { sRgb.rotated(by: $0).stableHash32 })
        #expect(sStripeRotHashes.count == 4)

        // Flipping strength or checkerboardParityFlip changes stableHash32.
        let noParityPentile = SubpixelGeometryDescriptor(
            red: pentile.red, green: pentile.green, blue: pentile.blue,
            checkerboardParityFlip: false, subpixelStrength: pentile.subpixelStrength
        )
        let strongerPentile = SubpixelGeometryDescriptor(
            red: pentile.red, green: pentile.green, blue: pentile.blue,
            checkerboardParityFlip: true, subpixelStrength: 0.95
        )
        #expect(noParityPentile.stableHash32 != pentile.stableHash32)
        #expect(strongerPentile.stableHash32 != pentile.stableHash32)

        // Strength clamps to [0, 1].
        let clampedStrength = SubpixelGeometryDescriptor(red: .centered, green: .centered, blue: .centered, subpixelStrength: 3.5)
        #expect(clampedStrength.subpixelStrength == 1.0)
        let zeroStrength = SubpixelGeometryDescriptor(red: .centered, green: .centered, blue: .centered, subpixelStrength: -0.5)
        #expect(zeroStrength.subpixelStrength == 0.0)

        // Codable round-trip.
        let encoded = try JSONEncoder().encode(qd)
        let decoded = try JSONDecoder().decode(SubpixelGeometryDescriptor.self, from: encoded)
        #expect(decoded == qd)
        #expect(decoded.stableHash32 == qd.stableHash32)
    }

    // MARK: - 2D Non-Stripe Layout Properties & Panel Inference

    @Test("DisplaySubpixelLayout 2D non-stripe ABI codes, flags, and effectiveGeometry rotation")
    func nonStripeLayoutPropertiesAndAbi() throws {
        let nonStripes: [DisplaySubpixelLayout] = [
            .pentileDiamond, .qdOledTriangular, .sStripeRgb, .sStripeGrb,
            .largeBlueRgb, .woledRwbg, .woledRgwb, .custom,
        ]
        #expect(DisplaySubpixelLayout.pentileDiamond.rawValue == 6)
        #expect(DisplaySubpixelLayout.qdOledTriangular.rawValue == 7)
        #expect(DisplaySubpixelLayout.sStripeRgb.rawValue == 8)
        #expect(DisplaySubpixelLayout.sStripeGrb.rawValue == 9)
        #expect(DisplaySubpixelLayout.largeBlueRgb.rawValue == 10)
        #expect(DisplaySubpixelLayout.woledRwbg.rawValue == 11)
        #expect(DisplaySubpixelLayout.woledRgwb.rawValue == 12)
        #expect(DisplaySubpixelLayout.custom.rawValue == 13)

        #expect(!DisplaySubpixelLayout.unknown.isSubpixel && !DisplaySubpixelLayout.unknown.is2DNonStripe)
        #expect(!DisplaySubpixelLayout.none.isSubpixel && !DisplaySubpixelLayout.none.is2DNonStripe)
        for stripe in [DisplaySubpixelLayout.rgb, .bgr, .vrgb, .vbgr] {
            #expect(stripe.isStripe && stripe.isSubpixel && !stripe.is2DNonStripe)
        }
        for layout in nonStripes {
            #expect(layout.is2DNonStripe)
            #expect(layout.isSubpixel)
            #expect(!layout.isStripe)
            #expect(!layout.isHorizontal)
            #expect(!layout.isVertical)
            #expect(layout.abiCode == 5)
            // Enum case stays preserved across rotations; effectiveGeometry rotates the 2D coordinates.
            for deg: UInt16 in [0, 90, 180, 270] {
                #expect(layout.rotated(by: deg) == layout)
                if layout != .custom {
                    let g = try #require(layout.effectiveGeometry(rotationDegrees: deg))
                    #expect(g == SubpixelGeometryDescriptor.preset(for: layout)?.rotated(by: deg))
                }
            }
        }
        let customDesc = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.2, offsetY: -0.1, filterRadiusX: 0.55, filterRadiusY: 0.60),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: 0.2, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.2, offsetY: -0.1, filterRadiusX: 0.60, filterRadiusY: 0.55)
        )
        #expect(DisplaySubpixelLayout.custom.effectiveGeometry(rotationDegrees: 90) == nil)
        #expect(DisplaySubpixelLayout.custom.effectiveGeometry(rotationDegrees: 90, custom: customDesc) == customDesc.rotated(by: 90))
    }

    @Test("DisplayPanelTechnology extended OLED subtypes, defaultSubpixelLayout, and model inference")
    func extendedPanelTechnologyInferenceAndDefaults() {
        #expect(DisplayPanelTechnology.woledRgwb.rawValue == 5)
        #expect(DisplayPanelTechnology.pentileOled.rawValue == 6)
        #expect(DisplayPanelTechnology.sStripeOled.rawValue == 7)
        #expect(DisplayPanelTechnology.rgbStripeOled.rawValue == 8)

        for oledPanel in [
            DisplayPanelTechnology.oled, .qdOled, .woled, .woledRgwb,
            .pentileOled, .sStripeOled, .rgbStripeOled,
        ] {
            #expect(oledPanel.isOLED)
        }
        #expect(!DisplayPanelTechnology.unknown.isOLED)
        #expect(!DisplayPanelTechnology.lcd.isOLED)

        #expect(DisplayPanelTechnology.qdOled.defaultSubpixelLayout == .qdOledTriangular)
        #expect(DisplayPanelTechnology.woled.defaultSubpixelLayout == .woledRwbg)
        #expect(DisplayPanelTechnology.woledRgwb.defaultSubpixelLayout == .woledRgwb)
        #expect(DisplayPanelTechnology.pentileOled.defaultSubpixelLayout == .pentileDiamond)
        #expect(DisplayPanelTechnology.sStripeOled.defaultSubpixelLayout == .sStripeRgb)
        #expect(DisplayPanelTechnology.rgbStripeOled.defaultSubpixelLayout == .rgb)
        #expect(DisplayPanelTechnology.oled.defaultSubpixelLayout == .none)
        #expect(DisplayPanelTechnology.lcd.defaultSubpixelLayout == .unknown)
        #expect(DisplayPanelTechnology.unknown.defaultSubpixelLayout == .unknown)

        // WOLED RGWB models win before generic WOLED.
        #expect(DisplayPanelTechnology.infer(friendlyName: "LG UltraGear 32GS95UE WOLED") == .woledRgwb)
        #expect(DisplayPanelTechnology.infer(friendlyName: "ASUS ROG Swift PG32UCDP") == .woledRgwb)
        #expect(DisplayPanelTechnology.infer(friendlyName: "MLA+ RGWB OLED") == .woledRgwb)

        // QD-OLED model prefixes even without explicit "QD-OLED" text.
        #expect(DisplayPanelTechnology.infer(friendlyName: "Alienware AW3423DW") == .qdOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Alienware AW3225QF") == .qdOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "AORUS FO32U2P") == .qdOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "ROG Swift PG32UCDM") == .qdOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "MSI MPG 321URX") == .qdOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Samsung Odyssey G80SD") == .qdOled)

        // PenTile, S-Stripe, and real RGB-stripe OLED inference.
        #expect(DisplayPanelTechnology.infer(friendlyName: "Samsung PenTile OLED") == .pentileOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Galaxy Book AMOLED") == .pentileOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Samsung S-Stripe OLED") == .sStripeOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Custom SStripe Monitor") == .sStripeOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "JOLED Glancy 27") == .rgbStripeOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "ASUS ProArt RGB-OLED") == .rgbStripeOled)
        #expect(DisplayPanelTechnology.infer(friendlyName: "Tandem OLED Reference Display") == .rgbStripeOled)
    }

    // MARK: - OLED Subpixel Gating, 2D Presets, Rotation & Custom Geometry

    @Test("OLED subpixel rendering gating: off by default, opt-in resolves panel-native rotated geometry at <2x")
    func oledSubpixelRenderingGatingAndRotation() {
        let cases: [(DisplayPanelTechnology, DisplaySubpixelLayout, Bool)] = [
            (.qdOled, .qdOledTriangular, true),
            (.woled, .woledRwbg, true),
            (.woledRgwb, .woledRgwb, true),
            (.pentileOled, .pentileDiamond, true),
            (.sStripeOled, .sStripeRgb, true),
            (.rgbStripeOled, .rgb, false),
            (.oled, .none, false),
        ]

        for (panel, expectedLayout, expect2D) in cases {
            let display1x = DisplayRenderingInfo(
                scale: 1.0,
                subpixelLayout: .rgb, // OS often falsely reports RGB on OLED monitors
                panelTechnology: panel,
                rotationDegrees: 90,
                osClearTypeEnabled: true
            )

            // Default policy (`oledSubpixelRendering == false`) conservatively forces grayscale on ALL OLEDs.
            let defaultResolved = TextDisplayPolicy.resolve(
                display: display1x,
                policy: .default,
                environment: [:],
                scale: 1.0,
                opaqueTarget: true,
                dualSourceSupported: true
            )
            #expect(defaultResolved.effectiveSubpixel == .none)
            #expect(defaultResolved.subpixelGeometry == nil)
            #expect(defaultResolved.geometryHash == 0)
            #expect(!defaultResolved.uses2DSubpixelGeometry)
            #expect(defaultResolved.oledMode)

            // Opting in via `oledSubpixelRendering: true` enables panel-native rotated subpixel layout at 1x.
            let optedIn = TextDisplayPolicy.resolve(
                display: display1x,
                policy: TextDisplayPolicy.default.oledSubpixelRendering(true),
                environment: [:],
                scale: 1.0,
                opaqueTarget: true,
                dualSourceSupported: true
            )
            let expectedAt90 = expectedLayout.rotated(by: 90)
            #expect(optedIn.effectiveSubpixel == expectedAt90)
            #expect(optedIn.uses2DSubpixelGeometry == expect2D)
            if expect2D {
                #expect(optedIn.subpixelGeometry == SubpixelGeometryDescriptor.preset(for: expectedLayout)?.rotated(by: 90))
                #expect(optedIn.geometryHash == optedIn.subpixelGeometry?.stableHash32)
                #expect(optedIn.geometryHash != 0)
                #expect(optedIn.lcdFilter == .fir5)
            } else {
                #expect(optedIn.subpixelGeometry == nil)
                #expect(optedIn.geometryHash == 0)
            }

            // At Retina 2x, auto mode still disables subpixel even when `oledSubpixelRendering == true`.
            let optedIn2x = TextDisplayPolicy.resolve(
                display: display1x,
                policy: TextDisplayPolicy.default.oledSubpixelRendering(true),
                environment: [:],
                scale: 2.0,
                opaqueTarget: true,
                dualSourceSupported: true
            )
            #expect(optedIn2x.effectiveSubpixel == .none)
            #expect(optedIn2x.subpixelGeometry == nil)
            #expect(!optedIn2x.uses2DSubpixelGeometry)

            // Translucent target or missing dual-source support still forces grayscale.
            let translucent = TextDisplayPolicy.resolve(
                display: display1x,
                policy: TextDisplayPolicy.default.oledSubpixelRendering(true),
                environment: [:],
                scale: 1.0,
                opaqueTarget: false,
                dualSourceSupported: true
            )
            #expect(translucent.effectiveSubpixel == .none)
            #expect(translucent.subpixelGeometry == nil)

            let noDual = TextDisplayPolicy.resolve(
                display: display1x,
                policy: TextDisplayPolicy.default.oledSubpixelRendering(true),
                environment: [:],
                scale: 1.0,
                opaqueTarget: true,
                dualSourceSupported: false
            )
            #expect(noDual.effectiveSubpixel == .none)
            #expect(noDual.subpixelGeometry == nil)
        }

        // QD-OLED keeps disableHardYSnapping = true at <2x even when triangular 2D subpixel is active.
        let qdDisplay1x = DisplayRenderingInfo(scale: 1.0, subpixelLayout: .rgb, panelTechnology: .qdOled, rotationDegrees: 0)
        let qd2D = TextDisplayPolicy.resolve(
            display: qdDisplay1x,
            policy: .qdOledSubpixel,
            environment: [:],
            scale: 1.0
        )
        #expect(qd2D.effectiveSubpixel == .qdOledTriangular)
        #expect(qd2D.uses2DSubpixelGeometry)
        #expect(qd2D.disableHardYSnapping)
        #expect(qd2D.oledMode)
    }

    @Test("TextDisplayPolicy 2D presets, RUNE_TEXT_OLED_SUBPIXEL / RUNE_TEXT_SUBPIXEL env vars, and custom geometry")
    func presetsEnvVarsAndCustomGeometry() throws {
        let rotated180 = DisplayRenderingInfo(scale: 1.0, panelTechnology: .qdOled, rotationDegrees: 180)

        // All built-in convenience presets resolve to their expected rotated geometries.
        let presetExpectations: [(TextDisplayPolicy, DisplaySubpixelLayout, SubpixelGeometryDescriptor?)] = [
            (.pentile, .pentileDiamond, .pentileDiamond.rotated(by: 180)),
            (.qdOledSubpixel, .qdOledTriangular, .qdOledTriangular.rotated(by: 180)),
            (.sStripe, .sStripeRgb, .sStripeRgb.rotated(by: 180)),
            (.sStripeGrb, .sStripeGrb, .sStripeGrb.rotated(by: 180)),
            (.largeBlue, .largeBlueRgb, .largeBlueRgb.rotated(by: 180)),
            (.woledRwbg, .woledRwbg, .woledRwbg.rotated(by: 180)),
            (.woledRgwb, .woledRgwb, .woledRgwb.rotated(by: 180)),
            (.rgbStripeOled, .rgb, nil),
        ]
        for (policy, expectedLayout, expectedGeom) in presetExpectations {
            let resolved = TextDisplayPolicy.resolve(
                display: rotated180,
                policy: policy,
                environment: [:],
                scale: 1.0
            )
            #expect(resolved.effectiveSubpixel == expectedLayout)
            #expect(resolved.subpixelGeometry == expectedGeom)
            #expect(resolved.uses2DSubpixelGeometry == (expectedGeom != nil))
            #expect(resolved.geometryHash == (expectedGeom?.stableHash32 ?? 0))
        }

        // RUNE_TEXT_OLED_SUBPIXEL truthy tokens enable auto OLED subpixel; falsy/invalid tokens keep grayscale.
        for truthy in ["1", "true", "ON", "yes"] {
            let r = TextDisplayPolicy.resolve(
                display: rotated180,
                policy: .default,
                environment: ["RUNE_TEXT_OLED_SUBPIXEL": truthy],
                scale: 1.0
            )
            #expect(r.effectiveSubpixel == .qdOledTriangular)
            #expect(r.subpixelGeometry == .qdOledTriangular.rotated(by: 180))
        }
        for falsy in ["0", "false", "off", "no", "bogus"] {
            let r = TextDisplayPolicy.resolve(
                display: rotated180,
                policy: .default,
                environment: ["RUNE_TEXT_OLED_SUBPIXEL": falsy],
                scale: 1.0
            )
            #expect(r.effectiveSubpixel == .none)
            #expect(r.subpixelGeometry == nil)
        }

        // RUNE_TEXT_SUBPIXEL aliases resolve cleanly and respect display rotation.
        let envAliases: [(String, DisplaySubpixelLayout)] = [
            ("pentile", .pentileDiamond),
            ("rggb", .pentileDiamond),
            ("qd-oled", .qdOledTriangular),
            ("triangular", .qdOledTriangular),
            ("s-stripe", .sStripeRgb),
            ("s-stripe-grb", .sStripeGrb),
            ("large-blue", .largeBlueRgb),
            ("asymmetric-rgb", .largeBlueRgb),
            ("woled-rwbg", .woledRwbg),
            ("rwbg", .woledRwbg),
            ("woled-rgwb", .woledRgwb),
            ("rgwb", .woledRgwb),
        ]
        for (token, expected) in envAliases {
            let r = TextDisplayPolicy.resolve(
                display: rotated180,
                policy: .default,
                environment: ["RUNE_TEXT_SUBPIXEL": token],
                scale: 1.0
            )
            #expect(r.effectiveSubpixel == expected)
            #expect(r.subpixelGeometry == SubpixelGeometryDescriptor.preset(for: expected)?.rotated(by: 180))
            #expect(r.uses2DSubpixelGeometry)
        }

        // Custom 2D geometry via `.customSubpixel(_:panel:)` and via `TextDisplayPolicy(customSubpixelGeometry:)`.
        let customA = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.30, offsetY: -0.10, filterRadiusX: 0.56, filterRadiusY: 0.54),
            green: SubpixelChannelGeometry(offsetX: 0.05, offsetY: 0.15, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.30, offsetY: -0.10, filterRadiusX: 0.60, filterRadiusY: 0.54),
            checkerboardParityFlip: false,
            subpixelStrength: 0.80
        )
        let customB = SubpixelGeometryDescriptor(
            red: SubpixelChannelGeometry(offsetX: -0.15, offsetY: 0.20, filterRadiusX: 0.55, filterRadiusY: 0.55),
            green: SubpixelChannelGeometry(offsetX: 0.0, offsetY: -0.20, filterRadiusX: 0.50, filterRadiusY: 0.50),
            blue: SubpixelChannelGeometry(offsetX: 0.15, offsetY: 0.20, filterRadiusX: 0.55, filterRadiusY: 0.55),
            checkerboardParityFlip: false,
            subpixelStrength: 0.90
        )
        let rot270 = DisplayRenderingInfo(scale: 1.0, rotationDegrees: 270)
        let resolvedCustomA = TextDisplayPolicy.resolve(
            display: rot270,
            policy: .customSubpixel(customA, panel: .oled),
            environment: [:],
            scale: 1.0
        )
        #expect(resolvedCustomA.effectiveSubpixel == .custom)
        #expect(resolvedCustomA.effectivePanel == .oled)
        #expect(resolvedCustomA.subpixelGeometry == customA.rotated(by: 270))
        #expect(resolvedCustomA.uses2DSubpixelGeometry)
        #expect(resolvedCustomA.geometryHash == customA.rotated(by: 270).stableHash32)

        // Setting `customSubpixelGeometry` with default `subpixelLayout: .auto` also resolves to `.custom`.
        let resolvedCustomB = TextDisplayPolicy.resolve(
            display: rot270,
            policy: TextDisplayPolicy(customSubpixelGeometry: customB),
            environment: ["RUNE_TEXT_SUBPIXEL": "rgb"],
            scale: 1.0
        )
        #expect(resolvedCustomB.effectiveSubpixel == .custom)
        #expect(resolvedCustomB.subpixelGeometry == customB.rotated(by: 270))
        #expect(resolvedCustomB.geometryHash != resolvedCustomA.geometryHash)

        // Custom geometry respects opaqueTarget and dualSourceSupported gating.
        let customTranslucent = TextDisplayPolicy.resolve(
            display: rot270,
            policy: .customSubpixel(customA),
            environment: [:],
            scale: 1.0,
            opaqueTarget: false,
            dualSourceSupported: true
        )
        #expect(customTranslucent.effectiveSubpixel == .none)
        #expect(customTranslucent.subpixelGeometry == nil)
        #expect(customTranslucent.geometryHash == 0)

        // Explicit `.custom` without descriptor falls back safely to `.none`.
        let customMissing = TextDisplayPolicy.resolve(
            display: rot270,
            policy: TextDisplayPolicy(subpixelLayout: .custom),
            environment: [:],
            scale: 1.0
        )
        #expect(customMissing.effectiveSubpixel == .none)
        #expect(customMissing.subpixelGeometry == nil)
        #expect(!customMissing.uses2DSubpixelGeometry)

        // Codable round-trip on ResolvedTextDisplayProfile with 2D geometry.
        let profileData = try JSONEncoder().encode(resolvedCustomA)
        let decodedProfile = try JSONDecoder().decode(ResolvedTextDisplayProfile.self, from: profileData)
        #expect(decodedProfile == resolvedCustomA)
    }

    @Test("CLI flags parse extended --subpixel-layout, --display-panel, and --oled-subpixel options")
    func extendedCliSubpixelAndOledFlags() throws {
        // Extended --subpixel-layout aliases
        #expect(try parseSubpixelLayout("rggb") == .pentileDiamond)
        #expect(try parseSubpixelLayout("pentile-diamond") == .pentileDiamond)
        #expect(try parseSubpixelLayout("triangular") == .qdOledTriangular)
        #expect(try parseSubpixelLayout("qd-oled-triangular") == .qdOledTriangular)
        #expect(try parseSubpixelLayout("sstripe") == .sStripeRgb)
        #expect(try parseSubpixelLayout("s-stripe-rgb") == .sStripeRgb)
        #expect(try parseSubpixelLayout("s-stripe-grb") == .sStripeGrb)
        #expect(try parseSubpixelLayout("asymmetric-rgb") == .largeBlueRgb)
        #expect(try parseSubpixelLayout("large-blue-rgb") == .largeBlueRgb)
        #expect(try parseSubpixelLayout("rwbg") == .woledRwbg)
        #expect(try parseSubpixelLayout("rgwb") == .woledRgwb)

        // Extended --display-panel values and aliases
        #expect(try parseDisplayPanel("woled-rgwb") == .woledRgwb)
        #expect(try parseDisplayPanel("rgwb") == .woledRgwb)
        #expect(try parseDisplayPanel("pentile-oled") == .pentileOled)
        #expect(try parseDisplayPanel("amoled") == .pentileOled)
        #expect(try parseDisplayPanel("s-stripe-oled") == .sStripeOled)
        #expect(try parseDisplayPanel("rgb-stripe-oled") == .rgbStripeOled)
        #expect(try parseDisplayPanel("joled") == .rgbStripeOled)
        #expect(try parseDisplayPanel("tandem") == .rgbStripeOled)

        // --oled-subpixel bare flag, on/off values, and error validation
        #expect(try parseOledSubpixel("on") == true)
        #expect(try parseOledSubpixel("true") == true)
        #expect(try parseOledSubpixel("1") == true)
        #expect(try parseOledSubpixel("off") == false)
        #expect(try parseOledSubpixel("false") == false)
        #expect(try parseOledSubpixel("0") == false)
        #expect(throws: ToolingError.self) { _ = try parseOledSubpixel("maybe") }

        let bareFlag = try ToolingArgs.parseChecked(["--oled-subpixel"])
        #expect(bareFlag.oledSubpixel == true)

        let bareBeforeOther = try ToolingArgs.parseChecked(["--oled-subpixel", "--display-panel", "woled-rgwb", "--subpixel-layout", "s-stripe-grb"])
        #expect(bareBeforeOther.oledSubpixel == true)
        #expect(bareBeforeOther.displayPanel == .woledRgwb)
        #expect(bareBeforeOther.subpixelLayout == .sStripeGrb)

        let explicitOff = try ToolingArgs.parseChecked(["--oled-subpixel", "off", "--display-panel", "pentile-oled"])
        #expect(explicitOff.oledSubpixel == false)
        #expect(explicitOff.displayPanel == .pentileOled)

        let applied = explicitOff.applyingTextDisplayOverrides(to: .pentile)
        #expect(applied.oledSubpixelRendering == false)
        #expect(applied.panel == .pentileOled)

        // Overriding a custom-geometry policy via CLI `--subpixel-layout none` disables custom geometry cleanly.
        let customBase = TextDisplayPolicy.customSubpixel(.qdOledTriangular)
        let cliNone = try ToolingArgs.parseChecked(["--subpixel-layout", "none"])
        let overridden = cliNone.applyingTextDisplayOverrides(to: customBase)
        #expect(overridden.subpixelLayout == .none)
        #expect(overridden.customSubpixelGeometry == nil)

        #expect(throws: ToolingError.self) {
            _ = try ToolingArgs.parseChecked(["--oled-subpixel", "bogus"])
        }

        let oledFlagSpec = ToolingArgs.flags().first { $0.name == "--oled-subpixel" }
        #expect(oledFlagSpec?.value == .optional("on|off"))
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
