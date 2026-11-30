import Foundation
import Rune
import RuneKit
import RuneKitGalleryScene

/// Native Android entry point for `kit-gallery` (`examples/android-gallery/src/lib.rs`),
/// exercising touch taps, touch scrolling/flings, long-press menus, and `RuneKit` components
/// on Android through `RuneView` / `RuneActivity`.
public enum RuneAndroidGallery {
    public static func buildApp() -> App<GalleryState> {
        RuneKitGalleryScene.buildApp()
    }

    public static func makeSpec() -> AppSpec<GalleryState> {
        RuneKitGalleryScene.buildSpec()
    }

    @MainActor
    public static func start() throws {
        try buildApp().run()
    }

    /// Loads the bundled `AndroidManifest.xml` resource for parity verification.
    public static func manifestXML() -> String? {
        guard let url = Bundle.module.url(forResource: "AndroidManifest", withExtension: "xml") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
    }
}

#if os(Android)
// android.app.NativeActivity / RuneActivity loads this entry point from libRuneAndroidGallery.so.
@_cdecl("ANativeActivity_onCreate")
public func runeAndroidGalleryCreate(_ activity: UnsafeMutableRawPointer, _ savedState: UnsafeRawPointer?, _ size: Int) {
    let address = UInt(bitPattern: activity)
    MainActor.assumeIsolated {
        AndroidApp.attach(to: UnsafeMutableRawPointer(bitPattern: address)!, spec: RuneAndroidGallery.makeSpec())
    }
}
#endif
