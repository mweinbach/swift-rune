// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "WorkerProbe",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "worker-probe", targets: ["WorkerProbe"])],
    dependencies: [.package(name: "swift-rune", path: "../../..")],
    targets: [
        .executableTarget(
            name: "WorkerProbe",
            dependencies: [
                .product(name: "Rune", package: "swift-rune"),
                .product(name: "RuneI18n", package: "swift-rune"),
                .product(name: "RuneHighlights", package: "swift-rune"),
                .product(name: "RuneMermaid", package: "swift-rune"),
            ],
            linkerSettings: [.unsafeFlags([
                "-Xlinker", "--export=rune_worker_probe_start",
                "-Xlinker", "--export=rune_worker_probe_status",
                "-Xlinker", "--export-if-defined=rune_lexer_probe",
                "-Xlinker", "--export-if-defined=rune_mermaid_probe",
            ], .when(platforms: [.wasi]))]
        )
    ]
)
