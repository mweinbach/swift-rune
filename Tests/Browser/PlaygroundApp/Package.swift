// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "RuneBrowserPlaygroundFixture",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "rune-playground-probe", targets: ["PlaygroundProbe"])],
    dependencies: [.package(name: "swift-rune", path: "../../..")],
    targets: [
        .executableTarget(name: "PlaygroundProbe", dependencies: [.product(name: "Rune", package: "swift-rune")])
    ]
)
