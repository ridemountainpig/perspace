// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Perspace",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "Perspace",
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
