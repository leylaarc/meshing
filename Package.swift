// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MeshCore",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "MeshCore", targets: ["MeshCore"])
    ],
    dependencies: [
        .package(path: "localPackages/Arti")
    ],
    targets: [
        .target(
            name: "MeshCore",
            dependencies: [
                .product(name: "TorMint", package: "Arti")
            ],
            linkerSettings: [
                .linkedFramework("CoreBluetooth", .when(platforms: [.iOS])),
                .linkedFramework("Security")
            ]
        ),
        .testTarget(
            name: "MeshCoreTests",
            dependencies: ["MeshCore"]
        )
    ]
)
