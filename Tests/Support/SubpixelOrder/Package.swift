// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "SubpixelOrderFixture",
    dependencies: [.package(name: "SwiftRune", path: "../../..")],
    targets: [
        .executableTarget(
            name: "SubpixelOrderProbe",
            dependencies: [.product(name: "Rune", package: "SwiftRune")]
        )
    ]
)
