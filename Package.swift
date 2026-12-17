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
        // The engines linked into the iOS app, which may load no library of its own. The Mac app downloads them instead.
        // The same releases as EngineRelease.text and EngineRelease.image.
        .binaryTarget(name: "LisaText",
                      url: "https://github.com/agnosticeng/lisa-c/releases/download/lisa-text-v0.0.11/lisa-text-v0.0.11.xcframework.zip",
                      checksum: "6b1b9f79bc11b3374a328c4711a07f20c0f1706c9effa725656695428aa59bb0"),
        .binaryTarget(name: "LisaImage",
                      url: "https://github.com/agnosticeng/lisa-c/releases/download/lisa-image-v0.0.10/lisa-image-v0.0.10.xcframework.zip",
                      checksum: "17ce463f1c0a87ec7a343ec3b55943c8c13d05f08a87d99f9f9e1247d36f14ad"),
        // The web tools, for the Mac and for iOS.
        .target(name: "LisaWeb"),
        // The app's windows and what they run, for the Mac and for iOS.
        .target(name: "LisaUI", dependencies: ["CLisa", "LisaWeb", .target(name: "LisaText", condition: .when(platforms: [.iOS])),
                                                  .target(name: "LisaImage", condition: .when(platforms: [.iOS]))],
                swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]),
        // The Mac app. Its source is also the iOS app's.
        .executableTarget(name: "Lisa", dependencies: ["LisaUI"]),
        .testTarget(name: "LisaUITests", dependencies: ["LisaUI"]),
        .testTarget(name: "LisaWebTests", dependencies: ["LisaWeb"]),
    ],
    swiftLanguageModes: [.v5]
)
