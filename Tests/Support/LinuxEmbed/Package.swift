// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "LinuxEmbedProbe",
    dependencies: [.package(name: "SwiftRune", path: "../../..")],
    targets: [
        .target(name: "EmbedWindow", linkerSettings: [
            .linkedLibrary("SDL2"), .linkedLibrary("EGL"), .linkedLibrary("X11"), .linkedLibrary("X11-xcb"),
            .linkedLibrary("wayland-client"),
        ]),
        .executableTarget(name: "EmbedProbe", dependencies: [
            .product(name: "Rune", package: "SwiftRune"), "EmbedWindow",
        ]),
    ]
)
