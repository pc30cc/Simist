// swift-tools-version:6.2
// 6.2 is the minimum because swift-protobuf 1.42.1 declares tools-version 6.2 (README: "A Swift 6.2
// or later compiler (or ... Xcode 26 or later)"). Recommended Xcode: 27.2 (Swift 6.4); see docs/toolchain-lock.md.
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
        .library(name: "SimCompanionCommands", targets: ["SimCompanionCommands"]),
        .library(name: "SimCompanionPhone", targets: ["SimCompanionPhone"]),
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
        // The companion's catalogue client (WS-C): typed commands, pending operations, the observable model.
        .target(name: "SimCompanionCommands", dependencies: ["SimCompanionProtocol"]),
        // The iPhone's calls and messages logic (WS-I): number and text helpers, the conversation store, the CallKit
        // plan, sync pacing. Pure and Linux-testable; CallKit, notifications and SwiftUI stay in App/.
        .target(name: "SimCompanionPhone", dependencies: ["SimCompanionProtocol", "SimCompanionCommands"]),
        // Test support (not a product, never linked into the app): SF1 semantic form used by
        // the vector tests and by the differential tool (scripts/differential-test.sh).
        .target(
            name: "SimCompanionWireSemantics",
            dependencies: ["SimCompanionProtocol", .product(name: "SwiftProtobuf", package: "swift-protobuf")]
        ),
        .executableTarget(name: "sc-difftool", dependencies: ["SimCompanionWireSemantics", "SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionProtocolTests",
                    dependencies: ["SimCompanionProtocol", "SimCompanionWireSemantics", "SimCompanionCommands"]),
        .testTarget(name: "SimCompanionCoreTests", dependencies: ["SimCompanionCore"]),
        .testTarget(name: "SimCompanionCommandsTests", dependencies: ["SimCompanionCommands", "SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionPhoneTests",
                    dependencies: ["SimCompanionPhone", "SimCompanionCommands", "SimCompanionProtocol"]),
    ]
)
