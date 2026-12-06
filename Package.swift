// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KeyDeck",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "KeyDeckCore", targets: ["KeyDeckCore"]),
        .executable(name: "KeyDeck", targets: ["KeyDeckApp"]),
    ],
    targets: [
        .target(
            name: "KeyDeckCore",
            path: "Sources/KeyDeckCore"
        ),
        .executableTarget(
            name: "KeyDeckApp",
            dependencies: ["KeyDeckCore"],
            path: "Sources/KeyDeckApp",
            swiftSettings: [
                .defaultIsolation(MainActor.self)
            ]
        ),
        .testTarget(
            name: "KeyDeckCoreTests",
            dependencies: ["KeyDeckCore"],
            path: "Tests/KeyDeckCoreTests"
        ),
    ]
)
