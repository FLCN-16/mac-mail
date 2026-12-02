// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "MailCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "MailCore", targets: ["MailCore"])],
    targets: [
        .target(name: "MailCore"),
        .testTarget(name: "MailCoreTests", dependencies: ["MailCore"])
    ]
)
