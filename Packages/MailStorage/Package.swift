// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MailStorage",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "MailStorage", targets: ["MailStorage"])
    ],
    dependencies: [
        .package(path: "../MailCore"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.0.0")
    ],
    targets: [
        .target(
            name: "MailStorage",
            dependencies: [
                "MailCore",
                .product(name: "Crypto", package: "swift-crypto")
            ]
        ),
        .testTarget(
            name: "MailStorageTests",
            dependencies: ["MailStorage", "MailCore"]
        )
    ]
)
