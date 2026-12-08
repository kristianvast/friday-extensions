// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FridayDance",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FridayDanceCore", targets: ["FridayDanceCore"]),
        .executable(name: "FridayDance", targets: ["FridayDance"]),
    ],
    targets: [
        .target(
            name: "FridayDanceCore",
            path: "Sources/FridayDanceCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "FridayDance",
            dependencies: ["FridayDanceCore"],
            path: "Sources/FridayDance",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "FridayDanceTests",
            dependencies: ["FridayDanceCore"],
            path: "Tests/FridayDanceTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
