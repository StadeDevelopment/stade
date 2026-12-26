// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "StadeKit",
    defaultLocalization: "en",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "StadeKit", targets: ["StadeKit"])
    ],
    dependencies: [
        .package(name: "apple-shared", path: "../../../apple-shared-tor")
    ],
    targets: [
        .target(
            name: "StadeKit",
            dependencies: [
                .product(name: "StadeCrypto", package: "apple-shared"),
                .product(name: "StadeStorage", package: "apple-shared"),
                .product(name: "StadeSecurity", package: "apple-shared"),
                .product(name: "StadeUI", package: "apple-shared"),
                .product(name: "StadeTor", package: "apple-shared")
            ],
            resources: [
                .process("Resources/en.lproj"),
                .process("Resources/tr.lproj"),
                .copy("Resources/Strings"),
                .copy("Resources/Licenses")
            ]
        ),
        .testTarget(
            name: "StadeKitTests",
            dependencies: ["StadeKit"],
            resources: [.copy("Golden")]
        )
    ]
)
