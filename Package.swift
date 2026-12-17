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
                      url: "https://github.com/agnosticeng/lisa-c/releases/download/lisa-text-v0.0.10/lisa-text-v0.0.10.xcframework.zip",
                      checksum: "4ccc3123be64f8b9fe5ca1db6af126072c6aef72eb633a297aa8aa54b43b4b1b"),
        .binaryTarget(name: "LisaImage",
                      url: "https://github.com/agnosticeng/lisa-c/releases/download/lisa-image-v0.0.9/lisa-image-v0.0.9.xcframework.zip",
                      checksum: "b44b6483d9c42da59c7cebb5ca4e5f2145731e3ec49d9a9e56a81759d1ef5d27"),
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
