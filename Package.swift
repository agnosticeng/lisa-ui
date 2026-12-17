// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "lisa-ui",
    platforms: [.macOS(.v26), .iOS(.v26)],
    targets: [
        .systemLibrary(name: "CLisa"),
        // The web tools, for the Mac and for iOS.
        .target(name: "LisaWeb"),
        .executableTarget(name: "LisaUI", dependencies: ["CLisa", "LisaWeb"],
                          swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]),
        .testTarget(name: "LisaUITests", dependencies: ["LisaUI"]),
        .testTarget(name: "LisaWebTests", dependencies: ["LisaWeb"]),
    ],
    swiftLanguageModes: [.v5]
)
