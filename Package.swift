// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Saezuri",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [.executable(name: "Saezuri", targets: ["SaezuriApp"])],
    targets: [
        .target(name: "SaezuriCore", resources: [.process("Resources")]),
        .executableTarget(name: "SaezuriApp", dependencies: ["SaezuriCore"],
                          resources: [.process("Resources")]),
        .testTarget(name: "SaezuriCoreTests", dependencies: ["SaezuriCore"]),
        .testTarget(name: "SaezuriAppTests", dependencies: ["SaezuriApp", "SaezuriCore"])
    ],
    swiftLanguageModes: [.v5]
)
