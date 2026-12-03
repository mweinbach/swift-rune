import Foundation
import Testing
@testable import Rune

// Upstream e071fd70b "test(wayland): pin blur-material surface release on the wire"
// (platform/wayland/backdrop/wire_tests.rs). Upstream drives a strict mock compositor over a
// socket; the Swift port pins the same request sequences at the `WaylandBlurSeam` boundary that
// every Linux host drives, one `SurfaceBlurTracker` per `wl_surface` across hide/show cycles.

@Suite("Sync3355 DesktopLayerShell blur release wire (e071fd70b)")
struct Sync3355DesktopLayerShellBlurWireTests {
    typealias Math = WaylandBlurRegionMath
    typealias Policy = WaylandBackdropPolicy

    enum Wire: Equatable {
        case createRegion(Int)
        case regionAdd(Int, Math.RegionRect)
        case regionDestroy(Int)
        case extGet
        case extSetRegion(Int?)
        case extDestroy
        case kdeCreate
        case kdeSetRegion(Int?)
        case kdeCommit
        case kdeUnset
        case kdeRelease
        case destroySurface
    }

    struct Seam: WaylandBlurSeam {
        var events: [Wire] = []
        var nextRegion = 1
        mutating func createRegion() -> Int? {
            defer { nextRegion += 1 }
            events.append(.createRegion(nextRegion))
            return nextRegion
        }
        mutating func regionAdd(_ region: Int, rect: Math.RegionRect) { events.append(.regionAdd(region, rect)) }
        mutating func regionDestroy(_ region: Int) { events.append(.regionDestroy(region)) }
        mutating func extGetBackgroundEffect() -> Bool { events.append(.extGet); return true }
        mutating func extSetBlurRegion(_ region: Int?) { events.append(.extSetRegion(region)) }
        mutating func extDestroyEffect() { events.append(.extDestroy) }
        mutating func kdeCreate() -> Bool { events.append(.kdeCreate); return true }
        mutating func kdeSetRegion(_ region: Int?) { events.append(.kdeSetRegion(region)) }
        mutating func kdeCommit() { events.append(.kdeCommit) }
        mutating func kdeUnset() { events.append(.kdeUnset) }
        mutating func kdeRelease() { events.append(.kdeRelease) }

        func count(_ match: (Wire) -> Bool) -> Int { events.filter(match).count }
        var extGets: Int { count { $0 == .extGet } }
        var extDestroys: Int { count { $0 == .extDestroy } }
        var kdeCreates: Int { count { $0 == .kdeCreate } }
        var kdeCommits: Int { count { $0 == .kdeCommit } }
        var kdeUnsets: Int { count { $0 == .kdeUnset } }
        var kdeReleases: Int { count { $0 == .kdeRelease } }
        var extRegionSets: [Int?] {
            events.compactMap { if case let .extSetRegion(r) = $0 { return .some(r) } else { return nil } }
        }
        func rects(in region: Int) -> [Math.RegionRect] {
            events.compactMap { if case let .regionAdd(r, rect) = $0, r == region { return rect } else { return nil } }
        }
    }

    /// One overlay `wl_surface` with its own blur tracker (`OverlaySession` upstream).
    struct Session {
        var tracker = Policy.SurfaceBlurTracker()
        var seam = Seam()
        let proto: Policy.CompositorProtocol

        var inputs: Policy.Inputs { Policy.Inputs(requested: .none, protocol: proto) }
        static let spec = Math.RegionSpec(logicalSize: (364, 338))

        /// Configure-time sync (before the first frame): materials are withheld.
        mutating func show(_ materials: Math.BlurRegion) {
            _ = tracker.syncBackdrop(
                inputs: inputs, wholeSurfaceSpec: Self.spec, materialRegion: materials,
                envMode: .auto, isOverlay: true, forceReapply: false, seam: &seam
            )
        }

        mutating func presentFrame(_ materials: Math.BlurRegion) {
            _ = tracker.syncFrameMaterials(
                inputs: inputs, wholeSurfaceSpec: Self.spec, materialRegion: materials,
                envMode: .auto, isOverlay: true, seam: &seam
            )
        }

        mutating func hide() {
            tracker.close(seam: &seam)
            seam.events.append(.destroySurface)
        }
    }

    /// The card at `x` (`El.systemMaterial(.popover)`, 300x79, radius 12).
    static func card(x: Int32 = 32) -> Math.BlurRegion {
        .elements([Math.ElementRegion(x: x, y: 40, width: 300, height: 79, radius: 12, clip: [x, 40, x + 300, 119])])
    }

    /// An `opacity(0.0)` card still records a material but contributes no area.
    static let faded: Math.BlurRegion = .elements([])

