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
    dependencies: [
        // Exact pin (docs/toolchain-lock.md). Generated code in Sources/SimCompanionProtocol/Generated
        // must be regenerated with protoc-gen-swift from this same version (scripts/generate-swift-proto.sh).
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.42.1"),
    ],
    targets: [
        .target(
            name: "SimCompanionProtocol",
            dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")]
        ),
        .target(name: "SimCompanionCore"),
        .testTarget(name: "SimCompanionProtocolTests", dependencies: ["SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionCoreTests", dependencies: ["SimCompanionCore"]),
    ]
)
