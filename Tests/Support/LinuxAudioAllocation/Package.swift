// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "LinuxAudioAllocation",
    dependencies: [.package(name: "SwiftRune", path: "../../..")],
    targets: [
        .target(name: "CAllocationCounter"),
        .executableTarget(
            name: "AudioAllocationProbe",
            dependencies: ["CAllocationCounter", .product(name: "Rune", package: "SwiftRune")]
        ),
        .executableTarget(
            name: "SecretReleaseProbe",
            dependencies: ["CAllocationCounter", .product(name: "Rune", package: "SwiftRune")]
        ),
        .executableTarget(
            name: "MemoryUsageProbe",
            dependencies: ["CAllocationCounter", .product(name: "RunePerf", package: "SwiftRune")]
        ),
    ]
)
