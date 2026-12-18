// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Perspace",
    platforms: [.macOS(.v13)],
    dependencies: [
        // Auto-update (Sparkle 2). The binary framework is embedded into Contents/Frameworks by scripts/make-app.sh.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.10.0"),
    ],
    targets: [
        .executableTarget(
            name: "Perspace",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            path: "Sources/Perspace",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        // Unit tests: swift test. Tests can @testable import the executable target, so there's no need to split out a library.
        .testTarget(
            name: "PerspaceTests",
            dependencies: ["Perspace"],
            path: "Tests/PerspaceTests"
        ),
    ]
)
