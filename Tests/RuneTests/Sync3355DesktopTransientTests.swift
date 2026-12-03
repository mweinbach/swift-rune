import Foundation
import Testing
@testable import Rune

/// Upstream 5c98fb07e: pre-map transient parent + modal windows (`window/spec/transient_tests.rs`,
/// `platform/wayland/transient_tests.rs`, `platform/x11/transient_tests.rs`,
/// `window/handle_tests.rs`, `window/spec/options_tests.rs`).
@Suite("Sync3355 Desktop: transient_for + modal")
struct Sync3355DesktopTransientTests {
    // MARK: window/spec/transient_tests.rs

    @Test func parseForeignAcceptsWaylandAndX11PortalHandles() {
        #expect(TransientParent.parseForeign("wayland:abcd-1234-ef56") == .waylandXdgForeign("abcd-1234-ef56"))
        #expect(TransientParent.parseForeign("x11:1a00003") == .x11Window(0x1a00003))
        #expect(TransientParent.parseForeign("x11:0x1A00003") == .x11Window(0x1a00003))
        #expect(TransientParent.parseForeign("x11:0XdeadBEEF") == .x11Window(0xdeadbeef))
    }

    @Test func parseForeignRejectsMalformedOrEmptyHandles() {
        for bad in [
            "",
            "wayland:",
            "wayland:abc\0def",
            "x11:",
            "x11:0",
            "x11:0x0",
            "x11:0x",
            "x11: 1234",
            "x11:1234 ",
            "x11:xyz",
            "x11:100000000",
            "x11:-1",
            "x11:+1",
            "WAYLAND:abc",
            "X11:123",
            "unknown:abc",
            "12345",
        ] {
            #expect(TransientParent.parseForeign(bad) == nil, "expected nil for \(String(reflecting: bad))")
        }
    }

    @Test func transientOutcomeRoundTripsThroughRawU8() {
        #expect(TransientOutcome.fromRaw(TransientOutcome.toRaw(nil)) == nil)
        for outcome in [TransientOutcome.applied, .parentGone, .unsupported] {
            #expect(TransientOutcome.fromRaw(TransientOutcome.toRaw(outcome)) == outcome)
        }
        #expect(TransientOutcome.fromRaw(99) == nil)
        #expect(TransientOutcome.applied.isApplied)
        #expect(!TransientOutcome.parentGone.isApplied)
        #expect(!TransientOutcome.unsupported.isApplied)
    }

