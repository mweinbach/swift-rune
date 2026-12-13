// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "WindowScriptFixture",
    dependencies: [.package(name: "SwiftRune", path: "../../..")],
    targets: [
        .executableTarget(
            name: "WindowScriptProbe",
            dependencies: [.product(name: "Rune", package: "SwiftRune")]
        )
    ]
)
