// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacCharacter",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "MacCharacterCore", targets: ["MacCharacterCore"]),
        .executable(name: "MacCharacterApp", targets: ["MacCharacterApp"]),
    ],
    targets: [
        .target(
            name: "MacCharacterCore",
            path: "Sources/MacCharacterCore"
        ),
        .executableTarget(
            name: "MacCharacterApp",
            dependencies: ["MacCharacterCore"],
            path: "Sources/MacCharacterApp"
        ),
        .testTarget(
            name: "MacCharacterTests",
            dependencies: ["MacCharacterCore"],
            path: "Tests/MacCharacterTests"
        ),
    ]
)
