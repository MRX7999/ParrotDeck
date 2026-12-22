// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "ParrotDeck",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [.library(name: "DeckCore", targets: ["DeckCore", "DeckTor"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
        // Newer releases need the macOS 27 SDK; the app is built with 26 (see scripts/build-app.sh).
        .package(url: "https://github.com/apple/swift-collections.git", "1.2.0"..<"1.3.0"),
    ],
    targets: [
        .binaryTarget(name: "tor-nolzma", path: "Vendor/tor-nolzma.xcframework"),
        .binaryTarget(name: "IPtProxy", path: "Vendor/IPtProxy.xcframework"),
        .target(name: "CTor", dependencies: ["tor-nolzma"], linkerSettings: [.linkedLibrary("z")]),
        .target(name: "DeckText"),
        .target(name: "DeckTor", dependencies: ["DeckText", "CTor", "IPtProxy"], linkerSettings: [.linkedLibrary("resolv"), .linkedFramework("Security"), .linkedFramework("SystemConfiguration"), .linkedFramework("UniformTypeIdentifiers")]),
        .target(name: "DeckCore", dependencies: ["DeckText", "DeckTor", .product(name: "NIOSSH", package: "swift-nio-ssh"), .product(name: "NIOPosix", package: "swift-nio"), .product(name: "NIOCore", package: "swift-nio")]),
        .executableTarget(name: "ParrotDeck", dependencies: ["DeckCore"]),
        // Command-line driver for the local lab; not part of the app bundle.
        .executableTarget(name: "DeckLab", dependencies: ["DeckCore", "DeckTor"]),
    ]
)
