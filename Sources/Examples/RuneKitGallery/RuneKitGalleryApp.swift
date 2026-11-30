import Rune
@_exported import RuneKitGalleryScene

@main
public enum RuneKitGalleryApp {
    public static func buildSpec() -> AppSpec<GalleryState> {
        RuneKitGalleryScene.buildSpec()
    }

    public static func buildApp() -> App<GalleryState> {
        RuneKitGalleryScene.buildApp()
    }

    public static func main() throws {
        try buildApp().run()
    }
}
