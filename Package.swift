// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "lisa-ui",
    platforms: [.macOS(.v26)],
    targets: [
        .systemLibrary(name: "CLisa"),
        .executableTarget(name: "LisaUI", dependencies: ["CLisa"],
                          swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]),
        .testTarget(name: "LisaUITests", dependencies: ["LisaUI"]),
    ],
    swiftLanguageModes: [.v5]
)
