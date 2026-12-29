// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FumesCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FumesCore", targets: ["FumesCore"])
    ],
    targets: [
        .target(
            name: "FumesCore",
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        .testTarget(
            name: "FumesCoreTests",
            dependencies: ["FumesCore"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        )
    ]
)
