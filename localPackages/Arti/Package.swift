// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Arti",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "TorMint", targets: ["TorMint"])
    ],
    targets: [
        .binaryTarget(
            name: "arti",
            path: "Frameworks/arti.xcframework"
        ),
        .target(
            name: "TorMint",
            dependencies: ["arti"],
            linkerSettings: [
                .linkedLibrary("resolv"),
                .linkedLibrary("z"),
                .linkedLibrary("sqlite3"),
                .linkedLibrary("c++")
            ]
        )
    ]
)