    /// Cases 1-3 shared setup: show the card, fade it to opacity 0, then hide.
    static func surface1FadeAndHideExt() -> Session {
        var s1 = Session(proto: .extBackgroundEffect(blurCapable: true))
        s1.show(card())
        #expect(s1.seam.extGets == 0, "no get_background_effect at configure")

        // Frame 1: one effect + one card region.
        s1.presentFrame(card())
        #expect(s1.seam.extGets == 1)
        let sets = s1.seam.extRegionSets
        #expect(sets.count == 1)
        let firstRegion = sets[0]!
        let expected = Math.buildBlurRegionRects(card())
        #expect(!expected.isEmpty)
        #expect(s1.seam.rects(in: firstRegion) == expected)

        // Frame 2: faded card -> explicit empty wl_region on the same effect.
        s1.presentFrame(faded)
        #expect(s1.seam.extGets == 1)
        let sets2 = s1.seam.extRegionSets
        #expect(sets2.count == 2)
        let emptyRegion = sets2[1]!
        #expect(emptyRegion != firstRegion)
        #expect(s1.seam.rects(in: emptyRegion).isEmpty, "opacity(0.0) card must clear blur with an empty wl_region")

        // Hide: destroy the effect strictly before wl_surface.destroy.
        s1.hide()
        #expect(s1.seam.extDestroys == 1)
        let destroyEffect = s1.seam.events.firstIndex(of: .extDestroy)!
        let destroySurface = s1.seam.events.firstIndex(of: .destroySurface)!
        #expect(destroyEffect < destroySurface, "effect must destroy before wl_surface")
        return s1
    }

    @Test func extDroppedMaterialAfterReleaseSendsNoEffectOnNextSurface() {
        _ = Self.surface1FadeAndHideExt()
        var s2 = Session(proto: .extBackgroundEffect(blurCapable: true))
        s2.show(.empty)
        #expect(s2.seam.extGets == 0, "no get_background_effect at configure")
        s2.presentFrame(.empty)
        #expect(s2.seam.extGets == 0, "no get_background_effect on Frame 1")
        #expect(s2.seam.extRegionSets.isEmpty)
        s2.hide()
        #expect(s2.seam.extDestroys == 0)
    }

    @Test func extRestoredCardAfterReleaseSendsOneEffectAndRegionOnFirstFrameOnly() {
        _ = Self.surface1FadeAndHideExt()
        var s2 = Session(proto: .extBackgroundEffect(blurCapable: true))
        s2.show(Self.card())
        #expect(s2.seam.events.isEmpty, "zero requests at configure")
        s2.presentFrame(Self.card())
        #expect(s2.seam.extGets == 1)
        #expect(s2.seam.extRegionSets.count == 1)
        #expect(s2.seam.rects(in: s2.seam.extRegionSets[0]!) == Math.buildBlurRegionRects(Self.card()))
        // An unchanged second frame re-sends nothing.
        let before = s2.seam.events.count
        s2.presentFrame(Self.card())
        #expect(s2.seam.events.count == before)
        s2.hide()
        #expect(s2.seam.extDestroys == 1)
        #expect(s2.seam.events.firstIndex(of: .extDestroy)! < s2.seam.events.firstIndex(of: .destroySurface)!)
    }

    @Test func extHiddenBuildThenDropMaterialSendsNoEffectAtConfigureOrFrame() {
        _ = Self.surface1FadeAndHideExt()
        // A hidden build recorded the material; the view then drops it before the next show.
        var s2 = Session(proto: .extBackgroundEffect(blurCapable: true))
        s2.show(.empty)
        #expect(s2.seam.extGets == 0)
        s2.presentFrame(.empty)
        #expect(s2.seam.extGets == 0)
        #expect(s2.seam.extRegionSets.isEmpty)
        s2.hide()
        #expect(s2.seam.extDestroys == 0)
    }

    @Test func kdeMaterialReleaseAndNextSurfaceReuse() {
        // Surface 1: frame creates + commits the card region; fade unsets + releases once; hide
        // leaves no duplicate unset/release.
        var s1 = Session(proto: .kdeKwinBlur)
        s1.show(Self.card())
        #expect(s1.seam.kdeCreates == 0)
        s1.presentFrame(Self.card())
        #expect(s1.seam.kdeCreates == 1)
        #expect(s1.seam.kdeCommits == 1)
        s1.presentFrame(Self.faded)
        #expect(s1.seam.kdeUnsets == 1)
        #expect(s1.seam.kdeReleases == 1)
        s1.hide()
        #expect(s1.seam.kdeUnsets == 1, "hide after fade must not double-unset")
        #expect(s1.seam.kdeReleases == 1)

        // Surface 2: card removed -> zero KDE blur traffic.
        var s2 = Session(proto: .kdeKwinBlur)
        s2.show(.empty)
        s2.presentFrame(.empty)
        #expect(s2.seam.kdeCreates == 0)
        s2.hide()
        #expect(s2.seam.events == [.destroySurface])

        // Surface 3: card returns at x = 40 -> nothing at configure, one create + region + commit
        // on Frame 1, and unset + release strictly before wl_surface.destroy on hide.
        var s3 = Session(proto: .kdeKwinBlur)
        s3.show(Self.card(x: 40))
        #expect(s3.seam.events.isEmpty)
        s3.presentFrame(Self.card(x: 40))
        #expect(s3.seam.kdeCreates == 1)
        #expect(s3.seam.kdeCommits == 1)
        let setRegion = s3.seam.events.compactMap { if case let .kdeSetRegion(r?) = $0 { return r } else { return nil } }
        #expect(setRegion.count == 1)
        let rects = s3.seam.rects(in: setRegion[0])
        #expect(rects == Math.buildBlurRegionRects(Self.card(x: 40)))
        #expect(rects.allSatisfy { $0.x >= 40 })
        s3.hide()
        #expect(s3.seam.kdeUnsets == 1)
        #expect(s3.seam.kdeReleases == 1)
        #expect(s3.seam.events.firstIndex(of: .kdeRelease)! < s3.seam.events.firstIndex(of: .destroySurface)!)
    }
}
