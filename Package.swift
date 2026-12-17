// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "lisa-ui",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        // For the iOS app in iOS/, which Xcode builds: SwiftPM makes no iOS apps.
        .library(name: "LisaUI", targets: ["LisaUI"]),
    ],
    targets: [
        .systemLibrary(name: "CLisa"),
        // The engine linked into the iOS app, which may load no library of its own. The Mac app downloads it instead.
        // The same release as EngineRelease.text.
        .binaryTarget(name: "LisaText",
                      url: "https://github.com/agnosticeng/lisa-c/releases/download/lisa-text-v0.0.9/lisa-text-v0.0.9.xcframework.zip",
                      checksum: "b0e9eb1ce97d94d280d8f7cc073899b158802087b92cf3d25975ce576a379c28"),
        // The web tools, for the Mac and for iOS.
        .target(name: "LisaWeb"),
        // The app's windows and what they run, for the Mac and for iOS.
        .target(name: "LisaUI", dependencies: ["CLisa", "LisaWeb", .target(name: "LisaText", condition: .when(platforms: [.iOS]))],
                swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]),
        // The Mac app. Its source is also the iOS app's.
        .executableTarget(name: "Lisa", dependencies: ["LisaUI"]),
        .testTarget(name: "LisaUITests", dependencies: ["LisaUI"]),
        .testTarget(name: "LisaWebTests", dependencies: ["LisaWeb"]),
    ],
    swiftLanguageModes: [.v5]
)
