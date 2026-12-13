// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "RuneBrowserVideoFixture",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "rune-video-probe", targets: ["VideoProbe"]),
        .executable(name: "rune-recorder-probe", targets: ["RecorderProbe"]),
        .executable(name: "rune-surface-probe", targets: ["SurfaceProbe"])
    ],
    dependencies: [.package(name: "swift-rune", path: "../../..")],
    targets: [
        .executableTarget(name: "VideoProbe", dependencies: [.product(name: "Rune", package: "swift-rune")]),
        .executableTarget(name: "RecorderProbe", dependencies: [.product(name: "Rune", package: "swift-rune")]),
        .executableTarget(name: "SurfaceProbe", dependencies: [.product(name: "Rune", package: "swift-rune")],
            linkerSettings: [.unsafeFlags(["-Xlinker", "--export=rune_probe_surface_bytes"], .when(platforms: [.wasi]))])
    ]
)
