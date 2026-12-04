// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Saezuri",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Saezuri", targets: ["SaezuriApp"])],
    targets: [
        .target(name: "SaezuriCore"),
        .executableTarget(name: "SaezuriApp", dependencies: ["SaezuriCore"]),
        .testTarget(name: "SaezuriCoreTests", dependencies: ["SaezuriCore"])
    ],
    swiftLanguageModes: [.v5]
)
