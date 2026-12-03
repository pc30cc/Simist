// swift-tools-version:6.0
// Host-testable Swift core for the iOS companion. Builds on Linux (protocol/core logic only)
// and on macOS/Xcode for the app. Platform frameworks (CoreBluetooth, SwiftUI) live in App/,
// which is built only by Xcode (see project.yml) — never claimed as built on Linux.
import PackageDescription

let package = Package(
    name: "SimCompanionKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "SimCompanionProtocol", targets: ["SimCompanionProtocol"]),
        .library(name: "SimCompanionCore", targets: ["SimCompanionCore"]),
    ],
    targets: [
        .target(name: "SimCompanionProtocol"),
        .target(name: "SimCompanionCore"),
        .testTarget(name: "SimCompanionProtocolTests", dependencies: ["SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionCoreTests", dependencies: ["SimCompanionCore"]),
    ]
)
