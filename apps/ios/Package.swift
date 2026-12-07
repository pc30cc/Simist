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
        .library(name: "SimCompanionMedia", targets: ["SimCompanionMedia"]),
        .library(name: "SimCompanionShell", targets: ["SimCompanionShell"]),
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
        // Capabilities; in debug builds also the BAT-1 test history (SyntheticRunHistory.swift, `#if DEBUG`), which reads
        // the LinkState and LinkPhase names from SimCompanionProtocol.
        .target(name: "SimCompanionCore", dependencies: ["SimCompanionProtocol"]),
        // The companion's catalogue client (WS-C): typed commands, pending operations, the observable model.
        .target(name: "SimCompanionCommands", dependencies: ["SimCompanionProtocol"]),
        // The iPhone's calls and messages logic (WS-I): number and text helpers, the conversation store, the CallKit
        // plan, sync pacing. Pure and Linux-testable; CallKit, notifications and SwiftUI stay in App/.
        .target(name: "SimCompanionPhone", dependencies: ["SimCompanionProtocol", "SimCompanionCommands"]),
        // libopus 1.5.2 (BSD-3-Clause, COPYING kept), vendored from 2tell-old b5998b5: floating point, no assembly
        // (config/config.h). All 201 .c/.h files are byte-identical to the upstream opus-1.5.2.tar.gz (sha256 65c1d2f7…,
        // TEST_RESULTS #148); config/config.h and include/copus_shim.h are ours. Builds on Linux and in Xcode. WS-A, FRAMING.md 7.4.
        .target(name: "COpus", path: "Sources/COpus", exclude: ["COPYING", ".gitattributes"], publicHeadersPath: "include",
                cSettings: [.headerSearchPath("config"), .headerSearchPath("celt"), .headerSearchPath("silk"),
                            .headerSearchPath("silk/float"), .headerSearchPath("src"), .define("HAVE_CONFIG_H"),
                            // Optimised in every configuration: the Debug app installed on the phones would otherwise
                            // run libopus at -Onone ("opus will be very slow", TEST_RESULTS #150), too slow for a call's
                            // 20 ms frames. Allowed because this package is local (never resolved as a dependency).
                            .unsafeFlags(["-O2"])],
                linkerSettings: [.linkedLibrary("m", .when(platforms: [.linux]))]),
        // The companion's media path (WS-A): MF1 frames, jitter buffer, Opus on libopus, the call media pipeline.
        // Platform audio (AVAudioEngine, AVAudioSession) is in App/SimCompanion/Audio, built only by Xcode.
        .target(name: "SimCompanionMedia", dependencies: ["COpus"]),
        // The D17 product shell's logic (D21, debug-only development preview): which surface opens, link status and
        // recovery, feature availability, the "What works today" table, the Android phone card, the setup flow, issue
        // keys, emergency routing, the Shell string-table key registry and the design tokens. Pure value types, tested
        // on Linux; SwiftUI views and Observation stay in App/SimCompanion/Shell.
        .target(name: "SimCompanionShell",
                dependencies: ["SimCompanionCore", "SimCompanionProtocol", "SimCompanionCommands", "SimCompanionPhone"]),
        // Cross-language Opus fixtures (scripts/media-cross-test.sh). Test tool, never linked into the app.
        .executableTarget(name: "sc-opus-tool", dependencies: ["SimCompanionMedia"]),
        // Test support (not a product, never linked into the app): SF1 semantic form used by
        // the vector tests and by the differential tool (scripts/differential-test.sh).
        .target(
            name: "SimCompanionWireSemantics",
            dependencies: ["SimCompanionProtocol", .product(name: "SwiftProtobuf", package: "swift-protobuf")]
        ),
        .executableTarget(name: "sc-difftool", dependencies: ["SimCompanionWireSemantics", "SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionProtocolTests",
                    dependencies: ["SimCompanionProtocol", "SimCompanionWireSemantics", "SimCompanionCommands"]),
        .testTarget(name: "SimCompanionCoreTests", dependencies: ["SimCompanionCore", "SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionCommandsTests", dependencies: ["SimCompanionCommands", "SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionPhoneTests",
                    dependencies: ["SimCompanionPhone", "SimCompanionCommands", "SimCompanionProtocol"]),
        .testTarget(name: "SimCompanionMediaTests", dependencies: ["SimCompanionMedia"]),
        .testTarget(name: "SimCompanionShellTests",
                    dependencies: ["SimCompanionShell", "SimCompanionPhone", "SimCompanionCommands", "SimCompanionProtocol"]),
    ]
)
