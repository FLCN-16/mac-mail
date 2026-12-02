// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MailStorage",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "MailStorage", targets: ["MailStorage"])
    ],
    dependencies: [
        .package(path: "../MailCore")
    ],
    targets: [
        .target(
            name: "MailStorage",
            dependencies: ["MailCore"]
        ),
        .testTarget(
            name: "MailStorageTests",
            dependencies: ["MailStorage", "MailCore"]
        )
    ]
)