    @Test func transientBuildersForwardAcrossWindowOptionsAppAndWindowSpec() {
        let spec = { AppSpec<Int>(title: "Chooser", size: Vec2(640, 480), state: 0) { _, _ in el() } }
        let parentHandle = WindowHandle(key: "browser")

        let configured = WindowOptions().transientFor(.waylandXdgForeign("tok-1")).modal(true)
        #expect(configured.transient.hasParent)
        #expect(configured.transient.isModal)

        let app = App<Int>(title: "Chooser", size: Vec2(640, 480), state: 0) { _, _ in el() }
            .configuredOptions(configured)
        #expect(app.transientSpec.parent == .waylandXdgForeign("tok-1"))
        #expect(app.transientSpec.isModal)

        // Merging a ConfiguredWindowOptions without transient settings preserves prior transient state.
        var transparent = WindowOptions()
        transparent.transparent = true
        let kept = app.configuredOptions(ConfiguredWindowOptions(options: transparent))
        #expect(kept.transientSpec.hasParent)
        #expect(kept.transientSpec.isModal)

        // Direct App / window-spec builders also accept a WindowHandle.
        let viaSpec = AppWindowSpec(key: "dialog", app: spec()).transientFor(parentHandle).modal(true)
        #expect(viaSpec.transient.parent == .window(parentHandle))
        if case .window(let handle)? = viaSpec.transient.parent { #expect(handle.key == "browser") }
        #expect(viaSpec.transient.isModal)
        // Replacing plain WindowOptions preserves transient settings.
        let afterOptions = viaSpec.options(WindowOptions())
        #expect(afterOptions.transient.hasParent)
        #expect(afterOptions.transient.isModal)

        // An App-built window spec carries the App's transient settings.
        let fromApp = AppWindowSpec(app: app.transientFor(parentHandle))
        #expect(fromApp.transient.parent == .window(parentHandle))
        #expect(fromApp.transient.isModal)
    }

    @Test func windowOptionsLiteralStaysBackwardsCompatible() {
        var options = WindowOptions()
        options.visible = false
        let configured = options.modal(true).transientFor(.x11Window(0x42))
        #expect(configured.transient.parent == .x11Window(0x42))
        #expect(configured.transient.isModal)
        // `.macos(...)` / `.windows(...)` keep transient settings.
        let amended = configured.macos { $0 }.windows { $0 }
        #expect(amended.transient == configured.transient)
    }

    @Test func transientParentDebugNamesTheParent() {
        #expect(String(reflecting: TransientParent.x11Window(0x1a00003)) == "X11Window(0x1a00003)")
        #expect(String(reflecting: TransientParent.waylandXdgForeign("h")) == "WaylandXdgForeign(\"h\")")
        #expect(String(reflecting: TransientParent.window(WindowHandle(key: "main"))) == "Window(\"main\")")
    }

    // MARK: platform/wayland/transient_tests.rs

    @Test func validateForeignHandleRejectsEmptyAndEmbeddedNul() {
        #expect(WaylandTransient.validateForeignHandle("valid-handle") == .success("valid-handle"))
        #expect(WaylandTransient.validateForeignHandle("") == .failure(TransientOutcomeError(.parentGone)))
        #expect(WaylandTransient.validateForeignHandle("bad\0handle") == .failure(TransientOutcomeError(.parentGone)))
    }

    @Test func classifyForeignImportDistinguishesDestroyedDoneTimeoutAndFailure() {
        #expect(WaylandTransient.classifyForeignImport(destroyed: false, sync: .done) == .applied)
        #expect(WaylandTransient.classifyForeignImport(destroyed: false, sync: .timedOut) == .applied)
        #expect(WaylandTransient.classifyForeignImport(destroyed: false, sync: .failed) == .unsupported)
        #expect(WaylandTransient.classifyForeignImport(destroyed: true, sync: .done) == .parentGone)
        #expect(WaylandTransient.classifyForeignImport(destroyed: true, sync: .timedOut) == .parentGone)
        #expect(WaylandTransient.classifyForeignImport(destroyed: true, sync: .failed) == .parentGone)
    }

    // MARK: platform/x11/transient_tests.rs

    @Test func validateParentXidRejectsZeroAndSelfParent() {
        #expect(X11Transient.validateParentXid(child: 0x100, parent: 0) == .failure(TransientOutcomeError(.parentGone)))
        #expect(X11Transient.validateParentXid(child: 0x100, parent: 0x100) == .failure(TransientOutcomeError(.parentGone)))
        #expect(X11Transient.validateParentXid(child: 0x100, parent: 0x200) == .success(0x200))
    }

    @Test func mergeAtomPropertyAppendsDedupesAndSkipsZero() {
        #expect(X11Transient.mergeAtomProperty([], atom: 0) == nil)
        #expect(X11Transient.mergeAtomProperty([], atom: 42) == [42])
        #expect(X11Transient.mergeAtomProperty([10, 20], atom: 42) == [10, 20, 42])
        #expect(X11Transient.mergeAtomProperty([10, 42, 20], atom: 42) == [10, 42, 20])
        #expect(X11Transient.mergeAtomProperty([0, 10, 10, 0], atom: 42) == [10, 42])
    }

    // MARK: window/spec/options_tests.rs

    @Test func x11DefersInitialShowOnlyOffWaylandWithTransientParent() {
        #expect(!X11Transient.defersInitialShow(wayland: false, hasTransientParent: false))
        #expect(X11Transient.defersInitialShow(wayland: false, hasTransientParent: true))
        #expect(!X11Transient.defersInitialShow(wayland: true, hasTransientParent: false))
        #expect(!X11Transient.defersInitialShow(wayland: true, hasTransientParent: true))
    }

    // MARK: window/handle_tests.rs

    @Test func transientOutcomeIsNilWithoutLiveWindowAndStoresRawState() {
        let handle = WindowHandle(key: "chooser")
        #expect(handle.transientOutcome() == nil)
        handle.setTransientOutcome(.applied)
        #expect(handle.storedTransientOutcome == .applied)
        // Still nil externally while no native window backs the handle.
        #expect(handle.transientOutcome() == nil)
        handle.setTransientOutcome(nil)
        #expect(handle.storedTransientOutcome == nil)

        // A host marks the native lifetime: the outcome reads while live and clears on close.
        handle.setTransientNativeWindow(live: true)
        handle.setTransientOutcome(.parentGone)
        #expect(handle.transientOutcome() == .parentGone)
        handle.setTransientNativeWindow(live: false)
        #expect(handle.transientOutcome() == nil)
        #expect(handle.storedTransientOutcome == nil)
    }
}
