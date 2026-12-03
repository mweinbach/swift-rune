import Foundation
import Testing
@testable import Rune

/// Upstream e1394b86f: defer the macOS `AppleFontSmoothing` read so headless tests skip
/// `CFBundleGetMainBundle` (`coretext_match_tests.rs`, `tests/no_user_font_smoothing_probe.rs`).
@Suite("Sync3355GraphicsText: deferred AppleFontSmoothing pipeline")
struct Sync3355GraphicsTextSmoothingTests {

    /// `on_pipeline_defers_user_preference_until_first_raster_and_never_defers_when_disabled`.
    @Test("On defers the user preference until first raster and never defers when disabled")
    func onPipelineDefersUntilFirstRaster() {
        let text = TextSystem()
        #expect(text.applePipelineDeferred == FontSmoothing.platformDefault.honoursUserSmoothing)
        #if os(macOS)
        #expect(text.applePipelineDeferred)
        #endif

        // Selecting On while respecting user smoothing stays deferred rather than querying eagerly.
        text.smoothing = .on
        #expect(text.applePipelineDeferred, "On with respectUserFontSmoothing=true must stay deferred")

        // Non-On modes resolve immediately without needing the host preference.
        for mode in [FontSmoothing.off, .windfoil, .windfoilChromium] {
            text.smoothing = mode
            #expect(!text.applePipelineDeferred, "\(mode) must not defer on AppleFontSmoothing")
        }

        // Disabling user smoothing resolves On immediately to smoothed without deferring.
        text.smoothing = .on
        #expect(text.applePipelineDeferred)
        _ = text.setRespectUserFontSmoothing(false)
        #expect(!text.applePipelineDeferred, "disabling user preference resolves On immediately")
        #expect(text.applePipeline == .smoothed)

        // A live On text system stays deferred until glyph rasterization resolves it once.
        let live = TextSystem()
        live.smoothing = .on
        #expect(live.applePipelineDeferred)
        _ = live.shape(text: "Hamburgefonstiv", style: TextStyle(size: 13), maxWidth: nil, pixelScale: 2, emitGlyphs: true)
        #expect(!live.applePipelineDeferred, "first glyph rasterization resolves and caches pipeline")
    }

    @Test("Non-On FontSmoothing.pipeline never needs the host preference")
    func nonOnPipelinesShortCircuit() {
        #expect(FontSmoothing.off.pipeline == .unsmoothed)
        #expect(FontSmoothing.windfoil.pipeline == .smoothed)
        #expect(FontSmoothing.windfoilChromium.pipeline == .unsmoothed)
        #expect(!FontSmoothing.off.honoursUserSmoothing)
        #expect(!FontSmoothing.windfoil.honoursUserSmoothing)
        #expect(FontSmoothing.on.honoursUserSmoothing)
        #expect(FontSmoothing.systemDefault.honoursUserSmoothing == (FontSmoothing.classic == .on))
    }

    @Test("PipelineState.fromMode defers only On honouring the user preference")
    func pipelineStateFromMode() {
        #expect(ApplePipelineState.fromMode(.on, respectUserSmoothing: true) == .deferred)
        #expect(ApplePipelineState.fromMode(.on, respectUserSmoothing: false) == .resolved(.smoothed))
        #expect(ApplePipelineState.fromMode(.off, respectUserSmoothing: true) == .resolved(.unsmoothed))
        #expect(ApplePipelineState.fromMode(.windfoil, respectUserSmoothing: true) == .resolved(.smoothed))
    }

    @Test("Headless respect=false never needs AppleFontSmoothing; a cached value is reported once queried")
    func headlessPathAndCachedValue() {
        let headless = TextSystem()
        headless.smoothing = .on
        _ = headless.setRespectUserFontSmoothing(false)
        #expect(headless.applePipeline == .smoothed)
        #expect(!headless.applePipelineDeferred)
        // A display-supplied level pins the pipeline without consulting the host either.
        let pinned = TextSystem()
        pinned.smoothing = .on
        pinned.setDisplayProfile(TextDisplayPolicy.resolve(
            display: DisplayRenderingInfo(scale: 1.0, subpixelLayout: .none, panelTechnology: .lcd, appleFontSmoothingLevel: 0)
        ), scale: 1.0)
        #expect(pinned.applePipeline == .unsmoothed)
        #expect(pinned.applePipelineDeferred)

        // Once queried, the cached value matches the live read (process-wide latch).
        let allowed = AppleFontSmoothingPreference.smoothingAllowedByUser
        #expect(AppleFontSmoothingPreference.userFontSmoothingQueried)
        #expect(AppleFontSmoothingPreference.cachedSmoothingAllowedByUser == allowed)
    }
}
