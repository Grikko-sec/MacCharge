// swift-tools-version: 6.4
import PackageDescription

let package = Package(
    name: "MacCharge",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "MacCharge", resources: [.copy("Resources/MenuBarIcons")], swiftSettings: [
            .enableUpcomingFeature("ApproachableConcurrency")
        ]),
        .executableTarget(name: "MacChargePower", linkerSettings: [.linkedFramework("Foundation")]),
        .executableTarget(name: "MacChargeSMCProbe", exclude: ["LICENSE.reference"],
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]),
        .testTarget(name: "MacChargeTests", dependencies: ["MacCharge"], swiftSettings: [
            .enableUpcomingFeature("ApproachableConcurrency")
        ])
    ]
)
