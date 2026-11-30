// swift-tools-version: 6.0

import PackageDescription

// Vendored MonitorControl (MIT) DDC engine + a thin public wrapper.
// The two upstream files (Arm64DDC.swift, IntelDDC.swift) are symlinked in from
// the pinned `upstream/` submodule and compiled unmodified — see SYNC.md.
// -suppress-warnings applies to this target only (vendored code may use
// deprecated symbols like kIOMasterPortDefault); our own modules stay warning-clean.
let package = Package(
    name: "MonitorControlDDC",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "MonitorControlDDC", targets: ["MonitorControlDDC"])
    ],
    targets: [
        .target(
            name: "MonitorControlDDC",
            path: "Sources/MonitorControlDDC",
            swiftSettings: [
                .unsafeFlags(["-suppress-warnings"])
            ]
        ),
        .testTarget(
            name: "MonitorControlDDCTests",
            dependencies: ["MonitorControlDDC"],
            path: "Tests/MonitorControlDDCTests"
        )
    ]
)
